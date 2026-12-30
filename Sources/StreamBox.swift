import SwiftUI
import AVKit
import Security

// MARK: - App Entry Point
@main
struct StreamBoxApp: App {
    @StateObject private var store = StreamBoxStore()
    
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
        }
    }
}

// MARK: - Theme Colors
extension Color {
    static let sbBackground = Color(red: 0.05, green: 0.05, blue: 0.06)
    static let sbCard = Color(red: 0.11, green: 0.11, blue: 0.13)
    static let sbAccent = Color(red: 0.96, green: 0.85, blue: 0.25) // Signature yellow
    static let sbSecondaryText = Color(white: 0.65)
}

// MARK: - Models
struct XtreamCredentials: Codable, Equatable {
    var serverURL: String
    var username: String
    var password: String
    
    var normalizedBaseURL: String {
        var url = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !url.lowercased().hasPrefix("http://") && !url.lowercased().hasPrefix("https://") {
            url = "http://" + url
        }
        while url.hasSuffix("/") { url.removeLast() }
        return url
    }
}

enum MediaType: String, Codable {
    case movie, series
}

struct MediaItem: Identifiable, Hashable {
    let id: String
    let title: String
    let type: MediaType
    let rating: String
    let year: String
    let genre: String
    let plot: String
    let posterURL: String?
    let backdropURL: String?
    let streamExtension: String
    let streamId: Int
}

struct EpisodeItem: Identifiable, Hashable {
    let id: String
    let number: Int
    let title: String
    let duration: String
    let thumbnailURL: String?
    let streamURL: URL?
}

// Xtream API Raw Responses
struct XtreamVODResponse: Codable {
    let stream_id: Int?
    let name: String?
    let stream_icon: String?
    let rating: String?
    let container_extension: String?
    let category_id: String?
}

struct XtreamSeriesResponse: Codable {
    let series_id: Int?
    let name: String?
    let cover: String?
    let plot: String?
    let rating: String?
    let releaseDate: String?
    let genre: String?
    let backdrop_path: [String]?
}

struct XtreamSeriesInfoResponse: Codable {
    let episodes: [String: [XtreamEpisodeRaw]]?
}

struct XtreamEpisodeRaw: Codable {
    let id: String?
    let episode_num: Int?
    let title: String?
    let container_extension: String?
    let info: XtreamEpisodeInfo?
}

struct XtreamEpisodeInfo: Codable {
    let duration: String?
    let movie_image: String?
}

// MARK: - Keychain Helper
enum KeychainStore {
    private static let service = "com.streambox.xtream"
    private static let account = "credentials"
    
    static func save(_ creds: XtreamCredentials) {
        guard let data = try? JSONEncoder().encode(creds) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var newItem = query
        newItem[kSecValueData as String] = data
        SecItemAdd(newItem as CFDictionary, nil)
    }
    
    static func load() -> XtreamCredentials? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let creds = try? JSONDecoder().decode(XtreamCredentials.self, from: data) else {
            return nil
        }
        return creds
    }
    
    static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Xtream API Client
enum XtreamError: LocalizedError {
    case invalidURL
    case requestFailed(String)
    
    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid server URL. Check your address and try again."
        case .requestFailed(let msg): return msg
        }
    }
}

