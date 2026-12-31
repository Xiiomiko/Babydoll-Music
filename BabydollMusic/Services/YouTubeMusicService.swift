import Foundation
import SwiftUI

// MARK: - Dual Source Mode

enum AppSourceMode: String, CaseIterable, Identifiable {
    case babydoll = "babydoll"
    case youtube = "youtube"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .babydoll: return "Babydoll"
        case .youtube: return "YouTube Music"
        }
    }

    var shortLabel: String {
        switch self {
        case .babydoll: return "Babydoll"
        case .youtube: return "YouTube"
        }
    }

    var icon: String {
        switch self {
        case .babydoll: return "music.note.house.fill"
        case .youtube: return "play.circle.fill"
        }
    }
}

@MainActor
final class AppModeStore: ObservableObject {
    static let shared = AppModeStore()

    private let key = "bm.sourceMode.v1"

    @Published var mode: AppSourceMode {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: key)
        }
    }

    private init() {
        let raw = UserDefaults.standard.string(forKey: key) ?? AppSourceMode.babydoll.rawValue
        self.mode = AppSourceMode(rawValue: raw) ?? .babydoll
    }

    func toggle() {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
            mode = (mode == .babydoll) ? .youtube : .babydoll
        }
    }
}

// MARK: - Models

struct ResolvedYouTubeStream: Sendable {
    let videoId: String
    let url: URL
    let userAgent: String
    let mimeType: String
    let itag: Int
    let contentLength: Int64?
    let duration: Double?
    let expiresAt: Date

    var isValid: Bool {
        Date().addingTimeInterval(300) < expiresAt
    }
}

struct YouTubeShelf: Identifiable, Sendable {
    let id: String
    let title: String
    let tracks: [PlayableTrack]
}

struct YouTubeArtistRef: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let name: String
    let browseId: String?
    let avatarURL: URL?
}

struct YouTubeCollectionItem: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let browseId: String
    let coverURL: URL?
    var artist: String? = nil
    var isExplicit: Bool? = nil
}

struct YouTubeArtistPage: Codable, Sendable {
    let name: String
    let browseId: String?
    let bannerURL: URL?
    let description: String?
    let subscriberText: String?
    let latestRelease: YouTubeCollectionItem?
    let topSongs: [PlayableTrack]
    let albums: [YouTubeCollectionItem]
    let singlesAndEPs: [YouTubeCollectionItem]
    let videos: [PlayableTrack]
    let similarArtists: [YouTubeArtistRef]
}

struct YouTubeSearchResult: Sendable {
    let artists: [YouTubeArtistRef]
    let tracks: [PlayableTrack]
}

enum YouTubeMusicError: LocalizedError {
    case invalidURL
    case badResponse(Int)
    case unplayable(String)
    case noAudioStream

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "URL de YouTube inválida."
        case .badResponse(let code): return "YouTube respondió con error \(code)."
        case .unplayable(let reason): return reason
        case .noAudioStream: return "No se encontró stream AAC compatible para esta canción."
        }
    }
}

// MARK: - InnerTube Client Constants (isolated)

// MARK: - Dynamic InnerTube Config (auto-refreshes from music.youtube.com + optional remote yt_config.json)

private struct YTRemotePlayerClient: Codable, Sendable {
    let name: String
    let version: String
    let id: String
    let userAgent: String
    let fields: [String: String]?
}

private struct YTRemoteConfig: Codable, Sendable {
    let apiKey: String?
    let webVersion: String?
    let webRemixVersion: String?
    let playerClient: YTRemotePlayerClient?
}

private actor YouTubeConfigStore {
    static let shared = YouTubeConfigStore()

    /// Optional URL to your hosted `yt_config.json` (e.g. on Cloudflare R2 or GitHub Raw).
    /// Leave nil to rely purely on automatic scraping from music.youtube.com + compiled defaults.
    static let remoteConfigURL: URL? = URL(string: "https://raw.githubusercontent.com/Xiiomiko/Babydoll-Music-iOS/main/yt_config.json")

    private let cacheKey = "bm.yt.dynamicConfig.v1"
    private let lastRefreshKey = "bm.yt.dynamicConfig.lastRefresh.v1"
    private let refreshInterval: TimeInterval = 24 * 60 * 60

    private var config: YTRemoteConfig
    private var lastRefresh: Date?
    private var inFlight: Task<Void, Never>?

    init() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: cacheKey),
           let decoded = try? JSONDecoder().decode(YTRemoteConfig.self, from: data) {
            self.config = decoded
        } else {
            self.config = YTRemoteConfig(apiKey: nil, webVersion: nil, webRemixVersion: nil, playerClient: nil)
        }
        self.lastRefresh = d.object(forKey: lastRefreshKey) as? Date
    }

    var apiKey: String { config.apiKey ?? YTClients.apiKey }
    var webVersion: String { config.webVersion ?? YTClients.webVersion }
    var webRemixVersion: String { config.webRemixVersion ?? YTClients.webRemixVersion }
    var playerClientName: String { config.playerClient?.name ?? YTClients.VisionOS.name }
    var playerClientVersion: String { config.playerClient?.version ?? YTClients.VisionOS.version }
    var playerClientId: String { config.playerClient?.id ?? YTClients.VisionOS.id }
    var playerUserAgent: String { config.playerClient?.userAgent ?? YTClients.VisionOS.userAgent }
    var playerFields: [String: String] { config.playerClient?.fields ?? YTClients.VisionOS.fields }

    func refreshIfNeeded(session: URLSession, force: Bool = false) async {
        if !force, let last = lastRefresh, Date().timeIntervalSince(last) < refreshInterval {
            return
        }
        if let existing = inFlight {
            await existing.value
            return
        }
        let task = Task {
            await self.performRefresh(session: session)
        }
        inFlight = task
        await task.value
        inFlight = nil
    }

    private func performRefresh(session: URLSession) async {
        var nextAPIKey = config.apiKey
        var nextWebVersion = config.webVersion
        var nextWebRemixVersion = config.webRemixVersion
        var nextPlayerClient = config.playerClient
        var updated = false

        // 1. Optional remote yt_config.json (lets you swap playerClient remotely without recompiling)
        if let url = Self.remoteConfigURL {
            var req = URLRequest(url: url, timeoutInterval: 8)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            if let (data, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let remote = try? JSONDecoder().decode(YTRemoteConfig.self, from: data) {
                if let k = remote.apiKey, !k.isEmpty { nextAPIKey = k }
                if let w = remote.webVersion, !w.isEmpty { nextWebVersion = w }
                if let r = remote.webRemixVersion, !r.isEmpty { nextWebRemixVersion = r }
                if let p = remote.playerClient { nextPlayerClient = p }
                updated = true
            }
        }

        // 2. Auto-discover latest INNERTUBE_API_KEY & INNERTUBE_CLIENT_VERSION directly from music.youtube.com
        if let url = URL(string: "https://music.youtube.com/") {
            var req = URLRequest(url: url, timeoutInterval: 10)
            req.setValue(YTClients.browserUA, forHTTPHeaderField: "User-Agent")
            req.setValue("es-ES,es;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
            if let (data, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let html = String(data: data, encoding: .utf8) {
                if let key = Self.extractRegex(#""INNERTUBE_API_KEY":"([^"]+)""#, in: html), key.hasPrefix("AIza") {
                    nextAPIKey = key
                    updated = true
                }
                if let ver = Self.extractRegex(#""INNERTUBE_CLIENT_VERSION":"([^"]+)""#, in: html), !ver.isEmpty {
                    nextWebRemixVersion = ver
                    updated = true
                }
            }
        }

        if updated {
            let merged = YTRemoteConfig(
                apiKey: nextAPIKey,
                webVersion: nextWebVersion,
                webRemixVersion: nextWebRemixVersion,
                playerClient: nextPlayerClient
            )
            self.config = merged
            let d = UserDefaults.standard
            if let encoded = try? JSONEncoder().encode(merged) {
                d.set(encoded, forKey: cacheKey)
            }
        }
        let now = Date()
        self.lastRefresh = now
        UserDefaults.standard.set(now, forKey: lastRefreshKey)
    }

    private static func extractRegex(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }
}

private enum YTClients {
    static let apiKey = "AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8"
    static let browserUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
    static let webVersion = "2.20260903.01.00"
    static let webRemixVersion = "1.20260901.12.00"

    enum VisionOS {
        static let name = "VISIONOS"
        static let version = "1.02"
        static let id = "101"
        static let userAgent = "com.google.visionos.youtube/1.02(RealityDevice14,1; U; CPU visionOS 25_6_0 like Mac OS X; GB)"
        static let fields: [String: String] = [
            "clientScreen": "WATCH",
            "platform": "MOBILE",
            "deviceMake": "Apple",
            "deviceModel": "RealityDevice14,1",
            "osName": "visionOS",
            "osVersion": "25.6.0.23O471"
        ]
    }
}

// MARK: - Visitor Identity (6h TTL)

private actor YouTubeVisitorIdentity {
    private let session: URLSession
    private let ttl: TimeInterval = 6 * 60 * 60
    private var token: String?
    private var mintedAt: Date?
    private var vetted: String?
    private var inFlight: Task<String?, Never>?

    private enum Keys {
        static let token = "bm.yt.visitorData.token"
        static let mintedAt = "bm.yt.visitorData.mintedAt"
        static let vetted = "bm.yt.visitorData.vetted"
    }

    init(session: URLSession) {
        self.session = session
        let d = UserDefaults.standard
        token = d.string(forKey: Keys.token)
        mintedAt = d.object(forKey: Keys.mintedAt) as? Date
        vetted = d.string(forKey: Keys.vetted)
    }

    var cached: String? { token }

    func current() async -> String? {
        if let token, let mintedAt, Date().timeIntervalSince(mintedAt) < ttl, mintedAt <= Date() {
            return token
        }
        return await mint() ?? token
    }

    func replace(_ refused: String?) async -> String? {
        if let token, token != refused { return token }
        token = nil
        mintedAt = nil
        return await mint()
    }

    func isVetted(_ candidate: String) -> Bool { vetted == candidate }

    func markVetted(_ candidate: String) {
        vetted = candidate
        UserDefaults.standard.set(candidate, forKey: Keys.vetted)
    }

    private func mint() async -> String? {
        if let inFlight { return await inFlight.value }
        let task = Task { await Self.requestToken(session: session) }
        inFlight = task
        let fresh = await task.value
        inFlight = nil
        if let fresh {
            token = fresh
            mintedAt = Date()
            let d = UserDefaults.standard
            d.set(fresh, forKey: Keys.token)
            d.set(mintedAt, forKey: Keys.mintedAt)
        }
        return fresh
    }

    private static func requestToken(session: URLSession) async -> String? {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false") else {
            return nil
        }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(YTClients.browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        let body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB",
                    "clientVersion": await YouTubeConfigStore.shared.webVersion,
                    "hl": "es",
                    "gl": "US"
                ]
            ]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ctx = json["responseContext"] as? [String: Any],
              let raw = ctx["visitorData"] as? String, !raw.isEmpty else {
            return nil
        }
        return raw
            .replacingOccurrences(of: "%3D", with: "=")
            .replacingOccurrences(of: "%3d", with: "=")
    }
}

// MARK: - YouTube Music Service (completely isolated from R2)

@MainActor
final class YouTubeMusicService: ObservableObject {
    static let shared = YouTubeMusicService()

    @Published private(set) var recentTracks: [PlayableTrack] = []
    @Published private(set) var recentSearches: [String] = []
    @Published private(set) var followedArtists: [YouTubeArtistRef] = []
    @Published private(set) var homeShelves: [YouTubeShelf] = []
    @Published private(set) var isLoadingHome = false
    @Published private(set) var homeError: String?
    @Published private(set) var recentAlbums: [YouTubeCollectionItem] = []
    @Published private(set) var favoriteAlbums: [YouTubeCollectionItem] = []
    @Published private(set) var suggestedArtists: [YouTubeArtistRef] = []
    @Published private(set) var suggestedTracks: [PlayableTrack] = []
    @Published private(set) var suggestedAlbums: [YouTubeCollectionItem] = []
    private var lastRecommendationSeed: String = ""
    private var isLoadingRecommendations = false

    private let session: URLSession
    private let visitor: YouTubeVisitorIdentity
    private var streamCache: [String: ResolvedYouTubeStream] = [:]
    private var artistBrowseIDByTrack: [String: String] = [:]
    private var artistBrowseIDByName: [String: String] = [:]
    private struct CachedArtistPageEntry: Codable {
        let page: YouTubeArtistPage
        let cachedAt: Date
    }

    private var artistPageCache: [String: CachedArtistPageEntry] = [:]
    private var didLoadArtistPageDiskCache = false
    private let artistPageTTL: TimeInterval = 7 * 24 * 60 * 60

    private static var artistPageDiskCacheURL: URL {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let dir = appSupport.appendingPathComponent("BabydollMusicCache", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableDir = dir
            try? mutableDir.setResourceValues(values)
        }
        return dir.appendingPathComponent("BMArtistPagesCache_v1.json")
    }