actor XtreamAPI {
    func authenticateAndFetch(creds: XtreamCredentials) async throws -> (movies: [MediaItem], series: [MediaItem]) {
        async let moviesTask = fetchVOD(creds: creds)
        async let seriesTask = fetchSeries(creds: creds)
        return try await (moviesTask, seriesTask)
    }
    
    private func buildURL(creds: XtreamCredentials, action: String, extra: [URLQueryItem] = []) throws -> URL {
        guard var components = URLComponents(string: "\(creds.normalizedBaseURL)/player_api.php") else {
            throw XtreamError.invalidURL
        }
        var items = [
            URLQueryItem(name: "username", value: creds.username),
            URLQueryItem(name: "password", value: creds.password),
            URLQueryItem(name: "action", value: action)
        ]
        items.append(contentsOf: extra)
        components.queryItems = items
        guard let url = components.url else { throw XtreamError.invalidURL }
        return url
    }
    
    private func fetchVOD(creds: XtreamCredentials) async throws -> [MediaItem] {
        let url = try buildURL(creds: creds, action: "get_vod_streams")
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw XtreamError.requestFailed("Server rejected login or VOD request.")
        }
        let decoded = try JSONDecoder().decode([XtreamVODResponse].self, from: data)
        return decoded.compactMap { vod in
            guard let id = vod.stream_id, let name = vod.name else { return nil }
            return MediaItem(
                id: "movie_\(id)",
                title: name,
                type: .movie,
                rating: vod.rating ?? "8.0",
                year: "HD",
                genre: "Movie",
                plot: "Available to stream directly from your Xtream server.",
                posterURL: vod.stream_icon,
                backdropURL: vod.stream_icon,
                streamExtension: vod.container_extension ?? "mp4",
                streamId: id
            )
        }
    }
    
    private func fetchSeries(creds: XtreamCredentials) async throws -> [MediaItem] {
        let url = try buildURL(creds: creds, action: "get_series")
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw XtreamError.requestFailed("Server rejected login or Series request.")
        }
        let decoded = try JSONDecoder().decode([XtreamSeriesResponse].self, from: data)
        return decoded.compactMap { show in
            guard let id = show.series_id, let name = show.name else { return nil }
            return MediaItem(
                id: "series_\(id)",
                title: name,
                type: .series,
                rating: show.rating ?? "8.5",
                year: String((show.releaseDate ?? "2024").prefix(4)),
                genre: show.genre ?? "Series",
                plot: show.plot ?? "No description provided by server.",
                posterURL: show.cover,
                backdropURL: show.backdrop_path?.first ?? show.cover,
                streamExtension: "mp4",
                streamId: id
            )
        }
    }
    
    func fetchEpisodes(creds: XtreamCredentials, seriesId: Int) async throws -> [EpisodeItem] {
        let url = try buildURL(
            creds: creds,
            action: "get_series_info",
            extra: [URLQueryItem(name: "series_id", value: String(seriesId))]
        )
        let (data, _) = try await URLSession.shared.data(from: url)
        let decoded = try JSONDecoder().decode(XtreamSeriesInfoResponse.self, from: data)
        let rawEpisodes = decoded.episodes?.values.flatMap { $0 } ?? []
        return rawEpisodes
            .sorted { ($0.episode_num ?? 0) < ($1.episode_num ?? 0) }
            .compactMap { ep in
                guard let id = ep.id else { return nil }
                let ext = ep.container_extension ?? "mp4"
                let streamURL = URL(string: "\(creds.normalizedBaseURL)/series/\(creds.username)/\(creds.password)/\(id).\(ext)")
                return EpisodeItem(
                    id: id,
                    number: ep.episode_num ?? 1,
                    title: ep.title ?? "Episode \(ep.episode_num ?? 1)",
                    duration: ep.info?.duration ?? "45m",
                    thumbnailURL: ep.info?.movie_image,
                    streamURL: streamURL
                )
            }
    }
}

// MARK: - App State Store
@MainActor
final class StreamBoxStore: ObservableObject {
    @Published var credentials: XtreamCredentials?
    @Published var movies: [MediaItem] = []
    @Published var series: [MediaItem] = []
    @Published var savedIds: Set<String> = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    
    private let api = XtreamAPI()
    
    init() {
        self.credentials = KeychainStore.load()
        if let creds = self.credentials {
            Task { await login(creds: creds) }
        }
    }
    
    var allItems: [MediaItem] { series + movies }
    
    func login(creds: XtreamCredentials) async {
        isLoading = true
        errorMessage = nil
        do {
            let result = try await api.authenticateAndFetch(creds: creds)
            self.credentials = creds
            self.movies = result.movies
            self.series = result.series
            KeychainStore.save(creds)
        } catch {
            self.errorMessage = error.localizedDescription
        }
        isLoading = false
    }
    
    func logout() {
        KeychainStore.clear()
        credentials = nil
        movies = []
        series = []
    }
    
    func toggleSaved(_ item: MediaItem) {
        if savedIds.contains(item.id) {
            savedIds.remove(item.id)
        } else {
            savedIds.insert(item.id)
        }
    }
    
    func movieStreamURL(for item: MediaItem) -> URL? {
        guard let creds = credentials else { return nil }
        return URL(string: "\(creds.normalizedBaseURL)/movie/\(creds.username)/\(creds.password)/\(item.streamId).\(item.streamExtension)")
    }
    
    func loadEpisodes(for item: MediaItem) async -> [EpisodeItem] {
        guard let creds = credentials, item.type == .series else { return [] }
        return (try? await api.fetchEpisodes(creds: creds, seriesId: item.streamId)) ?? []
    }
}

// MARK: - Root Router
struct RootView: View {
    @EnvironmentObject var store: StreamBoxStore
    
    var body: some View {
        if store.credentials != nil && !store.allItems.isEmpty {
            MainTabView()
        } else {
            LoginView()
        }
    }
}

// MARK: - Login Screen
struct LoginView: View {
    @EnvironmentObject var store: StreamBoxStore
    @State private var serverURL = ""
    @State private var username = ""
    @State private var password = ""
    
    var body: some View {
        ZStack {
            Color.sbBackground.ignoresSafeArea()
            VStack(spacing: 24) {
                VStack(spacing: 8) {
                    Image(systemName: "play.tv.fill")
                        .font(.system(size: 52))
                        .foregroundColor(.sbAccent)
                    Text("StreamBox")
                        .font(.largeTitle.bold())
                        .foregroundColor(.white)
                    Text("Connect your Xtream Codes IPTV Server")
                        .font(.subheadline)
                        .foregroundColor(.sbSecondaryText)
                }
                .padding(.top, 40)
                
                VStack(spacing: 14) {
                    TextField("Server URL (e.g. http://example.com:8080)", text: $serverURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding()
                        .background(Color.sbCard)
                        .cornerRadius(12)
                    
                    TextField("Username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding()
                        .background(Color.sbCard)
                        .cornerRadius(12)
                    
                    SecureField("Password", text: $password)
                        .padding()
                        .background(Color.sbCard)
                        .cornerRadius(12)
                }
                .foregroundColor(.white)
                
                if let error = store.errorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundColor(.red)
                        .multilineTextAlignment(.center)
                }
                
                Button {
                    let creds = XtreamCredentials(serverURL: serverURL, username: username, password: password)
                    Task { await store.login(creds: creds) }
                } label: {
                    HStack {
                        if store.isLoading {
                            ProgressView().tint(.black)
                        } else {
                            Text("Sign In & Load Library")
                                .fontWeight(.bold)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(Color.sbAccent)
                    .foregroundColor(.black)
                    .cornerRadius(14)
                }
                .disabled(serverURL.isEmpty || username.isEmpty || password.isEmpty || store.isLoading)
                
                Spacer()
            }
            .padding(24)
        }
    }
}

// MARK: - Main Tab Navigation
struct MainTabView: View {
    var body: some View {
        TabView {
            HomeView()
                .tabItem { Label("Home", systemImage: "house.fill") }
            SearchView()
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
            SavedView()
                .tabItem { Label("Saved", systemImage: "bookmark.fill") }
            ProfileView()
                .tabItem { Label("Profile", systemImage: "person.fill") }
        }
        .tint(.sbAccent)
    }
}

// MARK: - Home Screen (Matches Screenshot Layout)
struct HomeView: View {
    @EnvironmentObject var store: StreamBoxStore
    @State private var selectedFilter = "Trending"
    private let filters = ["Trending", "New", "Movies", "TV series"]
    
    var filteredItems: [MediaItem] {
        switch selectedFilter {
        case "Movies": return store.movies
        case "TV series": return store.series
        default: return store.allItems
        }
    }
    
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    // Top Category Tabs
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 18) {
                            ForEach(filters, id: \.self) { filter in
                                Button {
                                    selectedFilter = filter
                                } label: {
                                    Text(filter)
                                        .font(.subheadline.weight(selectedFilter == filter ? .bold : .regular))
                                        .foregroundColor(selectedFilter == filter ? .sbAccent : .sbSecondaryText)
                                }
                            }
                        }
                        .padding(.horizontal)
                    }
                    
                    // Featured Hero Banner
                    if let hero = filteredItems.first {
                        NavigationLink(value: hero) {
                            HeroBannerCard(item: hero)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal)
                    }
                    
                    // Recommended Carousel
                    SectionRow(title: "Recommended", items: Array(filteredItems.prefix(15)))
                    
                    // New Titles Carousel
                    SectionRow(title: "New titles", items: Array(filteredItems.dropFirst(15).prefix(15)))
                }
                .padding(.vertical)
            }
            .background(Color.sbBackground.ignoresSafeArea())
            .navigationDestination(for: MediaItem.self) { item in
                MediaDetailView(item: item)
            }
        }
    }
}

struct HeroBannerCard: View {
    let item: MediaItem
    
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            AsyncImage(url: URL(string: item.backdropURL ?? item.posterURL ?? "")) { img in
                img.resizable().scaledToFill()
            } placeholder: {
                Color.sbCard
            }
            .frame(height: 360)
            .clipped()
            .overlay(
                LinearGradient(
                    colors: [.clear, .black.opacity(0.4), .black.opacity(0.95)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "star.fill").foregroundColor(.sbAccent).font(.caption)
                    Text(item.rating).font(.caption.bold()).foregroundColor(.white)
                    TagPill(text: item.genre)
                    TagPill(text: item.year)
                }
                Text(item.title)
                    .font(.title2.bold())
                    .foregroundColor(.white)
                Text(item.plot)
                    .font(.caption)
                    .foregroundColor(.sbSecondaryText)
                    .lineLimit(2)
            }
            .padding()
        }
        .cornerRadius(20)
    }
}