    private func loadArtistPageDiskCacheIfNeeded() {
        guard !didLoadArtistPageDiskCache else { return }
        didLoadArtistPageDiskCache = true
        guard let data = try? Data(contentsOf: Self.artistPageDiskCacheURL),
              let decoded = try? JSONDecoder().decode([String: CachedArtistPageEntry].self, from: data) else {
            return
        }
        let now = Date()
        artistPageCache = decoded.filter { now.timeIntervalSince($0.value.cachedAt) < artistPageTTL }
    }

    private func persistArtistPageDiskCache() {
        let snapshot = artistPageCache
        let url = Self.artistPageDiskCacheURL
        DispatchQueue.global(qos: .utility).async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    /// Returns a cached artist page immediately (0 ms, persisted across relaunches) so revisiting an artist never shows a spinner or error.
    func cachedArtistPage(name: String, browseId: String? = nil) -> YouTubeArtistPage? {
        loadArtistPageDiskCacheIfNeeded()
        let now = Date()
        if let bid = browseId, bid.hasPrefix("UC"),
           let entry = artistPageCache[bid], now.timeIntervalSince(entry.cachedAt) < artistPageTTL {
            return entry.page
        }
        let key = Self.normalizeArtistKey(name)
        if !key.isEmpty,
           let entry = artistPageCache[key], now.timeIntervalSince(entry.cachedAt) < artistPageTTL {
            return entry.page
        }
        return nil
    }

    private func storeArtistPageCache(_ page: YouTubeArtistPage, queriedName: String) {
        loadArtistPageDiskCacheIfNeeded()
        let now = Date()
        let entry = CachedArtistPageEntry(page: page, cachedAt: now)
        let key = Self.normalizeArtistKey(queriedName)
        if !key.isEmpty {
            artistPageCache[key] = entry
        }
        let pageKey = Self.normalizeArtistKey(page.name)
        if !pageKey.isEmpty {
            artistPageCache[pageKey] = entry
        }
        if let bid = page.browseId, bid.hasPrefix("UC") {
            artistPageCache[bid] = entry
        }
        if artistPageCache.count > 80 {
            artistPageCache = artistPageCache.filter { now.timeIntervalSince($0.value.cachedAt) < artistPageTTL }
        }
        persistArtistPageDiskCache()
    }
    private var albumBrowseIDByTrack: [String: String] = [:]
    private var resolvedDurations: [String: Double] = [:]

    private let resolvedDurationsKey = "bm.yt.resolvedDurations.v1"
    private let recentTracksKey = "bm.yt.recentTracks.v1"
    private let recentSearchesKey = "bm.yt.recentSearches.v1"
    private let followedArtistsKey = "bm.yt.followedArtists.v1"
    private let recentAlbumsKey = "bm.yt.recentAlbums.v1"
    private let favoriteAlbumsKey = "bm.yt.favoriteAlbums.v1"

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 5.0
        config.timeoutIntervalForResource = 12.0
        config.httpMaximumConnectionsPerHost = 6
        let s = URLSession(configuration: config)
        self.session = s
        self.visitor = YouTubeVisitorIdentity(session: s)
        loadPersistedState()
        Task.detached(priority: .utility) { [s] in
            await YouTubeConfigStore.shared.refreshIfNeeded(session: s)
        }
    }

    // MARK: - Isolated History & Followed Artists

    private func loadPersistedState() {
        if let data = UserDefaults.standard.data(forKey: recentTracksKey),
           let decoded = try? JSONDecoder().decode([PlayableTrack].self, from: data) {
            recentTracks = decoded.map { t in
                PlayableTrack(
                    id: t.id,
                    code: t.code,
                    rawPos: t.rawPos,
                    msgID: t.msgID,
                    title: t.title,
                    artist: t.artist,
                    collectionTitle: t.collectionTitle,
                    year: t.year,
                    duration: t.duration,
                    coverURL: t.coverURL.map { Self.upgradeArtworkURL($0, size: 1200) },
                    thumbURL: (t.thumbURL ?? t.coverURL).map { Self.upgradeArtworkURL($0, size: 544) }
                )
            }
        }
        if let saved = UserDefaults.standard.stringArray(forKey: recentSearchesKey) {
            recentSearches = saved
        }
        if let savedDurations = UserDefaults.standard.dictionary(forKey: resolvedDurationsKey) as? [String: Double] {
            resolvedDurations = savedDurations
        }
        if let data = UserDefaults.standard.data(forKey: followedArtistsKey),
           let decoded = try? JSONDecoder().decode([YouTubeArtistRef].self, from: data) {
            followedArtists = decoded.map { a in
                YouTubeArtistRef(
                    id: a.id,
                    name: a.name,
                    browseId: a.browseId,
                    avatarURL: a.avatarURL.map { Self.upgradeArtworkURL($0, size: 1200) }
                )
            }
            for a in decoded {
                if let bid = a.browseId {
                    artistBrowseIDByName[a.name.lowercased()] = bid
                }
            }
        }
        if let data = UserDefaults.standard.data(forKey: recentAlbumsKey),
           let decoded = try? JSONDecoder().decode([YouTubeCollectionItem].self, from: data) {
            recentAlbums = decoded.map { a in
                YouTubeCollectionItem(
                    id: a.id,
                    title: a.title,
                    subtitle: a.subtitle,
                    browseId: a.browseId,
                    coverURL: a.coverURL.map { Self.upgradeArtworkURL($0, size: 1200) },
                    artist: a.artist
                )
            }
        }
        if let data = UserDefaults.standard.data(forKey: favoriteAlbumsKey),
           let decoded = try? JSONDecoder().decode([YouTubeCollectionItem].self, from: data) {
            favoriteAlbums = decoded.map { a in
                YouTubeCollectionItem(
                    id: a.id,
                    title: a.title,
                    subtitle: a.subtitle,
                    browseId: a.browseId,
                    coverURL: a.coverURL.map { Self.upgradeArtworkURL($0, size: 1200) },
                    artist: a.artist
                )
            }
        }
    }

    func recordRecentTrack(_ track: PlayableTrack) {
        guard track.code == "yt" else { return }
        let upgraded = PlayableTrack(
            id: track.id,
            code: track.code,
            rawPos: track.rawPos,
            msgID: track.msgID,
            title: track.title,
            artist: track.artist,
            collectionTitle: track.collectionTitle,
            year: track.year,
            duration: track.duration,
            coverURL: track.coverURL.map { Self.upgradeArtworkURL($0, size: 1200) },
            thumbURL: (track.thumbURL ?? track.coverURL).map { Self.upgradeArtworkURL($0, size: 544) }
        )
        recentTracks.removeAll { $0.id == upgraded.id }
        recentTracks.insert(upgraded, at: 0)
        if recentTracks.count > 24 {
            recentTracks = Array(recentTracks.prefix(24))
        }
        if let data = try? JSONEncoder().encode(recentTracks) {
            UserDefaults.standard.set(data, forKey: recentTracksKey)
        }
    }

    func recordSearch(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recentSearches.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        recentSearches.insert(trimmed, at: 0)
        if recentSearches.count > 12 {
            recentSearches = Array(recentSearches.prefix(12))
        }
        UserDefaults.standard.set(recentSearches, forKey: recentSearchesKey)
    }

    func clearRecentSearches() {
        recentSearches.removeAll()
        UserDefaults.standard.removeObject(forKey: recentSearchesKey)
    }

    func removeRecentSearch(_ query: String) {
        recentSearches.removeAll { $0 == query }
        UserDefaults.standard.set(recentSearches, forKey: recentSearchesKey)
    }

    func isFollowingArtist(name: String, browseId: String?) -> Bool {
        if let browseId, followedArtists.contains(where: { $0.browseId == browseId }) {
            return true
        }
        return followedArtists.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    func toggleFollowArtist(_ artist: YouTubeArtistRef) {
        if let idx = followedArtists.firstIndex(where: {
            ($0.browseId != nil && $0.browseId == artist.browseId) ||
            $0.name.caseInsensitiveCompare(artist.name) == .orderedSame
        }) {
            followedArtists.remove(at: idx)
        } else {
            followedArtists.insert(artist, at: 0)
        }
        if let data = try? JSONEncoder().encode(followedArtists) {
            UserDefaults.standard.set(data, forKey: followedArtistsKey)
        }
    }

    func recordRecentAlbum(_ album: YouTubeCollectionItem) {
        guard !album.browseId.isEmpty else { return }
        let upgraded = YouTubeCollectionItem(
            id: album.browseId,
            title: album.title,
            subtitle: album.subtitle,
            browseId: album.browseId,
            coverURL: album.coverURL.map { Self.upgradeArtworkURL($0, size: 1200) },
            artist: album.artist
        )
        recentAlbums.removeAll { $0.browseId == upgraded.browseId }
        recentAlbums.insert(upgraded, at: 0)
        if recentAlbums.count > 18 {
            recentAlbums = Array(recentAlbums.prefix(18))
        }
        if let data = try? JSONEncoder().encode(recentAlbums) {
            UserDefaults.standard.set(data, forKey: recentAlbumsKey)
        }
    }

    func isFavoriteAlbum(browseId: String) -> Bool {
        favoriteAlbums.contains { $0.browseId == browseId }
    }

    func toggleFavoriteAlbum(_ album: YouTubeCollectionItem) {
        if let idx = favoriteAlbums.firstIndex(where: { $0.browseId == album.browseId }) {
            favoriteAlbums.remove(at: idx)
        } else {
            let upgraded = YouTubeCollectionItem(
                id: album.browseId,
                title: album.title,
                subtitle: album.subtitle,
                browseId: album.browseId,
                coverURL: album.coverURL.map { Self.upgradeArtworkURL($0, size: 1200) },
                artist: album.artist
            )
            favoriteAlbums.insert(upgraded, at: 0)
        }
        if let data = try? JSONEncoder().encode(favoriteAlbums) {
            UserDefaults.standard.set(data, forKey: favoriteAlbumsKey)
        }
    }

    private static let genericArtistLabels: Set<String> = [
        "youtube music", "canción", "cancion", "song", "video", "vídeo",
        "álbum", "album", "sencillo", "single", "ep", "playlist",
        "lista de reproducción", "lista", "podcast", "episodio", "episode",
        "artista", "artist", "perfil", "profile", "canal", "channel",
        "música", "musica", "music", "desconocido", "unknown"
    ]

    private static func normalizeArtistKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es"))
            .lowercased()
    }

    private static func isGenericLabel(_ raw: String) -> Bool {
        let key = normalizeArtistKey(raw)
        if key.isEmpty || genericArtistLabels.contains(key) { return true }
        if key.contains("oyentes mensuales") || key.contains("monthly listener") ||
           key.contains("suscriptores") || key.contains("subscribers") ||
           key.contains("reproducciones") || key.contains("views") ||
           key.contains("vistas") {
            return true
        }
        return false
    }

    private static func isValidArtistMatch(query: String, candidate: String) -> Bool {
        let q = normalizeArtistKey(query)
        let c = normalizeArtistKey(candidate)
        guard !q.isEmpty, !c.isEmpty else { return false }
        if q == c { return true }
        if c.hasPrefix(q) || q.hasPrefix(c) { return true }
        // Allow partial match only when the shorter side is reasonably specific (>= 4 chars)
        if min(q.count, c.count) >= 4 && (c.contains(q) || q.contains(c)) {
            return true
        }
        return false
    }

    func cachedArtistBrowseId(for track: PlayableTrack) -> String? {
        if let byTrack = artistBrowseIDByTrack[track.id] {
            return byTrack
        }
        let cleaned = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !Self.isGenericLabel(cleaned) else { return nil }
        return artistBrowseIDByName[Self.normalizeArtistKey(cleaned)]
    }

    private func recordArtistLinks(_ map: [String: String], byName: [String: String], albumByTrack: [String: String] = [:]) {
        for (k, v) in map where v.hasPrefix("UC") {
            artistBrowseIDByTrack[k] = v
        }
        for (k, v) in byName where v.hasPrefix("UC") && !Self.isGenericLabel(k) {
            artistBrowseIDByName[Self.normalizeArtistKey(k)] = v
        }
        for (k, v) in albumByTrack where v.hasPrefix("MPREb_") || v.hasPrefix("OLAK5uy_") {
            albumBrowseIDByTrack[k] = v
        }
    }

    // MARK: - Search (WEB_REMIX)

    func search(query: String) async throws -> [PlayableTrack] {
        let res = try await searchAll(query: query)
        return res.tracks
    }

    // Official InnerTube WEB_REMIX search filter params
    private static let artistsSearchParams = "EgWKAQIgAWoKEAkQBRAKEAMQBA%3D%3D"
    private static let songsSearchParams   = "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D"
    private static let albumsSearchParams  = "EgWKAQIYAWoKEAkQBRAKEAMQBA%3D%3D"