struct SectionRow: View {
    let title: String
    let items: [MediaItem]
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.headline).foregroundColor(.white)
                Spacer()
                Text("View all >").font(.caption).foregroundColor(.sbAccent)
            }
            .padding(.horizontal)
            
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(items) { item in
                        NavigationLink(value: item) {
                            PosterCard(item: item)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
        }
    }
}

struct PosterCard: View {
    let item: MediaItem
    
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AsyncImage(url: URL(string: item.posterURL ?? "")) { img in
                img.resizable().scaledToFill()
            } placeholder: {
                Color.sbCard
            }
            .frame(width: 118, height: 170)
            .cornerRadius(12)
            .clipped()
            
            Text(item.title)
                .font(.caption.weight(.medium))
                .foregroundColor(.white)
                .lineLimit(1)
                .frame(width: 118, alignment: .leading)
        }
    }
}

struct TagPill: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.white.opacity(0.15))
            .cornerRadius(6)
    }
}

// MARK: - Detail Screen (Matches Middle Screenshot)
struct MediaDetailView: View {
    @EnvironmentObject var store: StreamBoxStore
    let item: MediaItem
    
    @State private var episodes: [EpisodeItem] = []
    @State private var activePlayerURL: URL?
    
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Backdrop
                ZStack(alignment: .bottomLeading) {
                    AsyncImage(url: URL(string: item.backdropURL ?? item.posterURL ?? "")) { img in
                        img.resizable().scaledToFill()
                    } placeholder: {
                        Color.sbCard
                    }
                    .frame(height: 320)
                    .clipped()
                    .overlay(
                        LinearGradient(
                            colors: [.clear, .sbBackground],
                            startPoint: .center,
                            endPoint: .bottom
                        )
                    )
                    
                    VStack(alignment: .leading, spacing: 8) {
                        Text(item.title)
                            .font(.largeTitle.bold())
                            .foregroundColor(.white)
                        
                        HStack(spacing: 8) {
                            HStack(spacing: 4) {
                                Image(systemName: "star.fill").foregroundColor(.sbAccent)
                                Text(item.rating)
                            }
                            .font(.caption.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.15))
                            .cornerRadius(6)
                            
                            TagPill(text: item.genre)
                            TagPill(text: item.type == .series ? "TV series" : "Movie")
                            TagPill(text: item.year)
                        }
                    }
                    .padding()
                }
                
                Text(item.plot)
                    .font(.subheadline)
                    .foregroundColor(.sbSecondaryText)
                    .padding(.horizontal)
                
                // Primary Yellow Play Button
                HStack(spacing: 12) {
                    Button {
                        if item.type == .movie {
                            activePlayerURL = store.movieStreamURL(for: item)
                        } else if let first = episodes.first?.streamURL {
                            activePlayerURL = first
                        }
                    } label: {
                        HStack {
                            Image(systemName: "play.fill")
                            Text(item.type == .series ? "Play all episodes" : "Play Movie")
                                .fontWeight(.bold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(Color.sbAccent)
                        .foregroundColor(.black)
                        .cornerRadius(14)
                    }
                    
                    Button {
                        store.toggleSaved(item)
                    } label: {
                        Image(systemName: store.savedIds.contains(item.id) ? "bookmark.fill" : "bookmark")
                            .font(.title3)
                            .foregroundColor(.sbAccent)
                            .padding(14)
                            .background(Color.sbCard)
                            .cornerRadius(14)
                    }
                }
                .padding(.horizontal)
                
                // Episodes List (for Series)
                if item.type == .series {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Episodes")
                            .font(.headline)
                            .foregroundColor(.white)
                            .padding(.horizontal)
                        
                        ForEach(episodes) { ep in
                            Button {
                                activePlayerURL = ep.streamURL
                            } label: {
                                HStack(spacing: 12) {
                                    AsyncImage(url: URL(string: ep.thumbnailURL ?? item.backdropURL ?? "")) { img in
                                        img.resizable().scaledToFill()
                                    } placeholder: {
                                        Color.sbCard
                                    }
                                    .frame(width: 110, height: 64)
                                    .cornerRadius(8)
                                    .clipped()
                                    .overlay(
                                        Image(systemName: "play.circle.fill")
                                            .font(.title2)
                                            .foregroundColor(.white.opacity(0.9))
                                    )
                                    
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("#\(ep.number) | \(ep.title)")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundColor(.white)
                                            .lineLimit(1)
                                        Text(ep.duration)
                                            .font(.caption)
                                            .foregroundColor(.sbSecondaryText)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.down.circle")
                                        .foregroundColor(.sbSecondaryText)
                                }
                                .padding(.horizontal)
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 32)
        }
        .background(Color.sbBackground.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if item.type == .series {
                episodes = await store.loadEpisodes(for: item)
            }
        }
        .fullScreenCover(item: Binding(
            get: { activePlayerURL.map { IdentifiableURL(url: $0) } },
            set: { activePlayerURL = $0?.url }
        )) { wrapped in
            VideoPlayer(player: AVPlayer(url: wrapped.url))
                .ignoresSafeArea()
        }
    }
}

struct IdentifiableURL: Identifiable {
    let id = UUID()
    let url: URL
}

// MARK: - Search Screen (Matches Right Screenshot)
struct SearchView: View {
    @EnvironmentObject var store: StreamBoxStore
    @State private var query = ""
    private let genres = ["SCI-FI", "SUPERHERO", "DRAMA", "ACTION", "COMEDY"]
    
    var results: [MediaItem] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else {
            return Array(store.allItems.prefix(18))
        }
        let q = query.lowercased()
        return store.allItems.filter {
            $0.title.lowercased().contains(q) || $0.genre.lowercased().contains(q)
        }
    }
    
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // Search Bar
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundColor(.sbSecondaryText)
                        TextField("Search movies or series...", text: $query)
                            .foregroundColor(.white)
                    }
                    .padding(12)
                    .background(Color.sbCard)
                    .cornerRadius(12)
                    .padding(.horizontal)
                    
                    // Genres Strip
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Genres").font(.headline).foregroundColor(.white).padding(.horizontal)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(genres, id: \.self) { genre in
                                    Button {
                                        query = genre
                                    } label: {
                                        Text(genre)
                                            .font(.caption.bold())
                                            .foregroundColor(.white)
                                            .padding(.horizontal, 16)
                                            .padding(.vertical, 12)
                                            .background(Color.sbCard)
                                            .cornerRadius(10)
                                    }
                                }
                            }
                            .padding(.horizontal)
                        }
                    }
                    
                    // Results Grid
                    Text(query.isEmpty ? "Recent search" : "Results (\(results.count))")
                        .font(.headline)
                        .foregroundColor(.white)
                        .padding(.horizontal)
                    
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 12)], spacing: 16) {
                        ForEach(results) { item in
                            NavigationLink(value: item) {
                                PosterCard(item: item)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }
                .padding(.vertical)
            }
            .background(Color.sbBackground.ignoresSafeArea())
            .navigationDestination(for: MediaItem.self) { item in
                MediaDetailView(item: item)
            }
        }
    }
}

// MARK: - Saved & Profile Screens
struct SavedView: View {
    @EnvironmentObject var store: StreamBoxStore
    
    var savedItems: [MediaItem] {
        store.allItems.filter { store.savedIds.contains($0.id) }
    }
    
    var body: some View {
        NavigationStack {
            ScrollView {
                if savedItems.isEmpty {
                    Text("No saved titles yet.")
                        .foregroundColor(.sbSecondaryText)
                        .padding(.top, 80)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 12)], spacing: 16) {
                        ForEach(savedItems) { item in
                            NavigationLink(value: item) {
                                PosterCard(item: item)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding()
                }
            }
            .background(Color.sbBackground.ignoresSafeArea())
            .navigationTitle("Saved")
            .navigationDestination(for: MediaItem.self) { item in
                MediaDetailView(item: item)
            }
        }
    }
}

struct ProfileView: View {
    @EnvironmentObject var store: StreamBoxStore
    
    var body: some View {
        ZStack {
            Color.sbBackground.ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "person.circle.fill")
                    .font(.system(size: 64))
                    .foregroundColor(.sbAccent)
                Text(store.credentials?.username ?? "Account")
                    .font(.title2.bold())
                    .foregroundColor(.white)
                Text(store.credentials?.normalizedBaseURL ?? "")
                    .font(.caption)
                    .foregroundColor(.sbSecondaryText)
                
                Button(role: .destructive) {
                    store.logout()
                } label: {
                    Text("Disconnect Server")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(Color.sbCard)
                        .cornerRadius(12)
                }
                .padding(.top, 24)
                Spacer()
            }
            .padding(24)
        }
    }
}