    func cachedAlbumBrowseId(for track: PlayableTrack) -> String? {
        albumBrowseIDByTrack[track.id]
    }

    func cachedDuration(for videoId: String) -> Double? {
        guard let d = resolvedDurations[videoId], d.isFinite, d > 0 else { return nil }
        return d
    }

    func recordResolvedDuration(_ duration: Double, for videoId: String) {
        guard duration.isFinite, duration > 0, !videoId.isEmpty else { return }
        resolvedDurations[videoId] = duration
        if resolvedDurations.count > 250 {
            let keepKeys = Array(resolvedDurations.keys.suffix(200))
            var trimmed: [String: Double] = [:]
            for k in keepKeys { trimmed[k] = resolvedDurations[k] }
            resolvedDurations = trimmed
        }
        UserDefaults.standard.set(resolvedDurations, forKey: resolvedDurationsKey)

        // Keep recentTracks in sync so duration is already correct at millisecond 0 on replay
        let trackID = "yt_\(videoId)"
        if let idx = recentTracks.firstIndex(where: { $0.id == trackID }),
           abs(recentTracks[idx].duration - duration) > 0.5 {
            let t = recentTracks[idx]
            recentTracks[idx] = PlayableTrack(
                id: t.id,
                code: t.code,
                rawPos: t.rawPos,
                msgID: t.msgID,
                title: t.title,
                artist: t.artist,
                collectionTitle: t.collectionTitle,
                year: t.year,
                duration: duration,
                coverURL: t.coverURL,
                thumbURL: t.thumbURL
            )
            if let data = try? JSONEncoder().encode(recentTracks) {
                UserDefaults.standard.set(data, forKey: recentTracksKey)
            }
        }
    }

    func resolveAlbum(for track: PlayableTrack) async -> YouTubeCollectionItem? {
        // 1. Cached direct album browseId from when the song was parsed
        if let bid = albumBrowseIDByTrack[track.id], !bid.isEmpty {
            return YouTubeCollectionItem(
                id: bid,
                title: Self.isGenericLabel(track.collectionTitle) ? track.title : track.collectionTitle,
                subtitle: track.artist,
                browseId: bid,
                coverURL: track.coverURL
            )
        }

        // 2. Search YouTube Music official Albums filter using album title (if real) or track title + artist
        let artistPart = Self.isGenericLabel(track.artist) ? "" : track.artist
        let titlePart = Self.isGenericLabel(track.collectionTitle) ? track.title : track.collectionTitle
        let query = "\(titlePart) \(artistPart)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }

        guard let json = try? await postWebRemix(
            endpoint: "search",
            body: ["query": query, "params": Self.albumsSearchParams]
        ) else { return nil }

        var candidates: [YouTubeCollectionItem] = []
        Self.collectAlbumItems(in: json, into: &candidates)
        guard !candidates.isEmpty else { return nil }

        let targetAlbum = Self.normalizeArtistKey(titlePart)
        let targetArtist = Self.normalizeArtistKey(artistPart)

        let best = candidates.first(where: { item in
            let it = Self.normalizeArtistKey(item.title)
            let isub = Self.normalizeArtistKey(item.subtitle)
            return it == targetAlbum && (targetArtist.isEmpty || isub.contains(targetArtist))
        }) ?? candidates.first(where: { item in
            let isub = Self.normalizeArtistKey(item.subtitle)
            return !targetArtist.isEmpty && isub.contains(targetArtist)
        }) ?? candidates.first

        if let best {
            albumBrowseIDByTrack[track.id] = best.browseId
        }
        return best
    }

    /// Queries Apple's public iTunes Search API for popularity-ranked artist names
    /// matching a prefix or partial query (e.g. "Mich" -> ["Michael Jackson", "Michael Bublé", ...]).
    private static func fetchPopularArtistNames(matching query: String) async -> [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2,
              let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://itunes.apple.com/search?term=\(encoded)&entity=musicArtist&limit=6") else {
            return []
        }
        var req = URLRequest(url: url, timeoutInterval: 4)
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else {
            return []
        }
        let normQ = normalizeArtistKey(q)
        var seen = Set<String>()
        var names: [String] = []
        for item in results {
            guard let name = (item["artistName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { continue }
            let norm = normalizeArtistKey(name)
            guard (norm.hasPrefix(normQ) || norm.contains(normQ)), seen.insert(norm).inserted else { continue }
            names.append(name)
        }
        return names
    }

    func searchArtists(query: String) async throws -> [YouTubeArtistRef] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        async let ytReq = postWebRemix(
            endpoint: "search",
            body: ["query": trimmed, "params": Self.artistsSearchParams]
        )
        async let popularNamesReq = Self.fetchPopularArtistNames(matching: trimmed)

        let json = try await ytReq
        let popularNames = await popularNamesReq
        var artists = Self.extractArtists(from: json, strictArtistsFilter: true)

        // If the #1 popularity-ranked artist isn't in YouTube's strict list for a short prefix
        // (e.g. "Mich" burying "Michael Jackson"), fetch their verified YT Music artist page directly.
        if let topPopular = popularNames.first {
            let normTop = Self.normalizeArtistKey(topPopular)
            let alreadyPresent = artists.contains { Self.normalizeArtistKey($0.name) == normTop }
            if !alreadyPresent,
               let topJSON = try? await postWebRemix(
                   endpoint: "search",
                   body: ["query": topPopular, "params": Self.artistsSearchParams]
               ) {
                let topFound = Self.extractArtists(from: topJSON, strictArtistsFilter: true)
                if let exact = topFound.first(where: { Self.normalizeArtistKey($0.name) == normTop }) {
                    artists.insert(exact, at: 0)
                }
            }
        }

        // Deduplicate by browseId / normalized name while preserving order
        var seen = Set<String>()
        artists = artists.filter { artist in
            let key = artist.browseId ?? Self.normalizeArtistKey(artist.name)
            return seen.insert(key).inserted
        }

        artists = Self.rankArtists(artists, query: trimmed, popularOrder: popularNames)
        var nameToBrowse: [String: String] = [:]
        for a in artists {
            if let bid = a.browseId { nameToBrowse[a.name] = bid }
        }
        recordArtistLinks([:], byName: nameToBrowse)
        return artists
    }


    /// Searches official YouTube Music albums matching `query` (reusing `albumsSearchParams` & `collectAlbumItems`).
    func searchAlbums(query: String, limit: Int = 6) async -> [YouTubeCollectionItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let json = try? await postWebRemix(
                  endpoint: "search",
                  body: ["query": trimmed, "params": Self.albumsSearchParams]
              ) else { return [] }
        var candidates: [YouTubeCollectionItem] = []
        Self.collectAlbumItems(in: json, into: &candidates)
        var seen = Set<String>()
        return candidates.filter { seen.insert($0.browseId).inserted }.prefix(limit).map { $0 }
    }

    func searchAll(query: String) async throws -> YouTubeSearchResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return YouTubeSearchResult(artists: [], tracks: []) }

        // Query official ARTISTS filter and SONGS filter in parallel so fan accounts / random channels never pollute results
        async let artistsReq = try? postWebRemix(
            endpoint: "search",
            body: ["query": trimmed, "params": Self.artistsSearchParams]
        )
        async let songsReq = try? postWebRemix(
            endpoint: "search",
            body: ["query": trimmed, "params": Self.songsSearchParams]
        )

        let artistsJSON = await artistsReq
        let songsJSON = await songsReq

        var trackToArtist: [String: String] = [:]
        var nameToBrowse: [String: String] = [:]
        var albumToTrack: [String: String] = [:]
        var artists: [YouTubeArtistRef] = []
        var tracks: [PlayableTrack] = []

        if let artistsJSON {
            artists = Self.extractArtists(from: artistsJSON, strictArtistsFilter: true)
        }
        if let songsJSON {
            tracks = Self.extractTracks(from: songsJSON, artistByTrack: &trackToArtist, artistByName: &nameToBrowse, albumByTrack: &albumToTrack)
        }

        // Only fall back to unfiltered search if both filtered endpoints returned empty
        if artists.isEmpty || tracks.isEmpty {
            if let fallbackJSON = try? await postWebRemix(endpoint: "search", body: ["query": trimmed]) {
                if artists.isEmpty {
                    artists = Self.extractArtists(from: fallbackJSON, strictArtistsFilter: false)
                }
                if tracks.isEmpty {
                    tracks = Self.extractTracks(from: fallbackJSON, artistByTrack: &trackToArtist, artistByName: &nameToBrowse, albumByTrack: &albumToTrack)
                }
            }
        }

        artists = Self.rankArtists(artists, query: trimmed)
        // Store verified artist mappings last so official artist pages always win
        for a in artists {
            if let bid = a.browseId, bid.hasPrefix("UC") {
                nameToBrowse[a.name] = bid
            }
        }
        recordArtistLinks(trackToArtist, byName: nameToBrowse, albumByTrack: albumToTrack)
        return YouTubeSearchResult(artists: artists, tracks: tracks)
    }

    // MARK: - Home Shelves (WEB_REMIX browse FEmusic_home)

    func fetchHomeShelves(forceRefresh: Bool = false) async {
        let shouldFetchHome = forceRefresh || homeShelves.isEmpty
        if shouldFetchHome {
            isLoadingHome = true
            homeError = nil
            do {
                let json = try await postWebRemix(endpoint: "browse", body: ["browseId": "FEmusic_home"])
                var trackToArtist: [String: String] = [:]
                var nameToBrowse: [String: String] = [:]
                homeShelves = Self.extractShelves(from: json, artistByTrack: &trackToArtist, artistByName: &nameToBrowse)
                recordArtistLinks(trackToArtist, byName: nameToBrowse)
            } catch {
                if homeShelves.isEmpty {
                    homeError = error.localizedDescription
                }
            }
            isLoadingHome = false
        }
        await refreshPersonalizedRecommendations(forceRefresh: forceRefresh)
    }

    /// Builds personalized suggested artists, songs, and albums from the user's listening history & followed artists.
    func refreshPersonalizedRecommendations(forceRefresh: Bool = false) async {
        guard !isLoadingRecommendations else { return }

        // Choose up to 3 seed artists from followed artists, recent tracks, or recent albums
        var seedPairs: [(name: String, browseId: String?)] = []
        var seenSeedKeys = Set<String>()

        func addSeed(name: String, browseId: String?) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = Self.normalizeArtistKey(trimmed)
            guard !key.isEmpty, !Self.isGenericLabel(trimmed), seenSeedKeys.insert(key).inserted else { return }
            seedPairs.append((trimmed, browseId))
        }

        for a in followedArtists.prefix(5) {
            addSeed(name: a.name, browseId: a.browseId)
            if seedPairs.count >= 5 { break }
        }
        for alb in favoriteAlbums.prefix(5) {
            if let aName = alb.artist {
                addSeed(name: aName, browseId: nil)
            }
            if seedPairs.count >= 5 { break }
        }
        for t in recentTracks.prefix(10) {
            addSeed(name: t.artist, browseId: cachedArtistBrowseId(for: t))
            if seedPairs.count >= 5 { break }
        }
        for alb in recentAlbums.prefix(6) {
            if let aName = alb.artist {
                addSeed(name: aName, browseId: nil)
            }
            if seedPairs.count >= 5 { break }
        }

        let seedSignature = seedPairs.map { $0.name.lowercased() }.joined(separator: "|")
        if !forceRefresh && !suggestedTracks.isEmpty && seedSignature == lastRecommendationSeed {
            return
        }
        lastRecommendationSeed = seedSignature

        guard !seedPairs.isEmpty else {
            // Fall back to home shelves if the user has no listening history yet
            var fallbackArtists: [YouTubeArtistRef] = []
            var seenArtists = Set<String>()
            var fallbackTracks: [PlayableTrack] = []
            var seenTracks = Set<String>()
            for track in homeShelves.flatMap({ $0.tracks }) {
                if seenTracks.insert(track.id).inserted { fallbackTracks.append(track) }
                let aKey = Self.normalizeArtistKey(track.artist)
                if !aKey.isEmpty, !Self.isGenericLabel(track.artist), seenArtists.insert(aKey).inserted {
                    fallbackArtists.append(
                        YouTubeArtistRef(
                            id: "home_sug_\(aKey)",
                            name: track.artist,
                            browseId: cachedArtistBrowseId(for: track),
                            avatarURL: track.coverURL ?? track.thumbURL
                        )
                    )
                }
                if fallbackTracks.count >= 16 && fallbackArtists.count >= 12 { break }
            }
            suggestedTracks = Array(fallbackTracks.prefix(16))
            suggestedArtists = Array(fallbackArtists.prefix(12))
            return
        }

        isLoadingRecommendations = true
        defer { isLoadingRecommendations = false }

        let excludedArtistKeys = Set(
            followedArtists.map { Self.normalizeArtistKey($0.name) } +
            seedPairs.map { Self.normalizeArtistKey($0.name) }
        )
        let recentTrackIDs = Set(recentTracks.map { $0.id })
        let excludedAlbumIDs = Set(
            recentAlbums.map { $0.browseId } +
            favoriteAlbums.map { $0.browseId }
        )

        struct ScoredArtist {
            var ref: YouTubeArtistRef
            var score: Int
            var hits: Int
        }
        var artistScores: [String: ScoredArtist] = [:]
        var tracksBySeed: [[PlayableTrack]] = []
        var albumsBySeed: [[YouTubeCollectionItem]] = []

        func scoreArtist(_ ref: YouTubeArtistRef, points: Int, allowSeedOrFollowed: Bool = false) {
            let key = Self.normalizeArtistKey(ref.name)
            guard !key.isEmpty, !Self.isGenericLabel(ref.name) else { return }
            if !allowSeedOrFollowed && excludedArtistKeys.contains(key) { return }
            if var existing = artistScores[key] {
                existing.score += points + 12 // Mutual similarity bonus when multiple seeds share this artist
                existing.hits += 1
                if existing.ref.avatarURL == nil, ref.avatarURL != nil {
                    existing.ref = YouTubeArtistRef(
                        id: existing.ref.id,
                        name: existing.ref.name,
                        browseId: existing.ref.browseId ?? ref.browseId,
                        avatarURL: ref.avatarURL
                    )
                } else if existing.ref.browseId == nil, ref.browseId != nil {
                    existing.ref = YouTubeArtistRef(
                        id: existing.ref.id,
                        name: existing.ref.name,
                        browseId: ref.browseId,
                        avatarURL: existing.ref.avatarURL
                    )
                }
                artistScores[key] = existing
            } else {
                artistScores[key] = ScoredArtist(ref: ref, score: points, hits: 1)
            }
        }

        for seed in seedPairs {
            if let page = try? await fetchArtist(name: seed.name, browseId: seed.browseId) {
                for (idx, sim) in page.similarArtists.enumerated() {
                    let rankWeight = max(1, 10 - idx)
                    let avatarBonus = sim.avatarURL != nil ? 3 : 0
                    scoreArtist(sim, points: rankWeight + avatarBonus)
                }
                let seedTracks = page.topSongs.filter { !recentTrackIDs.contains($0.id) }.prefix(8)
                tracksBySeed.append(Array(seedTracks))
                let seedAlbums = page.albums.filter { !excludedAlbumIDs.contains($0.browseId) }.prefix(6).map { alb -> YouTubeCollectionItem in
                    var enriched = alb
                    if enriched.artist == nil || enriched.artist?.isEmpty == true {
                        enriched.artist = page.name
                    }
                    return enriched
                }
                albumsBySeed.append(seedAlbums)
            }
        }

        // Round-robin interleave tracks & albums across all seeds so recommendations feel diverse and balanced
        var newTracks: [PlayableTrack] = []
        var seenTrackIDs = Set<String>()
        var trackIdx = 0
        while newTracks.count < 18 {
            var addedAny = false
            for list in tracksBySeed {
                if trackIdx < list.count {
                    let song = list[trackIdx]
                    if seenTrackIDs.insert(song.id).inserted {
                        newTracks.append(song)
                        addedAny = true
                    }
                }
                if newTracks.count >= 18 { break }
            }
            if !addedAny { break }
            trackIdx += 1
        }

        var newAlbums: [YouTubeCollectionItem] = []
        var seenAlbumIDs = excludedAlbumIDs
        var albumIdx = 0
        while newAlbums.count < 12 {
            var addedAny = false
            for list in albumsBySeed {
                if albumIdx < list.count {
                    let alb = list[albumIdx]
                    if seenAlbumIDs.insert(alb.browseId).inserted {
                        newAlbums.append(alb)
                        addedAny = true
                    }
                }
                if newAlbums.count >= 12 { break }
            }
            if !addedAny { break }
            albumIdx += 1
        }

        var newArtists = artistScores.values
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if lhs.hits != rhs.hits { return lhs.hits > rhs.hits }
                return (lhs.ref.avatarURL != nil) && (rhs.ref.avatarURL == nil)
            }
            .map { $0.ref }

        // Only pad with followed/shelf artists if discovery results are too sparse
        if newArtists.count < 6 {
            var existingKeys = Set(newArtists.map { Self.normalizeArtistKey($0.name) })
            for a in followedArtists {
                let k = Self.normalizeArtistKey(a.name)
                if !k.isEmpty, existingKeys.insert(k).inserted {
                    newArtists.append(a)
                }
                if newArtists.count >= 12 { break }
            }
        }
        if newTracks.count < 8 {
            for t in homeShelves.flatMap({ $0.tracks }) + recentTracks {
                if !recentTrackIDs.contains(t.id) || newTracks.count < 4 {
                    if seenTrackIDs.insert(t.id).inserted {
                        newTracks.append(t)
                    }
                }
                if newTracks.count >= 16 { break }
            }
        }

        if !newArtists.isEmpty { suggestedArtists = Array(newArtists.prefix(16)) }
        if !newTracks.isEmpty { suggestedTracks = Array(newTracks.prefix(18)) }
        if !newAlbums.isEmpty { suggestedAlbums = Array(newAlbums.prefix(12)) }
    }

    // MARK: - Artist Page (Apple Music-style from InnerTube browse + search fallback)

    func fetchArtist(name: String, browseId: String? = nil) async throws -> YouTubeArtistPage {
        let normalizedName = Self.normalizeArtistKey(name)
        var resolvedBrowseId: String? = (browseId?.hasPrefix("UC") == true) ? browseId : nil

        if resolvedBrowseId == nil, !Self.isGenericLabel(name) {
            resolvedBrowseId = artistBrowseIDByName[normalizedName]
        }

        // Discover official artist browseId using the filtered Artists search (never blindly pick an unrelated channel)
        if resolvedBrowseId == nil, !Self.isGenericLabel(name) {
            let matchedArtists = (try? await searchArtists(query: name)) ?? []
            if let exact = matchedArtists.first(where: {
                Self.normalizeArtistKey($0.name) == normalizedName
            }) {
                resolvedBrowseId = exact.browseId
            } else if let close = matchedArtists.first(where: {
                Self.isValidArtistMatch(query: name, candidate: $0.name)
            }) {
                resolvedBrowseId = close.browseId
            }
        }

        if let bid = resolvedBrowseId, bid.hasPrefix("UC") {
            let json = try await postWebRemix(endpoint: "browse", body: ["browseId": bid])
            var trackToArtist: [String: String] = [:]
            var nameToBrowse: [String: String] = [:]
            let parsed = Self.parseArtistPageWithEndpoints(
                json: json,
                fallbackName: name,
                browseId: bid,
                artistByTrack: &trackToArtist,
                artistByName: &nameToBrowse
            )
            var page = parsed.page
            // Sanity check: if browseId was guessed from cache and returned a completely unrelated artist, ignore and re-search
            if browseId == nil && !Self.isGenericLabel(name) && !Self.isValidArtistMatch(query: name, candidate: page.name) {
                artistBrowseIDByName.removeValue(forKey: normalizedName)
            } else {
                recordArtistLinks(trackToArtist, byName: nameToBrowse)
                // Expand carousel previews into the artist's full discography via moreContentButton endpoints
                async let fullAlbumsTask = fetchArtistFullCollection(endpoint: parsed.albumsMore)
                async let fullSinglesTask = fetchArtistFullCollection(endpoint: parsed.singlesMore)
                let (fullAlbums, fullSingles) = await (fullAlbumsTask, fullSinglesTask)
                let mergedAlbums = Self.sortAndDedupeCollections(page.albums + fullAlbums)
                let mergedSingles = Self.sortAndDedupeCollections(page.singlesAndEPs + fullSingles)
                let bestLatest = Self.pickLatestRelease(albums: mergedAlbums, singles: mergedSingles)
                page = YouTubeArtistPage(
                    name: page.name,
                    browseId: page.browseId,
                    bannerURL: page.bannerURL,
                    description: page.description,
                    subscriberText: page.subscriberText,
                    latestRelease: bestLatest,
                    topSongs: page.topSongs,
                    albums: mergedAlbums,
                    singlesAndEPs: mergedSingles,
                    videos: page.videos,
                    similarArtists: page.similarArtists
                )
                if !page.topSongs.isEmpty || !page.albums.isEmpty || !page.singlesAndEPs.isEmpty {
                    storeArtistPageCache(page, queriedName: name)
                    return page
                }
            }
        }

        // Graceful fallback: build artist page from YouTube Music search results
        let fallbackTracks = (try? await search(query: name)) ?? []
        let filtered = fallbackTracks.filter {
            $0.artist.localizedCaseInsensitiveContains(name) || $0.title.localizedCaseInsensitiveContains(name)
        }
        let top = filtered.isEmpty ? fallbackTracks : filtered
        return YouTubeArtistPage(
            name: name,
            browseId: resolvedBrowseId,
            bannerURL: top.first?.coverURL,
            description: nil,
            subscriberText: nil,
            latestRelease: nil,
            topSongs: Array(top.prefix(15)),
            albums: [],
            singlesAndEPs: [],
            videos: [],
            similarArtists: []
        )
    }

    // MARK: - Album / Single / EP Tracklist

    private var audioOnlyIdCache: [String: String] = [:]


    // MARK: - Collection / Album Tracks Cache (instant reopen + offline resilience)

    private var collectionTracksCache: [String: [PlayableTrack]] = [:]
    private var collectionTracksOrder: [String] = []
    private let collectionTracksCacheKey = "bm.ytCollectionTracksCache.v1"
    private var didLoadCollectionTracksCache = false

    private func loadCollectionTracksCacheIfNeeded() {
        guard !didLoadCollectionTracksCache else { return }
        didLoadCollectionTracksCache = true
        guard let data = UserDefaults.standard.data(forKey: collectionTracksCacheKey),
              let decoded = try? JSONDecoder().decode([String: [PlayableTrack]].self, from: data) else { return }
        collectionTracksCache = decoded
        collectionTracksOrder = Array(decoded.keys)
    }

    func cachedCollectionTracks(for browseId: String) -> [PlayableTrack]? {
        loadCollectionTracksCacheIfNeeded()
        guard let cached = collectionTracksCache[browseId], !cached.isEmpty else { return nil }
        return cached
    }

    private func storeCollectionTracksCache(_ tracks: [PlayableTrack], for browseId: String) {
        guard !tracks.isEmpty, !browseId.isEmpty else { return }
        loadCollectionTracksCacheIfNeeded()
        collectionTracksCache[browseId] = tracks
        collectionTracksOrder.removeAll { $0 == browseId }
        collectionTracksOrder.append(browseId)
        while collectionTracksOrder.count > 40 {
            let evicted = collectionTracksOrder.removeFirst()
            collectionTracksCache.removeValue(forKey: evicted)
        }
        if let data = try? JSONEncoder().encode(collectionTracksCache) {
            UserDefaults.standard.set(data, forKey: collectionTracksCacheKey)
        }
    }

    func fetchCollectionTracks(
        browseId: String,
        fallbackTitle: String,
        fallbackArtist: String,
        fallbackCover: URL?
    ) async throws -> [PlayableTrack] {
        var json = try await postWebRemix(endpoint: "browse", body: ["browseId": browseId])
        var trackToArtist: [String: String] = [:]
        var nameToBrowse: [String: String] = [:]
        var rawTracks = Self.extractTracks(from: json, artistByTrack: &trackToArtist, artistByName: &nameToBrowse)
        if rawTracks.isEmpty {
            // Brief retry on transient empty browse response from YouTube Music
            try? await Task.sleep(nanoseconds: 250_000_000)
            if let retryJSON = try? await postWebRemix(endpoint: "browse", body: ["browseId": browseId]) {
                json = retryJSON
                trackToArtist.removeAll()
                nameToBrowse.removeAll()
                rawTracks = Self.extractTracks(from: retryJSON, artistByTrack: &trackToArtist, artistByName: &nameToBrowse)
            }
        }
        let videoTypes = Self.extractVideoTypes(from: json)
        let baseTracks = rawTracks.map { t in
            PlayableTrack(
                id: t.id,
                code: "yt",
                rawPos: 0,
                msgID: t.msgID,
                title: t.title,
                artist: t.artist == "YouTube Music" ? fallbackArtist : t.artist,
                collectionTitle: fallbackTitle,
                year: t.year,
                duration: t.duration,
                coverURL: fallbackCover ?? t.coverURL,
                thumbURL: fallbackCover ?? t.thumbURL,
                isExplicit: t.isExplicit
            )
        }

        let isAlbum = browseId.hasPrefix("MPREb_") || browseId.hasPrefix("OLAK5uy_")
        guard isAlbum else {
            recordArtistLinks(trackToArtist, byName: nameToBrowse)
            if !baseTracks.isEmpty {
                storeCollectionTracksCache(baseTracks, for: browseId)
            }
            return baseTracks
        }

        var indexed = baseTracks
        let toResolve: [(Int, PlayableTrack, String)] = baseTracks.enumerated().compactMap { idx, t in
            let vType = videoTypes[t.msgID]
            if vType == "MUSIC_VIDEO_TYPE_OMV" || vType == "MUSIC_VIDEO_TYPE_UGC" {
                return (idx, t, vType ?? "")
            }
            return nil
        }

        if !toResolve.isEmpty {
            await withTaskGroup(of: (Int, PlayableTrack, String?).self) { group in
                for (idx, t, vType) in toResolve {
                    let origArtistBid = trackToArtist[t.id]
                    group.addTask {
                        let resolved = await self.resolveAudioTrackVersion(for: t, videoType: vType)
                        return (idx, resolved, origArtistBid)
                    }
                }
                for await (idx, resolved, origArtistBid) in group {
                    indexed[idx] = resolved
                    if let bid = origArtistBid {
                        trackToArtist[resolved.id] = bid
                    }
                }
            }
        }

        recordArtistLinks(trackToArtist, byName: nameToBrowse)
        if !indexed.isEmpty {
            storeCollectionTracksCache(indexed, for: browseId)
        }
        return indexed
    }

    private func resolveAudioTrackVersion(for track: PlayableTrack, videoType: String) async -> PlayableTrack {
        if let cachedId = audioOnlyIdCache[track.msgID], !cachedId.isEmpty {
            return Self.replacingVideoId(cachedId, on: track)
        }

        // 1. Official YouTube Music counterpart from the `next` endpoint (instant ATV studio audio)
        if let nextJson = try? await postWebRemix(
            endpoint: "next",
            body: ["videoId": track.msgID, "enablePersistentPlaylistPanel": true]
        ), let atvId = Self.extractCounterpartAudioVideoId(from: nextJson), !atvId.isEmpty {
            audioOnlyIdCache[track.msgID] = atvId
            return Self.replacingVideoId(atvId, on: track)
        }

        // 2. Fallback: filtered Songs search matching exact title & artist with ATV type
        let query = "\(track.title) \(track.artist)"
        if let searchJson = try? await postWebRemix(
            endpoint: "search",
            body: ["query": query, "params": Self.songsSearchParams]
        ) {
            var tmpA: [String: String] = [:]
            var tmpN: [String: String] = [:]
            let candidates = Self.extractTracks(from: searchJson, artistByTrack: &tmpA, artistByName: &tmpN)
            let candTypes = Self.extractVideoTypes(from: searchJson)
            let targetTitle = Self.normalizeArtistKey(track.title)
            let targetArtist = Self.normalizeArtistKey(track.artist)
            if let match = candidates.first(where: { cand in
                guard candTypes[cand.msgID] == "MUSIC_VIDEO_TYPE_ATV" else { return false }
                let candTitle = Self.normalizeArtistKey(cand.title)
                let candArtist = Self.normalizeArtistKey(cand.artist)
                let titleOk = candTitle == targetTitle || candTitle.contains(targetTitle) || targetTitle.contains(candTitle)
                let artistOk = targetArtist.isEmpty || candArtist.contains(targetArtist) || targetArtist.contains(candArtist)
                return titleOk && artistOk
            }) {
                audioOnlyIdCache[track.msgID] = match.msgID
                return Self.replacingVideoId(match.msgID, on: track)
            }
        }

        return track
    }

    private static func replacingVideoId(_ newVideoId: String, on track: PlayableTrack) -> PlayableTrack {
        PlayableTrack(
            id: "yt_\(newVideoId)",
            code: track.code,
            rawPos: track.rawPos,
            msgID: newVideoId,
            title: track.title,
            artist: track.artist,
            collectionTitle: track.collectionTitle,
            year: track.year,
            duration: track.duration,
            coverURL: track.coverURL,
            thumbURL: track.thumbURL
        )
    }

    private static func extractVideoTypes(from root: Any) -> [String: String] {
        var map: [String: String] = [:]
        func walk(_ node: Any) {
            if let dict = node as? [String: Any] {
                if let watch = dict["watchEndpoint"] as? [String: Any],
                   let vid = watch["videoId"] as? String, !vid.isEmpty,
                   let supported = watch["watchEndpointMusicSupportedConfigs"] as? [String: Any],
                   let cfg = supported["watchEndpointMusicConfig"] as? [String: Any],
                   let mType = cfg["musicVideoType"] as? String, !mType.isEmpty {
                    if map[vid] == nil || mType == "MUSIC_VIDEO_TYPE_ATV" {
                        map[vid] = mType
                    }
                }
                for v in dict.values {
                    walk(v)
                }
            } else if let arr = node as? [Any] {
                for item in arr {
                    walk(item)
                }
            }
        }
        walk(root)
        return map
    }


    // MARK: - Artist Radio / Continuous Autoplay Recommendations

    func fetchRadioTracks(
        seedTrack: PlayableTrack,
        excludingIDs: Set<String>,
        artistName: String? = nil,
        limit: Int = 20
    ) async -> [PlayableTrack] {
        var collected: [PlayableTrack] = []
        var seenIDs = excludingIDs
        var artistByTrack: [String: String] = [:]
        var artistByName: [String: String] = [:]

        let seedVideoId = seedTrack.msgID
        if !seedVideoId.isEmpty {
            let body: [String: Any] = [
                "videoId": seedVideoId,
                "playlistId": "RDAMVM\(seedVideoId)",
                "isAudioOnly": true,
                "enablePersistentPlaylistPanel": true,
                "tunerSettingValue": "AUTOMIX_SETTING_NORMAL"
            ]
            if let root = try? await postWebRemix(endpoint: "next", body: body) {
                let parsed = Self.extractPlaylistPanelTracks(
                    from: root,
                    artistByTrack: &artistByTrack,
                    artistByName: &artistByName
                )
                for track in parsed where !seenIDs.contains(track.id) {
                    seenIDs.insert(track.id)
                    collected.append(track)
                }
            }
        }

        // Fallback to artist search if radio mix returned very few or no new tracks
        if collected.count < 5, let artistName, !artistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let fallback = try? await search(query: artistName) {
                for track in fallback where !seenIDs.contains(track.id) {
                    seenIDs.insert(track.id)
                    collected.append(track)
                }
            }
        }

        if !artistByTrack.isEmpty || !artistByName.isEmpty {
            recordArtistLinks(artistByTrack, byName: artistByName)
        }

        // Prioritize other songs by the same artist (shuffled), then similar recommended tracks (shuffled)
        if let artistName, !artistName.isEmpty {
            let key = Self.normalizeArtistKey(artistName)
            let sameArtist = collected.filter { Self.normalizeArtistKey($0.artist).contains(key) }.shuffled()
            let others = collected.filter { !Self.normalizeArtistKey($0.artist).contains(key) }.shuffled()
            return Array((sameArtist + others).prefix(limit))
        }
        return Array(collected.shuffled().prefix(limit))
    }

    private static func extractPlaylistPanelTracks(
        from root: [String: Any],
        artistByTrack: inout [String: String],
        artistByName: inout [String: String]
    ) -> [PlayableTrack] {
        var tracks: [PlayableTrack] = []
        var seen = Set<String>()

        func parsePanelRenderer(_ ppv: [String: Any]) -> PlayableTrack? {
            let nav = ppv["navigationEndpoint"] as? [String: Any]
            let watch = nav?["watchEndpoint"] as? [String: Any]
            let vid = (watch?["videoId"] as? String) ?? (ppv["videoId"] as? String)
            guard let vid, !vid.isEmpty else { return nil }
            guard let title = textFromRuns(ppv["title"]), !title.isEmpty else { return nil }

            var artist = "YouTube Music"
            var album = "YouTube Music"
            let byline = (ppv["longBylineText"] as? [String: Any]) ?? (ppv["shortBylineText"] as? [String: Any])
            if let runs = byline?["runs"] as? [[String: Any]] {
                for run in runs {
                    if let rNav = run["navigationEndpoint"] as? [String: Any],
                       let browse = rNav["browseEndpoint"] as? [String: Any],
                       let bid = browse["browseId"] as? String,
                       bid.hasPrefix("UC"),
                       musicPageType(from: browse) != "MUSIC_PAGE_TYPE_USER_CHANNEL" {
                        artistByTrack["yt_\(vid)"] = bid
                        if let rText = run["text"] as? String, !rText.isEmpty, !isGenericLabel(rText) {
                            artistByName[rText] = bid
                        }
                        break
                    }
                }
            }
            if let subtitle = textFromRuns(byline) {
                var parts = subtitle
                    .components(separatedBy: " • ")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                while let first = parts.first, isGenericLabel(first) {
                    parts.removeFirst()
                }
                while let last = parts.last, (isGenericLabel(last) || parseDuration(last) != nil) {
                    parts.removeLast()
                }
                if let first = parts.first, !first.isEmpty { artist = first }
                if parts.count >= 2, !parts[1].isEmpty { album = parts[1] }
            }

            let duration = textFromRuns(ppv["lengthText"]).flatMap { parseDuration($0) } ?? 0
            let hdCover = extractBestThumbnail(from: ppv["thumbnail"], size: 1200)
            let crispThumb = extractBestThumbnail(from: ppv["thumbnail"], size: 544)
            return PlayableTrack(
                id: "yt_\(vid)",
                code: "yt",
                rawPos: 0,
                msgID: vid,
                title: title,
                artist: artist,
                collectionTitle: album,
                year: nil,
                duration: duration,
                coverURL: hdCover,
                thumbURL: crispThumb
            )
        }

        func walk(_ node: Any) {
            if let dict = node as? [String: Any] {
                if let wrapper = dict["playlistPanelVideoWrapperRenderer"] as? [String: Any] {
                    // Prefer audio-only ATV counterpart when available, otherwise primary renderer
                    var chosen: [String: Any]?
                    if let counterparts = wrapper["counterpart"] as? [[String: Any]] {
                        for cp in counterparts {
                            if let cr = cp["counterpartRenderer"] as? [String: Any],
                               let ppv = cr["playlistPanelVideoRenderer"] as? [String: Any],
                               let nav = ppv["navigationEndpoint"] as? [String: Any],
                               let watch = nav["watchEndpoint"] as? [String: Any],
                               let supported = watch["watchEndpointMusicSupportedConfigs"] as? [String: Any],
                               let cfg = supported["watchEndpointMusicConfig"] as? [String: Any],
                               (cfg["musicVideoType"] as? String) == "MUSIC_VIDEO_TYPE_ATV" {
                                chosen = ppv
                                break
                            }
                        }
                    }
                    if chosen == nil,
                       let primary = wrapper["primaryRenderer"] as? [String: Any],
                       let ppv = primary["playlistPanelVideoRenderer"] as? [String: Any] {
                        chosen = ppv
                    }
                    if let chosen, let track = parsePanelRenderer(chosen), seen.insert(track.id).inserted {
                        tracks.append(track)
                    }
                    return
                }
                if let ppv = dict["playlistPanelVideoRenderer"] as? [String: Any] {
                    if let track = parsePanelRenderer(ppv), seen.insert(track.id).inserted {
                        tracks.append(track)
                    }
                    return
                }
                for value in dict.values {
                    walk(value)
                }
            } else if let arr = node as? [Any] {
                for item in arr {
                    walk(item)
                }
            }
        }

        walk(root)
        return tracks
    }

    private static func extractCounterpartAudioVideoId(from root: Any) -> String? {
        func walk(_ node: Any) -> String? {
            if let dict = node as? [String: Any] {
                if let wrapper = dict["playlistPanelVideoWrapperRenderer"] as? [String: Any],
                   let counterparts = wrapper["counterpart"] as? [[String: Any]] {
                    for cp in counterparts {
                        if let cr = cp["counterpartRenderer"] as? [String: Any],
                           let ppv = cr["playlistPanelVideoRenderer"] as? [String: Any],
                           let nav = ppv["navigationEndpoint"] as? [String: Any],
                           let watch = nav["watchEndpoint"] as? [String: Any],
                           let vid = watch["videoId"] as? String, !vid.isEmpty,
                           let supported = watch["watchEndpointMusicSupportedConfigs"] as? [String: Any],
                           let cfg = supported["watchEndpointMusicConfig"] as? [String: Any],
                           let mType = cfg["musicVideoType"] as? String,
                           mType == "MUSIC_VIDEO_TYPE_ATV" {
                            return vid
                        }
                    }
                }
                for v in dict.values {
                    if let found = walk(v) { return found }
                }
            } else if let arr = node as? [Any] {
                for item in arr {
                    if let found = walk(item) { return found }
                }
            }
            return nil
        }
        return walk(root)
    }

    // MARK: - Stream Resolution (VISIONOS + 1-byte Range anti-403)

    func resolveDuration(videoId: String) async -> Double? {
        if let cached = cachedDuration(for: videoId) {
            return cached
        }
        if let cachedStream = streamCache[videoId], let d = cachedStream.duration, d.isFinite, d > 0 {
            recordResolvedDuration(d, for: videoId)
            return d
        }
        if let stream = try? await resolveStream(videoId: videoId), let d = stream.duration, d.isFinite, d > 0 {
            recordResolvedDuration(d, for: videoId)
            return d
        }
        return nil
    }

    func resolveStream(videoId: String) async throws -> ResolvedYouTubeStream {
        if let cached = streamCache[videoId], cached.isValid {
            if let d = cached.duration, d.isFinite, d > 0 {
                recordResolvedDuration(d, for: videoId)
            }
            return cached
        }

        var token = await visitor.current()
        for attempt in 0..<2 {
            let resolved = try await requestVisionOSStream(videoId: videoId, visitorData: token)
            if let length = resolved.contentLength, length > 1,
               let tok = token, !(await visitor.isVetted(tok)) {
                let status = await probeLastByte(url: resolved.url, length: length, userAgent: resolved.userAgent)
                if status == 206 {
                    await visitor.markVetted(tok)
                    streamCache[videoId] = resolved
                    return resolved
                } else if status == 403 && attempt == 0 {
                    await YouTubeConfigStore.shared.refreshIfNeeded(session: session, force: true)
                    token = await visitor.replace(tok)
                    continue
                }
            }
            streamCache[videoId] = resolved
            return resolved
        }
        throw YouTubeMusicError.noAudioStream
    }

    private func postWebRemix(endpoint: String, body extra: [String: Any]) async throws -> [String: Any] {
        guard let url = URL(string: "https://music.youtube.com/youtubei/v1/\(endpoint)?prettyPrint=false") else {
            throw YouTubeMusicError.invalidURL
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(YTClients.browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        req.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
        let liveRemixVersion = await YouTubeConfigStore.shared.webRemixVersion
        req.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue(liveRemixVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        if let visitorToken = await visitor.cached {
            req.setValue(visitorToken, forHTTPHeaderField: "X-Goog-Visitor-Id")
        }
        var payload: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB_REMIX",
                    "clientVersion": liveRemixVersion,
                    "hl": "es",
                    "gl": "US"
                ]
            ]
        ]
        for (k, v) in extra { payload[k] = v }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw YouTubeMusicError.badResponse(http.statusCode)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return json
    }

    private func requestVisionOSStream(videoId: String, visitorData: String?) async throws -> ResolvedYouTubeStream {
        let liveKey = await YouTubeConfigStore.shared.apiKey
        let liveClientName = await YouTubeConfigStore.shared.playerClientName
        let liveClientVersion = await YouTubeConfigStore.shared.playerClientVersion
        let liveClientId = await YouTubeConfigStore.shared.playerClientId
        let liveUA = await YouTubeConfigStore.shared.playerUserAgent
        let liveFields = await YouTubeConfigStore.shared.playerFields

        guard let url = URL(string: "https://youtubei.googleapis.com/youtubei/v1/player?key=\(liveKey)&prettyPrint=false") else {
            throw YouTubeMusicError.invalidURL
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(liveUA, forHTTPHeaderField: "User-Agent")
        req.setValue("2", forHTTPHeaderField: "X-Goog-Api-Format-Version")
        req.setValue(liveClientId, forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue(liveClientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        req.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        if let visitorData, !visitorData.isEmpty {
            req.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id")
        }

        var client: [String: Any] = [
            "clientName": liveClientName,
            "clientVersion": liveClientVersion,
            "hl": "es",
            "gl": "US"
        ]
        for (k, v) in liveFields { client[k] = v }
        if let visitorData, !visitorData.isEmpty {
            client["visitorData"] = visitorData
        }

        let body: [String: Any] = [
            "context": ["client": client],
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw YouTubeMusicError.badResponse(http.statusCode)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw YouTubeMusicError.noAudioStream
        }

        if let playability = json["playabilityStatus"] as? [String: Any],
           let status = playability["status"] as? String,
           status != "OK" {
            let reason = (playability["reason"] as? String) ?? "Canción no disponible en YouTube."
            throw YouTubeMusicError.unplayable(reason)
        }

        guard let streamingData = json["streamingData"] as? [String: Any],
              let adaptive = streamingData["adaptiveFormats"] as? [[String: Any]] else {
            throw YouTubeMusicError.noAudioStream
        }

        let aacCandidates = adaptive.filter { fmt in
            guard let mime = fmt["mimeType"] as? String,
                  let rawURL = fmt["url"] as? String,
                  !rawURL.isEmpty else { return false }
            let lower = mime.lowercased()
            return lower.hasPrefix("audio/mp4") || lower.contains("mp4a")
        }

        let chosen = aacCandidates.sorted { a, b in
            let ia = (a["itag"] as? Int) ?? 0
            let ib = (b["itag"] as? Int) ?? 0
            if ia == 140 && ib != 140 { return true }
            if ib == 140 && ia != 140 { return false }
            let ba = (a["bitrate"] as? Int) ?? 0
            let bb = (b["bitrate"] as? Int) ?? 0
            return ba > bb
        }.first

        guard let chosen,
              let rawURL = chosen["url"] as? String,
              let streamURL = URL(string: rawURL) else {
            throw YouTubeMusicError.noAudioStream
        }

        let contentLength: Int64?
        if let str = chosen["contentLength"] as? String {
            contentLength = Int64(str)
        } else if let num = chosen["contentLength"] as? Int64 {
            contentLength = num
        } else if let num = chosen["contentLength"] as? Int {
            contentLength = Int64(num)
        } else {
            contentLength = nil
        }

        let resolvedDuration: Double? = {
            let approxSecs = Self.parsePositiveDouble(chosen["approxDurationMs"]).map { $0 / 1000.0 }
            let detailSecs = (json["videoDetails"] as? [String: Any]).flatMap { Self.parsePositiveDouble($0["lengthSeconds"]) }
            if let detailSecs, let approxSecs {
                // If approxDurationMs is inflated (e.g. 2x on fragmented MP4 streams), trust videoDetails.lengthSeconds
                if approxSecs > detailSecs * 1.15 || approxSecs < detailSecs * 0.85 {
                    return detailSecs
                }
                return min(detailSecs, approxSecs)
            }
            return detailSecs ?? approxSecs
        }()
        if let resolvedDuration {
            recordResolvedDuration(resolvedDuration, for: videoId)
        }

        let expiresIn = Double((streamingData["expiresInSeconds"] as? String) ?? "") ?? 18000
        return ResolvedYouTubeStream(
            videoId: videoId,
            url: streamURL,
            userAgent: liveUA,
            mimeType: (chosen["mimeType"] as? String) ?? "audio/mp4",
            itag: (chosen["itag"] as? Int) ?? 140,
            contentLength: contentLength,
            duration: resolvedDuration,
            expiresAt: Date().addingTimeInterval(max(600, expiresIn))
        )
    }

    private func probeLastByte(url: URL, length: Int64, userAgent: String) async -> Int {
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.httpMethod = "GET"
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("bytes=\(length - 1)-\(length - 1)", forHTTPHeaderField: "Range")
        guard let (_, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse else {
            return 0
        }
        return http.statusCode
    }

    // MARK: - Recursive InnerTube JSON Parsers

    private static func extractTracks(
        from root: [String: Any],
        artistByTrack: inout [String: String],
        artistByName: inout [String: String],
        albumByTrack: inout [String: String]
    ) -> [PlayableTrack] {
        var results: [PlayableTrack] = []
        var seen = Set<String>()
        collectListItems(in: root, into: &results, seen: &seen, artistByTrack: &artistByTrack, artistByName: &artistByName, albumByTrack: &albumByTrack)
        return results
    }

    private static func extractTracks(
        from root: [String: Any],
        artistByTrack: inout [String: String],
        artistByName: inout [String: String]
    ) -> [PlayableTrack] {
        var dummyAlbums: [String: String] = [:]
        return extractTracks(from: root, artistByTrack: &artistByTrack, artistByName: &artistByName, albumByTrack: &dummyAlbums)
    }

    private static func musicPageType(from browse: [String: Any]) -> String? {
        let configs = browse["browseEndpointContextSupportedConfigs"] as? [String: Any]
        let musicConfig = configs?["browseEndpointContextMusicConfig"] as? [String: Any]
        return musicConfig?["pageType"] as? String
    }

    private static func rankArtists(
        _ artists: [YouTubeArtistRef],
        query: String,
        popularOrder: [String] = []
    ) -> [YouTubeArtistRef] {
        let q = normalizeArtistKey(query)
        guard !q.isEmpty else { return artists }

        var popularRank: [String: Int] = [:]
        for (idx, name) in popularOrder.enumerated() {
            let norm = normalizeArtistKey(name)
            if popularRank[norm] == nil {
                popularRank[norm] = idx
            }
        }

        return artists.enumerated().sorted { lhs, rhs in
            let la = normalizeArtistKey(lhs.element.name)
            let ra = normalizeArtistKey(rhs.element.name)

            // Prioritize Apple Music popularity order (so "Mich" surfaces "Michael Jackson" first)
            let lp = popularRank[la] ?? Int.max
            let rp = popularRank[ra] ?? Int.max
            if lp != rp { return lp < rp }

            func score(_ name: String) -> Int {
                if name == q { return 0 }
                if name.hasPrefix(q) { return 1 }
                if name.contains(q) { return 2 }
                return 3
            }
            let ls = score(la)
            let rs = score(ra)
            if ls != rs { return ls < rs }
            return lhs.offset < rhs.offset
        }.map { $0.element }
    }

    private static func extractArtists(from root: [String: Any], strictArtistsFilter: Bool) -> [YouTubeArtistRef] {
        var results: [YouTubeArtistRef] = []
        var seen = Set<String>()
        collectArtists(in: root, into: &results, seen: &seen, strictArtistsFilter: strictArtistsFilter)
        return results
    }

    private static func collectArtists(
        in node: Any,
        into results: inout [YouTubeArtistRef],
        seen: inout Set<String>,
        strictArtistsFilter: Bool
    ) {
        if let dict = node as? [String: Any] {
            // 1. Official Top Result card (musicCardShelfRenderer)
            if let card = dict["musicCardShelfRenderer"] as? [String: Any],
               let titleDict = card["title"] as? [String: Any],
               let runs = titleDict["runs"] as? [[String: Any]],
               let firstRun = runs.first,
               let name = firstRun["text"] as? String, !name.isEmpty,
               let nav = firstRun["navigationEndpoint"] as? [String: Any],
               let browse = nav["browseEndpoint"] as? [String: Any],
               let bid = browse["browseId"] as? String,
               bid.hasPrefix("UC") {
                let pageType = musicPageType(from: browse)
                if pageType != "MUSIC_PAGE_TYPE_USER_CHANNEL",
                   (pageType == "MUSIC_PAGE_TYPE_ARTIST" || !isGenericLabel(name)),
                   seen.insert(bid).inserted {
                    let avatar = extractBestThumbnail(from: card["thumbnail"])
                    results.insert(YouTubeArtistRef(id: bid, name: name, browseId: bid, avatarURL: avatar), at: 0)
                }
            }

            // 2. Standard artist row (musicResponsiveListItemRenderer)
            if let item = dict["musicResponsiveListItemRenderer"] as? [String: Any],
               let nav = item["navigationEndpoint"] as? [String: Any],
               let browse = nav["browseEndpoint"] as? [String: Any],
               let bid = browse["browseId"] as? String,
               bid.hasPrefix("UC") {
                let pageType = musicPageType(from: browse)
                // Explicitly reject fan / user channels and non-artist pages
                if pageType == "MUSIC_PAGE_TYPE_USER_CHANNEL" {
                    return
                }
                if let pageType, pageType != "MUSIC_PAGE_TYPE_ARTIST" {
                    return
                }
                let cols = item["flexColumns"] as? [[String: Any]] ?? []
                if let name = cols.indices.contains(0) ? textFromFlexColumn(cols[0]) : nil,
                   !name.isEmpty, !isGenericLabel(name) {
                    let subtitle = (cols.indices.contains(1) ? textFromFlexColumn(cols[1]) : nil)?.lowercased() ?? ""
                    let looksLikeUserChannel = subtitle.contains("perfil") || subtitle.contains("profile")
                        || subtitle.contains("canal") || subtitle.contains("channel")
                        || subtitle.contains("lista") || subtitle.contains("playlist")
                    let looksLikeArtist = pageType == "MUSIC_PAGE_TYPE_ARTIST"
                        || strictArtistsFilter
                        || subtitle.hasPrefix("artista")
                        || subtitle.hasPrefix("artist")
                        || subtitle.contains("oyentes mensuales")
                        || subtitle.contains("monthly listener")
                    if !looksLikeUserChannel && looksLikeArtist && seen.insert(bid).inserted {
                        let avatar = extractBestThumbnail(from: item["thumbnail"])
                        results.append(YouTubeArtistRef(id: bid, name: name, browseId: bid, avatarURL: avatar))
                    }
                }
                return
            }

            for value in dict.values {
                collectArtists(in: value, into: &results, seen: &seen, strictArtistsFilter: strictArtistsFilter)
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                collectArtists(in: item, into: &results, seen: &seen, strictArtistsFilter: strictArtistsFilter)
            }
        }
    }

    private struct CollectionBrowseEndpoint {
        let browseId: String
        let params: String?
    }

    private func fetchArtistFullCollection(endpoint: CollectionBrowseEndpoint?) async -> [YouTubeCollectionItem] {
        guard let endpoint, !endpoint.browseId.isEmpty else { return [] }
        var body: [String: Any] = ["browseId": endpoint.browseId]
        if let params = endpoint.params, !params.isEmpty {
            body["params"] = params
        }
        guard let json = try? await postWebRemix(endpoint: "browse", body: body) else {
            return []
        }
        var items: [YouTubeCollectionItem] = []
        Self.collectCollectionTwoRowItems(in: json, into: &items)
        return items
    }

    private static func collectCollectionTwoRowItems(in node: Any, into results: inout [YouTubeCollectionItem]) {
        if let dict = node as? [String: Any] {
            if let col = parseCollectionTwoRowItem(dict) {
                results.append(col)
                return
            }
            for value in dict.values {
                collectCollectionTwoRowItems(in: value, into: &results)
            }
        } else if let arr = node as? [Any] {
            for elem in arr {
                collectCollectionTwoRowItems(in: elem, into: &results)
            }
        }
    }

    private static func extractCollectionYear(_ subtitle: String) -> Int? {
        guard let range = subtitle.range(of: #"(19|20)\d{2}"#, options: .regularExpression) else {
            return nil
        }
        return Int(subtitle[range])
    }

    private static func normalizedCollectionKey(_ item: YouTubeCollectionItem) -> String {
        let cleanTitle = item.title
            .lowercased()
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let year = extractCollectionYear(item.subtitle) ?? 0
        return "\(cleanTitle)::\(year)"
    }

    private static func sortAndDedupeCollections(_ items: [YouTubeCollectionItem]) -> [YouTubeCollectionItem] {
        var seenBrowseIDs = Set<String>()
        var seenTitleYears = Set<String>()
        var unique: [YouTubeCollectionItem] = []
        for item in items {
            guard seenBrowseIDs.insert(item.browseId).inserted else { continue }
            let key = normalizedCollectionKey(item)
            guard seenTitleYears.insert(key).inserted else { continue }
            unique.append(item)
        }
        // Stable sort newest-first by extracted year while preserving YouTube's order within the same year
        return unique.enumerated().sorted { lhs, rhs in
            let ly = extractCollectionYear(lhs.element.subtitle) ?? -1
            let ry = extractCollectionYear(rhs.element.subtitle) ?? -1
            if ly != ry { return ly > ry }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private static func pickLatestRelease(albums: [YouTubeCollectionItem], singles: [YouTubeCollectionItem]) -> YouTubeCollectionItem? {
        switch (albums.first, singles.first) {
        case let (alb?, sng?):
            let albYear = extractCollectionYear(alb.subtitle) ?? 0
            let sngYear = extractCollectionYear(sng.subtitle) ?? 0
            if albYear > sngYear { return alb }
            return sng
        case let (alb?, nil):
            return alb
        case let (nil, sng?):
            return sng
        case (nil, nil):
            return nil
        }
    }

    private static func extractMoreBrowseEndpoint(from basicHeader: [String: Any]?) -> CollectionBrowseEndpoint? {
        guard let basicHeader else { return nil }
        if let more = basicHeader["moreContentButton"] as? [String: Any],
           let btn = more["buttonRenderer"] as? [String: Any],
           let nav = btn["navigationEndpoint"] as? [String: Any],
           let browse = nav["browseEndpoint"] as? [String: Any],
           let bid = browse["browseId"] as? String, !bid.isEmpty {
            return CollectionBrowseEndpoint(browseId: bid, params: browse["params"] as? String)
        }
        if let titleObj = basicHeader["title"] as? [String: Any],
           let runs = titleObj["runs"] as? [[String: Any]],
           let nav = runs.first?["navigationEndpoint"] as? [String: Any],
           let browse = nav["browseEndpoint"] as? [String: Any],
           let bid = browse["browseId"] as? String, !bid.isEmpty {
            return CollectionBrowseEndpoint(browseId: bid, params: browse["params"] as? String)
        }
        return nil
    }

    private static func parseArtistPageWithEndpoints(
        json: [String: Any],
        fallbackName: String,
        browseId: String,
        artistByTrack: inout [String: String],
        artistByName: inout [String: String]
    ) -> (page: YouTubeArtistPage, albumsMore: CollectionBrowseEndpoint?, singlesMore: CollectionBrowseEndpoint?) {
        var name = fallbackName
        var bannerURL: URL?
        var description: String?
        var subscriberText: String?

        if let header = json["header"] as? [String: Any],
           let immersive = (header["musicImmersiveHeaderRenderer"] as? [String: Any])
            ?? (header["musicVisualHeaderRenderer"] as? [String: Any]) {
            if let t = textFromRuns(immersive["title"]), !t.isEmpty { name = t }
            description = textFromRuns(immersive["description"])
            bannerURL = extractBestThumbnail(from: immersive["thumbnail"])
                ?? extractBestThumbnail(from: immersive["foregroundThumbnail"])
            if let sub = immersive["subscriptionButton"] as? [String: Any],
               let subRenderer = sub["subscribeButtonRenderer"] as? [String: Any] {
                subscriberText = textFromRuns(subRenderer["subscriberCountText"])
                    ?? textFromRuns(subRenderer["longSubscriberCountText"])
            }
        }

        var topSongs: [PlayableTrack] = []
        var albums: [YouTubeCollectionItem] = []
        var singlesAndEPs: [YouTubeCollectionItem] = []
        var videos: [PlayableTrack] = []
        var similarArtists: [YouTubeArtistRef] = []

        var albumsMore: CollectionBrowseEndpoint?
        var singlesMore: CollectionBrowseEndpoint?

        var seenSongs = Set<String>()
        var seenVideos = Set<String>()
        var seenSimilar = Set<String>()

        // Walk section list contents directly
        if let contents = json["contents"] as? [String: Any],
           let single = contents["singleColumnBrowseResultsRenderer"] as? [String: Any],
           let tabs = single["tabs"] as? [[String: Any]],
           let firstTab = tabs.first?["tabRenderer"] as? [String: Any],
           let tabContent = firstTab["content"] as? [String: Any],
           let sectionList = tabContent["sectionListRenderer"] as? [String: Any],
           let sections = sectionList["contents"] as? [[String: Any]] {
            for sec in sections {
                if let musicShelf = sec["musicShelfRenderer"] as? [String: Any] {
                    let shelfItems = musicShelf["contents"] as? [Any] ?? []
                    for entry in shelfItems {
                        var dummyAlbumMap: [String: String] = [:]
                        if let track = parseResponsiveItem(entry, artistByTrack: &artistByTrack, artistByName: &artistByName, albumByTrack: &dummyAlbumMap),
                           seenSongs.insert(track.id).inserted {
                            let fixed = PlayableTrack(
                                id: track.id,
                                code: "yt",
                                rawPos: 0,
                                msgID: track.msgID,
                                title: track.title,
                                artist: track.artist == "YouTube Music" ? name : track.artist,
                                collectionTitle: track.collectionTitle,
                                year: track.year,
                                duration: track.duration,
                                coverURL: track.coverURL,
                                thumbURL: track.thumbURL
                            )
                            topSongs.append(fixed)
                        }
                    }
                } else if let carousel = sec["musicCarouselShelfRenderer"] as? [String: Any] {
                    let header = carousel["header"] as? [String: Any]
                    let basic = header?["musicCarouselShelfBasicHeaderRenderer"] as? [String: Any]
                    let title = (textFromRuns(basic?["title"]) ?? "").lowercased()
                    let items = carousel["contents"] as? [Any] ?? []

                    if title.contains("álbum") || title.contains("album") {
                        if albumsMore == nil {
                            albumsMore = extractMoreBrowseEndpoint(from: basic)
                        }
                        for entry in items {
                            if let col = parseCollectionTwoRowItem(entry) { albums.append(col) }
                        }
                    } else if title.contains("sencillo") || title.contains("single") || title.contains("ep") {
                        if singlesMore == nil {
                            singlesMore = extractMoreBrowseEndpoint(from: basic)
                        }
                        for entry in items {
                            if let col = parseCollectionTwoRowItem(entry) { singlesAndEPs.append(col) }
                        }
                    } else if title.contains("video") {
                        for entry in items {
                            if let vid = parseTwoRowItem(entry, artistByTrack: &artistByTrack, artistByName: &artistByName), seenVideos.insert(vid.id).inserted {
                                videos.append(vid)
                            }
                        }
                    } else if title.contains("también") || title.contains("similar") || title.contains("fan") {
                        let selfKey = Self.normalizeArtistKey(name)
                        for entry in items {
                            if let a = parseArtistTwoRowItem(entry) {
                                let simKey = Self.normalizeArtistKey(a.name)
                                guard !simKey.isEmpty, simKey != selfKey, !Self.isGenericLabel(a.name) else { continue }
                                if seenSimilar.insert(simKey).inserted {
                                    similarArtists.append(a)
                                }
                            }
                        }
                    }
                }
            }
        }

        let dedupedAlbums = sortAndDedupeCollections(albums)
        let dedupedSingles = sortAndDedupeCollections(singlesAndEPs)
        let latestRelease = pickLatestRelease(albums: dedupedAlbums, singles: dedupedSingles)
        let page = YouTubeArtistPage(
            name: name,
            browseId: browseId,
            bannerURL: bannerURL ?? topSongs.first?.coverURL,
            description: description,
            subscriberText: subscriberText,
            latestRelease: latestRelease,
            topSongs: topSongs,
            albums: dedupedAlbums,
            singlesAndEPs: dedupedSingles,
            videos: videos,
            similarArtists: similarArtists
        )
        return (page: page, albumsMore: albumsMore, singlesMore: singlesMore)
    }

    private static func extractShelves(
        from root: [String: Any],
        artistByTrack: inout [String: String],
        artistByName: inout [String: String]
    ) -> [YouTubeShelf] {
        var shelves: [YouTubeShelf] = []
        collectShelves(in: root, into: &shelves, artistByTrack: &artistByTrack, artistByName: &artistByName)
        return shelves
    }

    private static func collectShelves(
        in node: Any,
        into shelves: inout [YouTubeShelf],
        artistByTrack: inout [String: String],
        artistByName: inout [String: String]
    ) {
        if let dict = node as? [String: Any] {
            if let shelf = dict["musicCarouselShelfRenderer"] as? [String: Any] {
                let header = shelf["header"] as? [String: Any]
                let basic = header?["musicCarouselShelfBasicHeaderRenderer"] as? [String: Any]
                let title = textFromRuns(basic?["title"]) ?? "Recomendados"
                var tracks: [PlayableTrack] = []
                var dummyShelfAlbums: [String: String] = [:]
                var seen = Set<String>()
                if let contents = shelf["contents"] as? [Any] {
                    for entry in contents {
                        if let track = parseTwoRowItem(entry, artistByTrack: &artistByTrack, artistByName: &artistByName) ?? parseResponsiveItem(entry, artistByTrack: &artistByTrack, artistByName: &artistByName, albumByTrack: &dummyShelfAlbums),
                           seen.insert(track.id).inserted {
                            tracks.append(track)
                        }
                    }
                }
                if !tracks.isEmpty {
                    shelves.append(YouTubeShelf(id: "\(title)_\(shelves.count)", title: title, tracks: tracks))
                }
                return
            }
            for value in dict.values {
                collectShelves(in: value, into: &shelves, artistByTrack: &artistByTrack, artistByName: &artistByName)
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                collectShelves(in: item, into: &shelves, artistByTrack: &artistByTrack, artistByName: &artistByName)
            }
        }
    }

    private static func collectListItems(
        in node: Any,
        into results: inout [PlayableTrack],
        seen: inout Set<String>,
        artistByTrack: inout [String: String],
        artistByName: inout [String: String],
        albumByTrack: inout [String: String]
    ) {
        if let dict = node as? [String: Any] {
            if let track = parseResponsiveItem(dict, artistByTrack: &artistByTrack, artistByName: &artistByName, albumByTrack: &albumByTrack),
               seen.insert(track.id).inserted {
                results.append(track)
                return
            }
            for value in dict.values {
                collectListItems(in: value, into: &results, seen: &seen, artistByTrack: &artistByTrack, artistByName: &artistByName, albumByTrack: &albumByTrack)
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                collectListItems(in: item, into: &results, seen: &seen, artistByTrack: &artistByTrack, artistByName: &artistByName, albumByTrack: &albumByTrack)
            }
        }
    }

    private static func parseResponsiveItem(
        _ node: Any,
        artistByTrack: inout [String: String],
        artistByName: inout [String: String],
        albumByTrack: inout [String: String]
    ) -> PlayableTrack? {
        guard let outer = node as? [String: Any],
              let item = outer["musicResponsiveListItemRenderer"] as? [String: Any] else { return nil }

        let playlistData = item["playlistItemData"] as? [String: Any]
        var videoId = playlistData?["videoId"] as? String
        if videoId == nil {
            let overlay = item["overlay"] as? [String: Any]
            let thumbOverlay = overlay?["musicItemThumbnailOverlayRenderer"] as? [String: Any]
            let content = thumbOverlay?["content"] as? [String: Any]
            let playBtn = content?["musicPlayButtonRenderer"] as? [String: Any]
            let nav = playBtn?["playNavigationEndpoint"] as? [String: Any]
            let watch = nav?["watchEndpoint"] as? [String: Any]
            videoId = watch?["videoId"] as? String
        }
        guard let vid = videoId, !vid.isEmpty else { return nil }

        let cols = item["flexColumns"] as? [[String: Any]] ?? []
        guard cols.indices.contains(0),
              let cleanTitle = textFromFlexColumn(cols[0]), !cleanTitle.isEmpty else { return nil }

        var artist = "YouTube Music"
        var album = "YouTube Music"
        var duration: Double = 0

        if cols.indices.contains(1) {
            let renderer = cols[1]["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any]
            let textDict = renderer?["text"] as? [String: Any]
            let runs = textDict?["runs"] as? [[String: Any]] ?? []

            // Capture official artist channel browseId (UC...) and album browseId (MPREb_ / OLAK5uy_)
            var capturedArtist = false
            for run in runs {
                if let nav = run["navigationEndpoint"] as? [String: Any],
                   let browse = nav["browseEndpoint"] as? [String: Any],
                   let bid = browse["browseId"] as? String {
                    if !capturedArtist, bid.hasPrefix("UC"),
                       musicPageType(from: browse) != "MUSIC_PAGE_TYPE_USER_CHANNEL" {
                        artistByTrack["yt_\(vid)"] = bid
                        if let rText = run["text"] as? String, !rText.isEmpty, !isGenericLabel(rText) {
                            artistByName[rText] = bid
                        }
                        capturedArtist = true
                    } else if bid.hasPrefix("MPREb_") || bid.hasPrefix("OLAK5uy_") {
                        albumByTrack["yt_\(vid)"] = bid
                    }
                }
            }

            if let subtitle = textFromRuns(textDict) {
                let rawParts = subtitle
                    .components(separatedBy: " • ")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                // Strip leading type label like "Canción", "Song", "Video", "Álbum", etc.
                var parts = rawParts
                while let first = parts.first, isGenericLabel(first) {
                    parts.removeFirst()
                }
                if let last = parts.last, let parsed = parseDuration(last) {
                    duration = parsed
                    parts.removeLast()
                }
                // Drop view/play count tails like "12 M de reproducciones"
                while let last = parts.last, isGenericLabel(last) {
                    parts.removeLast()
                }
                if let first = parts.first, !first.isEmpty { artist = first }
                if parts.count >= 2, !parts[1].isEmpty { album = parts[1] }
            }
        }

        let hdCover = extractBestThumbnail(from: item["thumbnail"], size: 1200)
        let crispThumb = extractBestThumbnail(from: item["thumbnail"], size: 544)
        let explicit = hasExplicitBadge(in: item)
        return PlayableTrack(
            id: "yt_\(vid)",
            code: "yt",
            rawPos: 0,
            msgID: vid,
            title: cleanTitle,
            artist: artist,
            collectionTitle: album,
            year: nil,
            duration: duration,
            coverURL: hdCover,
            thumbURL: crispThumb,
            isExplicit: explicit ? true : nil
        )
    }

    private static func parseTwoRowItem(
        _ node: Any,
        artistByTrack: inout [String: String],
        artistByName: inout [String: String]
    ) -> PlayableTrack? {
        guard let outer = node as? [String: Any],
              let item = outer["musicTwoRowItemRenderer"] as? [String: Any] else { return nil }
        let nav = item["navigationEndpoint"] as? [String: Any]
        guard let watch = nav?["watchEndpoint"] as? [String: Any],
              let vid = watch["videoId"] as? String, !vid.isEmpty else { return nil }

        guard let title = textFromRuns(item["title"]), !title.isEmpty else { return nil }

        if let subDict = item["subtitle"] as? [String: Any],
           let runs = subDict["runs"] as? [[String: Any]] {
            for run in runs {
                if let rNav = run["navigationEndpoint"] as? [String: Any],
                   let browse = rNav["browseEndpoint"] as? [String: Any],
                   let bid = browse["browseId"] as? String,
                   bid.hasPrefix("UC"),
                   musicPageType(from: browse) != "MUSIC_PAGE_TYPE_USER_CHANNEL" {
                    artistByTrack["yt_\(vid)"] = bid
                    if let rText = run["text"] as? String, !rText.isEmpty, !isGenericLabel(rText) {
                        artistByName[rText] = bid
                    }
                    break
                }
            }
        }

        let subtitle = textFromRuns(item["subtitle"]) ?? ""
        var parts = subtitle
            .components(separatedBy: " • ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        while let first = parts.first, isGenericLabel(first) {
            parts.removeFirst()
        }
        let artist = parts.first(where: { !isGenericLabel($0) }) ?? "YouTube Music"
        let hdCover = extractBestThumbnail(from: item["thumbnailRenderer"], size: 1200)
        let crispThumb = extractBestThumbnail(from: item["thumbnailRenderer"], size: 544)

        let explicit = hasExplicitBadge(in: item)
        return PlayableTrack(
            id: "yt_\(vid)",
            code: "yt",
            rawPos: 0,
            msgID: vid,
            title: title,
            artist: artist,
            collectionTitle: "YouTube Music",
            year: nil,
            duration: 0,
            coverURL: hdCover,
            thumbURL: crispThumb,
            isExplicit: explicit ? true : nil
        )
    }

    private static func parseCollectionTwoRowItem(_ node: Any) -> YouTubeCollectionItem? {
        guard let outer = node as? [String: Any],
              let item = outer["musicTwoRowItemRenderer"] as? [String: Any],
              let nav = item["navigationEndpoint"] as? [String: Any],
              let browse = nav["browseEndpoint"] as? [String: Any],
              let bid = browse["browseId"] as? String, !bid.isEmpty,
              let title = textFromRuns(item["title"]), !title.isEmpty else { return nil }
        let subtitle = textFromRuns(item["subtitle"]) ?? ""
        let cover = extractBestThumbnail(from: item["thumbnailRenderer"])
        let explicit = hasExplicitBadge(in: item)
        return YouTubeCollectionItem(id: bid, title: title, subtitle: subtitle, browseId: bid, coverURL: cover, isExplicit: explicit ? true : nil)
    }

    private static func parseArtistTwoRowItem(_ node: Any) -> YouTubeArtistRef? {
        guard let outer = node as? [String: Any],
              let item = outer["musicTwoRowItemRenderer"] as? [String: Any],
              let nav = item["navigationEndpoint"] as? [String: Any],
              let browse = nav["browseEndpoint"] as? [String: Any],
              let bid = browse["browseId"] as? String, bid.hasPrefix("UC"),
              let name = textFromRuns(item["title"]), !name.isEmpty else { return nil }
        let avatar = extractBestThumbnail(from: item["thumbnailRenderer"])
        return YouTubeArtistRef(id: bid, name: name, browseId: bid, avatarURL: avatar)
    }

    private static func textFromFlexColumn(_ col: [String: Any]) -> String? {
        let renderer = col["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any]
        return textFromRuns(renderer?["text"])
    }

    private static func textFromRuns(_ obj: Any?) -> String? {
        guard let dict = obj as? [String: Any],
              let runs = dict["runs"] as? [[String: Any]] else { return nil }
        let joined = runs.compactMap { $0["text"] as? String }.joined()
        return joined.isEmpty ? nil : joined
    }

    private static func collectAlbumItems(in node: Any, into results: inout [YouTubeCollectionItem]) {
        if let dict = node as? [String: Any] {
            if let item = dict["musicResponsiveListItemRenderer"] as? [String: Any],
               let nav = item["navigationEndpoint"] as? [String: Any],
               let browse = nav["browseEndpoint"] as? [String: Any],
               let bid = browse["browseId"] as? String,
               (bid.hasPrefix("MPREb_") || bid.hasPrefix("OLAK5uy_")) {
                let cols = item["flexColumns"] as? [[String: Any]] ?? []
                if let title = cols.indices.contains(0) ? textFromFlexColumn(cols[0]) : nil, !title.isEmpty {
                    let subtitle = (cols.indices.contains(1) ? textFromFlexColumn(cols[1]) : nil) ?? ""
                    let cover = extractBestThumbnail(from: item["thumbnail"], size: 1200)
                    if !results.contains(where: { $0.browseId == bid }) {
                        results.append(YouTubeCollectionItem(id: bid, title: title, subtitle: subtitle, browseId: bid, coverURL: cover))
                    }
                }
                return
            }
            for value in dict.values {
                collectAlbumItems(in: value, into: &results)
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                collectAlbumItems(in: item, into: &results)
            }
        }
    }

    /// Upgrades low-res Google/YouTube Music thumbnail URLs (e.g. w120-h120 or s120) to crisp HD artwork.
    static func upgradeArtworkURL(_ url: URL, size: Int = 1200) -> URL {
        var s = url.absoluteString
        if s.hasPrefix("//") { s = "https:" + s }
        let lower = s.lowercased()
        if lower.contains("googleusercontent.com") || lower.contains("ggpht.com") {
            if let range = s.range(of: #"=w\d+-h\d+[^/\s]*"#, options: .regularExpression) {
                s.replaceSubrange(range, with: "=w\(size)-h\(size)-l90-rj")
                return URL(string: s) ?? url
            }
            if let range = s.range(of: #"=s\d+[^/\s]*"#, options: .regularExpression) {
                s.replaceSubrange(range, with: "=s\(size)-l90-rj")
                return URL(string: s) ?? url
            }
            if let range = s.range(of: #"=w\d+[^/\s]*"#, options: .regularExpression) {
                s.replaceSubrange(range, with: "=w\(size)-h\(size)-l90-rj")
                return URL(string: s) ?? url
            }
            // If no size suffix at all on lh3/yt3 googleusercontent URL, append HD size
            if !s.contains("=") {
                s += "=w\(size)-h\(size)-l90-rj"
                return URL(string: s) ?? url
            }
        } else if lower.contains("ytimg.com") && size >= 800 {
            // Upgrade low-res video thumbnails to high-res when available
            for low in ["/mqdefault.jpg", "/default.jpg", "/hqdefault.jpg"] {
                if s.contains(low) {
                    s = s.replacingOccurrences(of: low, with: "/sddefault.jpg")
                    return URL(string: s) ?? url
                }
            }
        }
        return URL(string: s) ?? url
    }

    private static func extractBestThumbnail(from obj: Any?, size: Int = 1200) -> URL? {
        guard let dict = obj as? [String: Any] else { return nil }
        let renderer = dict["musicThumbnailRenderer"] as? [String: Any] ?? dict
        let thumbContainer = renderer["thumbnail"] as? [String: Any] ?? renderer
        guard let list = thumbContainer["thumbnails"] as? [[String: Any]], !list.isEmpty else {
            return nil
        }
        let best = list.max { a, b in
            ((a["width"] as? Int) ?? 0) < ((b["width"] as? Int) ?? 0)
        }
        guard var raw = best?["url"] as? String, !raw.isEmpty else { return nil }
        if raw.hasPrefix("//") { raw = "https:" + raw }
        guard let url = URL(string: raw) else { return nil }
        return upgradeArtworkURL(url, size: size)
    }

    private static func parsePositiveDouble(_ value: Any?) -> Double? {
        let parsed: Double?
        if let s = value as? String {
            parsed = Double(s.trimmingCharacters(in: .whitespacesAndNewlines))
        } else if let d = value as? Double {
            parsed = d
        } else if let i = value as? Int {
            parsed = Double(i)
        } else if let i64 = value as? Int64 {
            parsed = Double(i64)
        } else {
            parsed = nil
        }
        guard let v = parsed, v.isFinite, v > 0 else { return nil }
        return v
    }

    private static func hasExplicitBadge(in item: [String: Any]) -> Bool {
        for key in ["badges", "subtitleBadges"] {
            if let badges = item[key] as? [[String: Any]] {
                for b in badges {
                    if let renderer = b["musicInlineBadgeRenderer"] as? [String: Any],
                       let icon = renderer["icon"] as? [String: Any],
                       let iconType = icon["iconType"] as? String,
                       iconType == "MUSIC_EXPLICIT_BADGE" {
                        return true
                    }
                }
            }
        }
        return false
    }

    private static func parseDuration(_ text: String) -> Double? {
        let comps = text.split(separator: ":").compactMap { Double($0) }
        guard comps.count == 2 || comps.count == 3 else { return nil }
        if comps.count == 2 {
            return comps[0] * 60 + comps[1]
        } else {
            return comps[0] * 3600 + comps[1] * 60 + comps[2]
        }
    }
}
