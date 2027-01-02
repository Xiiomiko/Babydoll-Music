import AVFoundation
import CryptoKit
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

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
    let muxedVideoURL: URL?
    let muxedVideoUserAgent: String?
    let videoOnlyURL: URL?
    var bestVideoOnlyURL: URL? = nil
    let videoResolutionNote: String?
    var clientName: String? = nil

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

enum YouTubeRecentSearchEntry: Identifiable, Hashable, Codable, Sendable {
    case artist(YouTubeArtistRef)
    case album(YouTubeCollectionItem)
    case track(PlayableTrack)
    case query(String)

    var id: String {
        switch self {
        case .artist(let a):
            return "artist:\(a.browseId ?? a.name.lowercased())"
        case .album(let alb):
            return "album:\(alb.browseId)"
        case .track(let t):
            return "track:\(t.id)"
        case .query(let q):
            return "query:\(q.lowercased())"
        }
    }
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
    var songsContinuation: String? = nil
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

enum VideoQualityOption: String, CaseIterable, Identifiable {
    case auto
    case p1080
    case p720
    case p360

    static let storageKey = "bm.yt.videoQuality.v1"

    var id: String { rawValue }

    static var current: VideoQualityOption {
        guard let raw = UserDefaults.standard.string(forKey: storageKey),
              let option = VideoQualityOption(rawValue: raw) else {
            return .auto
        }
        return option
    }

    var preferredMaximumResolution: CGSize {
        switch self {
        case .auto: return .zero
        case .p1080: return CGSize(width: 1920, height: 1080)
        case .p720: return CGSize(width: 1280, height: 720)
        case .p360: return CGSize(width: 640, height: 360)
        }
    }

    var preferredPeakBitRate: Double {
        switch self {
        case .auto: return 0
        case .p1080: return 6_000_000
        case .p720: return 3_000_000
        case .p360: return 1_000_000
        }
    }

    func title(language: AppLanguage) -> String {
        switch self {
        case .auto:
            switch language {
            case .es: return "Automático"
            case .en: return "Auto"
            case .pt: return "Automático"
            }
        case .p1080: return "1080p"
        case .p720: return "720p"
        case .p360: return "360p"
        }
    }

    func shortLabel(language: AppLanguage) -> String {
        switch self {
        case .auto: return "Auto"
        case .p1080: return "1080p"
        case .p720: return "720p"
        case .p360: return "360p"
        }
    }
}

// MARK: - YouTube Music Service (completely isolated from R2)

@MainActor
final class YouTubeMusicService: ObservableObject {
    static let shared = YouTubeMusicService()

    @Published private(set) var recentTracks: [PlayableTrack] = []
    @Published private(set) var recentSearches: [String] = []
    @Published private(set) var recentSearchItems: [YouTubeRecentSearchEntry] = []
    @Published private(set) var savedVideos: [PlayableTrack] = []
    @Published private(set) var videoPublishDates: [String: String] = [:]
    private var videoDescriptions: [String: String] = [:]
    private var videoChannels: [String: String] = [:]
    private var artistVideosCache: [String: [PlayableTrack]] = [:]
    /// videoId -> páginas de artista a las que YouTube Music acredita el video (incluye feats)
    private var creditedArtistIDs: [String: Set<String>] = [:]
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
    private var inFlightStreams: [String: Task<ResolvedYouTubeStream, Error>] = [:]
    private var streamClientByVideoID: [String: YTFallbackPlayerClient] = [:]
    private var clientCooldowns: [YTFallbackPlayerClient: Date] = [:]
    private var lastSuccessfulClient: YTFallbackPlayerClient?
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
        return dir.appendingPathComponent("BMArtistPagesCache_v2.json")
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

    static func cleanTopicSuffix(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffixes = [" - Topic", " - Tema", " – Topic", " – Tema", " — Topic", " — Tema"]
        for suf in suffixes {
            if s.lowercased().hasSuffix(suf.lowercased()) {
                s = String(s.dropLast(suf.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return s.isEmpty ? raw : s
    }

    private static func sanitizedArtistPage(_ page: YouTubeArtistPage) -> YouTubeArtistPage {
        let cleanedSongs = page.topSongs.map { t -> PlayableTrack in
            let cleanedArtist = cleanTopicSuffix(t.artist)
            guard cleanedArtist != t.artist else { return t }
            return PlayableTrack(
                id: t.id, code: t.code, rawPos: t.rawPos, msgID: t.msgID,
                title: t.title, artist: cleanedArtist, collectionTitle: t.collectionTitle,
                year: t.year, duration: t.duration, coverURL: t.coverURL,
                thumbURL: t.thumbURL, isExplicit: t.isExplicit
            )
        }
        let cleanedVideos = page.videos.map { v -> PlayableTrack in
            let cleanedArtist = cleanTopicSuffix(v.artist)
            guard cleanedArtist != v.artist else { return v }
            return PlayableTrack(
                id: v.id, code: v.code, rawPos: v.rawPos, msgID: v.msgID,
                title: v.title, artist: cleanedArtist, collectionTitle: v.collectionTitle,
                year: v.year, duration: v.duration, coverURL: v.coverURL,
                thumbURL: v.thumbURL, isExplicit: v.isExplicit
            )
        }
        return YouTubeArtistPage(
            name: cleanTopicSuffix(page.name),
            browseId: page.browseId,
            bannerURL: page.bannerURL,
            description: page.description,
            subscriberText: page.subscriberText,
            latestRelease: page.latestRelease,
            topSongs: cleanedSongs,
            albums: page.albums,
            singlesAndEPs: page.singlesAndEPs,
            videos: cleanedVideos,
            similarArtists: page.similarArtists
        )
    }

    /// Returns a cached artist page immediately (0 ms, persisted across relaunches) so revisiting an artist never shows a spinner or error.
    func cachedArtistPage(name: String, browseId: String? = nil) -> YouTubeArtistPage? {
        loadArtistPageDiskCacheIfNeeded()
        let now = Date()
        if let bid = browseId, bid.hasPrefix("UC"),
           let entry = artistPageCache[bid], now.timeIntervalSince(entry.cachedAt) < artistPageTTL {
            return Self.sanitizedArtistPage(entry.page)
        }
        let key = Self.normalizeArtistKey(name)
        if !key.isEmpty,
           let entry = artistPageCache[key], now.timeIntervalSince(entry.cachedAt) < artistPageTTL {
            return Self.sanitizedArtistPage(entry.page)
        }
        return nil
    }

    private func storeArtistPageCache(_ page: YouTubeArtistPage, queriedName: String) {
        loadArtistPageDiskCacheIfNeeded()
        let now = Date()
        let cleaned = Self.sanitizedArtistPage(page)
        let key = Self.normalizeArtistKey(queriedName)
        let pageKey = Self.normalizeArtistKey(cleaned.name)
        let existing = (cleaned.browseId.flatMap { artistPageCache[$0]?.page })
            ?? (!key.isEmpty ? artistPageCache[key]?.page : nil)
            ?? (!pageKey.isEmpty ? artistPageCache[pageKey]?.page : nil)

        var merged = cleaned
        if let existing {
            let bestAlbums = cleaned.albums.count >= existing.albums.count ? cleaned.albums : existing.albums
            let bestSingles = cleaned.singlesAndEPs.count >= existing.singlesAndEPs.count ? cleaned.singlesAndEPs : existing.singlesAndEPs
            let bestVideos = cleaned.videos.count >= existing.videos.count ? cleaned.videos : existing.videos
            if bestAlbums.count != cleaned.albums.count || bestSingles.count != cleaned.singlesAndEPs.count || bestVideos.count != cleaned.videos.count {
                merged = YouTubeArtistPage(
                    name: cleaned.name,
                    browseId: cleaned.browseId,
                    bannerURL: cleaned.bannerURL ?? existing.bannerURL,
                    description: cleaned.description ?? existing.description,
                    subscriberText: cleaned.subscriberText ?? existing.subscriberText,
                    latestRelease: Self.pickLatestRelease(albums: bestAlbums, singles: bestSingles) ?? cleaned.latestRelease,
                    topSongs: cleaned.topSongs.isEmpty ? existing.topSongs : cleaned.topSongs,
                    albums: bestAlbums,
                    singlesAndEPs: bestSingles,
                    videos: bestVideos,
                    similarArtists: cleaned.similarArtists.isEmpty ? existing.similarArtists : cleaned.similarArtists
                )
            }
        }
        let entry = CachedArtistPageEntry(page: merged, cachedAt: now)
        if !key.isEmpty {
            artistPageCache[key] = entry
        }
        if !pageKey.isEmpty {
            artistPageCache[pageKey] = entry
        }
        if let bid = merged.browseId, bid.hasPrefix("UC") {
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
    private let recentSearchItemsKey = "bm.yt.recentSearchItems.v1"
    private let savedVideosKey = "bm.yt.savedVideos.v1"
    private let videoDatesKey = "bm.yt.videoPublishDates.v1"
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
                    thumbURL: (t.thumbURL ?? t.coverURL).map { Self.upgradeArtworkURL($0, size: 544) },
                    isExplicit: t.isExplicit
                )
            }
        }
        if let saved = UserDefaults.standard.stringArray(forKey: recentSearchesKey) {
            recentSearches = saved
        }
        if let data = UserDefaults.standard.data(forKey: recentSearchItemsKey),
           let decoded = try? JSONDecoder().decode([YouTubeRecentSearchEntry].self, from: data) {
            recentSearchItems = decoded
        }
        if let data = UserDefaults.standard.data(forKey: savedVideosKey),
           let decoded = try? JSONDecoder().decode([PlayableTrack].self, from: data) {
            savedVideos = decoded
        }
        if let data = UserDefaults.standard.data(forKey: videoDatesKey),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            videoPublishDates = decoded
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
                    artist: a.artist,
                    isExplicit: a.isExplicit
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
                    artist: a.artist,
                    isExplicit: a.isExplicit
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
            thumbURL: (track.thumbURL ?? track.coverURL).map { Self.upgradeArtworkURL($0, size: 544) },
            isExplicit: track.isExplicit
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
        insertRecentSearchEntry(.query(trimmed))
    }

    func recordRecentSearchArtist(_ artist: YouTubeArtistRef) {
        guard !artist.name.isEmpty else { return }
        insertRecentSearchEntry(.artist(artist))
    }

    func recordRecentSearchAlbum(_ album: YouTubeCollectionItem) {
        guard !album.browseId.isEmpty else { return }
        let upgraded = YouTubeCollectionItem(
            id: album.browseId,
            title: album.title,
            subtitle: album.subtitle,
            browseId: album.browseId,
            coverURL: album.coverURL.map { Self.upgradeArtworkURL($0, size: 1200) },
            artist: album.artist,
            isExplicit: album.isExplicit
        )
        insertRecentSearchEntry(.album(upgraded))
    }

    func recordRecentSearchTrack(_ track: PlayableTrack) {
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
            thumbURL: (track.thumbURL ?? track.coverURL).map { Self.upgradeArtworkURL($0, size: 544) },
            isExplicit: track.isExplicit
        )
        insertRecentSearchEntry(.track(upgraded))
    }

    private func insertRecentSearchEntry(_ entry: YouTubeRecentSearchEntry) {
        recentSearchItems.removeAll { $0.id == entry.id }
        recentSearchItems.insert(entry, at: 0)
        if recentSearchItems.count > 20 {
            recentSearchItems = Array(recentSearchItems.prefix(20))
        }
        if let data = try? JSONEncoder().encode(recentSearchItems) {
            UserDefaults.standard.set(data, forKey: recentSearchItemsKey)
        }
    }

    func removeRecentSearchEntry(_ entry: YouTubeRecentSearchEntry) {
        recentSearchItems.removeAll { $0.id == entry.id }
        if case .query(let q) = entry {
            recentSearches.removeAll { $0.caseInsensitiveCompare(q) == .orderedSame }
            UserDefaults.standard.set(recentSearches, forKey: recentSearchesKey)
        }
        if let data = try? JSONEncoder().encode(recentSearchItems) {
            UserDefaults.standard.set(data, forKey: recentSearchItemsKey)
        }
    }

    func clearRecentSearches() {
        recentSearches.removeAll()
        recentSearchItems.removeAll()
        UserDefaults.standard.removeObject(forKey: recentSearchesKey)
        UserDefaults.standard.removeObject(forKey: recentSearchItemsKey)
    }

    func clearRecentTracks() {
        recentTracks.removeAll()
        UserDefaults.standard.removeObject(forKey: recentTracksKey)
    }

    func removeRecentTrack(id: String) {
        recentTracks.removeAll { $0.id == id }
        if let data = try? JSONEncoder().encode(recentTracks) {
            UserDefaults.standard.set(data, forKey: recentTracksKey)
        }
    }

    func removeRecentSearch(_ query: String) {
        recentSearches.removeAll { $0 == query }
        recentSearchItems.removeAll {
            if case .query(let q) = $0 { return q == query }
            return false
        }
        UserDefaults.standard.set(recentSearches, forKey: recentSearchesKey)
        if let data = try? JSONEncoder().encode(recentSearchItems) {
            UserDefaults.standard.set(data, forKey: recentSearchItemsKey)
        }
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
            artist: album.artist,
            isExplicit: album.isExplicit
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

    func isSavedVideo(_ id: String) -> Bool {
        savedVideos.contains { $0.id == id }
    }

    func toggleSavedVideo(_ video: PlayableTrack) {
        if let idx = savedVideos.firstIndex(where: { $0.id == video.id }) {
            savedVideos.remove(at: idx)
        } else {
            savedVideos.insert(video, at: 0)
        }
        if let data = try? JSONEncoder().encode(savedVideos) {
            UserDefaults.standard.set(data, forKey: savedVideosKey)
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
                artist: album.artist,
                isExplicit: album.isExplicit
            )
            favoriteAlbums.insert(upgraded, at: 0)
        }
        if let data = try? JSONEncoder().encode(favoriteAlbums) {
            UserDefaults.standard.set(data, forKey: favoriteAlbumsKey)
        }
    }

    nonisolated private static let genericArtistLabels: Set<String> = [
        "youtube music", "canción", "cancion", "song", "video", "vídeo",
        "video musical", "music video", "videoclip", "official video", "video oficial",
        "álbum", "album", "sencillo", "single", "ep", "playlist",
        "lista de reproducción", "lista", "podcast", "episodio", "episode",
        "artista", "artist", "perfil", "profile", "canal", "channel",
        "música", "musica", "music", "desconocido", "unknown"
    ]

    /// Returns an empty string when `raw` is a placeholder label like "Video musical" or "YouTube Music".
    nonisolated static func displayAlbumName(for raw: String) -> String {
        isGenericLabel(raw) ? "" : raw
    }

    nonisolated private static func normalizeArtistKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es"))
            .lowercased()
    }

    nonisolated private static func isGenericLabel(_ raw: String) -> Bool {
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
    private static let videosSearchParams  = "EgWKAQIQAWoKEAkQBRAKEAMQBA%3D%3D"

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
                thumbURL: t.thumbURL,
                isExplicit: t.isExplicit
            )
            if let data = try? JSONEncoder().encode(recentTracks) {
                UserDefaults.standard.set(data, forKey: recentTracksKey)
            }
        }
    }

    func resolveAlbum(for track: PlayableTrack) async -> YouTubeCollectionItem? {
        let hasRealCollectionTitle = !Self.isGenericLabel(track.collectionTitle)

        // 1. Cached direct album browseId from when the song was parsed
        if let bid = albumBrowseIDByTrack[track.id], !bid.isEmpty, hasRealCollectionTitle {
            return YouTubeCollectionItem(
                id: bid,
                title: track.collectionTitle,
                subtitle: track.artist,
                browseId: bid,
                coverURL: track.coverURL
            )
        }

        let artistPart = Self.isGenericLabel(track.artist) ? "" : track.artist
        let targetArtist = Self.normalizeArtistKey(artistPart)

        // 2. If this track came from a music video or generic label, resolve its real official song first
        // so we read the exact album instead of searching "Video musical <artist>".
        if !hasRealCollectionTitle {
            let songQuery = "\(track.title) \(artistPart)".trimmingCharacters(in: .whitespacesAndNewlines)
            if !songQuery.isEmpty,
               let songs = try? await search(query: songQuery) {
                let targetTitle = Self.normalizeArtistKey(track.title)
                if let matchedSong = songs.first(where: { s in
                    let st = Self.normalizeArtistKey(s.title)
                    let sa = Self.normalizeArtistKey(s.artist)
                    let titleMatch = st == targetTitle || st.contains(targetTitle) || targetTitle.contains(st)
                    let artistMatch = targetArtist.isEmpty || sa.contains(targetArtist) || targetArtist.contains(sa)
                    return titleMatch && artistMatch && !Self.isGenericLabel(s.collectionTitle)
                }) {
                    if let realBid = albumBrowseIDByTrack[matchedSong.id], !realBid.isEmpty {
                        albumBrowseIDByTrack[track.id] = realBid
                        return YouTubeCollectionItem(
                            id: realBid,
                            title: matchedSong.collectionTitle,
                            subtitle: matchedSong.artist,
                            browseId: realBid,
                            coverURL: matchedSong.coverURL ?? track.coverURL
                        )
                    }
                    // Fall through to search the real album name discovered on the official song
                    let foundAlbum = matchedSong.collectionTitle
                    if let found = await strictSearchAlbum(title: foundAlbum, artist: matchedSong.artist) {
                        albumBrowseIDByTrack[track.id] = found.browseId
                        return found
                    }
                }
            }
        }

        // 3. Strict album search using the real collection title (or track title as last resort)
        let titlePart = hasRealCollectionTitle ? track.collectionTitle : track.title
        if let best = await strictSearchAlbum(title: titlePart, artist: artistPart) {
            albumBrowseIDByTrack[track.id] = best.browseId
            return best
        }
        return nil
    }

    private func strictSearchAlbum(title titlePart: String, artist artistPart: String) async -> YouTubeCollectionItem? {
        let query = "\(titlePart) \(artistPart)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty,
              let json = try? await postWebRemix(
                endpoint: "search",
                body: ["query": query, "params": Self.albumsSearchParams]
              ) else { return nil }

        var candidates: [YouTubeCollectionItem] = []
        Self.collectAlbumItems(in: json, into: &candidates)
        guard !candidates.isEmpty else { return nil }

        let targetAlbum = Self.normalizeArtistKey(titlePart)
        let targetArtist = Self.normalizeArtistKey(artistPart)

        // Exact title + artist match first
        if let exact = candidates.first(where: { item in
            let it = Self.normalizeArtistKey(item.title)
            let isub = Self.normalizeArtistKey(item.subtitle)
            return it == targetAlbum && (targetArtist.isEmpty || isub.contains(targetArtist))
        }) {
            return exact
        }
        // Fuzzy title containment + matching artist (never return an unrelated album by the same artist)
        return candidates.first(where: { item in
            let it = Self.normalizeArtistKey(item.title)
            let isub = Self.normalizeArtistKey(item.subtitle)
            let titleOk = !targetAlbum.isEmpty && (it.contains(targetAlbum) || targetAlbum.contains(it))
            let artistOk = targetArtist.isEmpty || isub.contains(targetArtist)
            return titleOk && artistOk
        })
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


    // MARK: - AI-Slop / Spam Compilation Filter & Taste Ranking

    /// Returns true only when the user explicitly searched for AI-generated music.
    nonisolated static func queryExplicitlyRequestsAI(_ query: String) -> Bool {
        let q = normalizeFilterText(query)
        guard !q.isEmpty else { return false }
        let phrases = [
            "ai cover", "ai music", "ai song", "ai version", "ai generated",
            "ai remix", "ai voice", "ai singer", "ai band", "ai artist",
            "artificial intelligence", "inteligencia artificial",
            "musica ia", "cancion ia", "cover ia", "hecha con ia",
            "hecho con ia", "generada con ia", "generado con ia", "con ia",
            "suno", "udio", "riffusion", "boomy", "musicfy", "vocaloid"
        ]
        if phrases.contains(where: { q.contains($0) }) { return true }
        let tokens = q.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        return tokens.contains("ai") || tokens.contains("ia")
    }

    nonisolated private static func normalizeFilterText(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Detects obvious AI-generated music tags (Suno/Udio/AI Cover/etc.).
    nonisolated static func isExplicitAIContent(title: String, artist: String = "", subtitle: String = "") -> Bool {
        let combined = normalizeFilterText("\(title) \(artist) \(subtitle)")
        guard !combined.isEmpty else { return false }
        let hardPhrases = [
            "ai cover", "ai version", "ai music", "ai song", "ai generated",
            "made with ai", "ai remix", "ai voice", "ai vocal", "ai singer",
            "ai band", "ai artist", "ai radio", "ai beats", "ai mashup",
            "suno ai", "suno", "udio ai", "udio", "riffusion", "boomy", "musicfy",
            "ia cover", "musica ia", "cancion ia", "hecho con ia", "hecha con ia",
            "generado con ia", "generada con ia", "(ai)", "[ai]", "ft. ai", "feat. ai",
            "powered by ai"
        ]
        if hardPhrases.contains(where: { combined.contains($0) }) {
            return true
        }
        return false
    }

    /// Detects generic SEO spam compilation albums (e.g. "Best R&B Albums of 2026", "4K Ultra HD", "Top 100 Songs 2026").
    nonisolated static func isSpamCompilation(title: String, artist: String = "", subtitle: String = "") -> Bool {
        let t = normalizeFilterText(title)
        let s = normalizeFilterText(subtitle)
        let a = normalizeFilterText(artist)
        let combined = "\(t) \(s) \(a)"

        if isExplicitAIContent(title: title, artist: artist, subtitle: subtitle) {
            return true
        }

        let spamPhrases = [
            "4k ultra hd", "ultra hd", "copyright free", "no copyright",
            "royalty free", "type beat", "nonstop mix", "mega mix 20",
            "background music", "music for studying", "music for sleeping",
            "relaxing music 20", "study music 20", "sleep music 20",
            "workout music 20", "hits collection", "greek hits",
            "full album 20", "playlist 20",
            "sleep music", "luxury hotel music", "silver screen superstars",
            "late night jazz lounge", "smooth jazz radio", "soundtrack favourites",
            "essential musicals", "essential film soundtrack", "knightsbridge"
        ]
        if spamPhrases.contains(where: { combined.contains($0) }) {
            return true
        }

        let lowQualityPhrases = [
            "karaoke", "backing track", "sped up", "speed up",
            "slowed + reverb", "slowed & reverb", "slowed reverb",
            "8d audio", "nightcore", "tribute to", "tribute band",
            "in the style of", "originally performed by", "music box version",
            "lullaby version", "ringtone", "sing2guitar", "sing2piano"
        ]
        if lowQualityPhrases.contains(where: { combined.contains($0) }) {
            return true
        }

        // Regex catches titles like "Best R&B Albums of 2026", "The Best Greek Music 2026", "Top 50 Hits 2026"
        let spamPatterns = [
            #"(?:the\s+)?best\s+[\w\s&\-]{1,28}\b(albums?|music|songs?|hits?|tracks?)\b.*20\d{2}"#,
            #"(?:the\s+)?best\s+(?:r&b|pop|rock|rap|hip[\s\-]?hop|indie|greek|latin|jazz|country|edm|house|chill)\b.*\b(albums?|music|songs?|hits?)\b"#,
            #"\btop\s+\d{1,3}\s+[\w\s&\-]{0,20}\b(songs?|hits?|albums?|music|tracks?)\b"#,
            #"\bgreatest\s+hits\s+20\d{2}\b"#
        ]
        for pattern in spamPatterns {
            if t.range(of: pattern, options: .regularExpression) != nil {
                return true
            }
        }
        return false
    }

    /// Returns true if an item directly matches what the user typed (so specific searches still surface it).
    nonisolated private static func directlyMatchesQuery(query: String, title: String, artist: String) -> Bool {
        let q = normalizeFilterText(query)
        guard q.count >= 2 else { return false }
        let t = normalizeFilterText(title)
        let a = normalizeFilterText(artist)
        return t == q || a == q || t.contains(q) || a.contains(q)
    }

    /// Computes a personalization score from the user's listening history (followed artists, recent tracks/albums, favorites).
    func tasteScore(forArtist artistName: String, verifiedArtistNames: Set<String> = []) -> Int {
        let key = Self.normalizeArtistKey(artistName)
        guard !key.isEmpty else { return 0 }
        var score = 0

        if followedArtists.contains(where: { Self.normalizeArtistKey($0.name) == key }) {
            score += 80
        }
        if favoriteAlbums.contains(where: { Self.normalizeArtistKey($0.artist ?? "") == key }) {
            score += 45
        }
        let recentTrackMatches = recentTracks.filter { Self.normalizeArtistKey($0.artist) == key }.count
        if recentTrackMatches > 0 {
            score += 30 + min(recentTrackMatches * 10, 40)
        }
        let recentAlbumMatches = recentAlbums.filter { Self.normalizeArtistKey($0.artist ?? "") == key }.count
        if recentAlbumMatches > 0 {
            score += 20 + min(recentAlbumMatches * 8, 24)
        }
        if verifiedArtistNames.contains(key) {
            score += 35
        }
        return score
    }

    /// Filters unrequested AI slop / spam compilations and ranks remaining items by relevance, authenticity, and user taste.
    func filterAndRankAlbums(
        _ albums: [YouTubeCollectionItem],
        query: String,
        strictRecommendation: Bool = false,
        verifiedArtists: [YouTubeArtistRef] = []
    ) -> [YouTubeCollectionItem] {
        let allowAI = !strictRecommendation && Self.queryExplicitlyRequestsAI(query)
        let verifiedKeys = Set(verifiedArtists.map { Self.normalizeArtistKey($0.name) })
        let qNorm = Self.normalizeFilterText(query)

        let filtered = albums.filter { album in
            let isAI = Self.isExplicitAIContent(title: album.title, artist: album.artist ?? "", subtitle: album.subtitle)
            let isSpam = Self.isSpamCompilation(title: album.title, artist: album.artist ?? "", subtitle: album.subtitle)
            if strictRecommendation {
                return !isAI && !isSpam
            }
            if isAI {
                return allowAI || Self.directlyMatchesQuery(query: query, title: album.title, artist: album.artist ?? "")
            }
            if isSpam {
                return Self.directlyMatchesQuery(query: query, title: album.title, artist: album.artist ?? "")
            }
            return true
        }

        return filtered.enumerated().sorted { lhs, rhs in
            let ls = albumRankScore(lhs.element, qNorm: qNorm, verifiedKeys: verifiedKeys, baseIndex: lhs.offset)
            let rs = albumRankScore(rhs.element, qNorm: qNorm, verifiedKeys: verifiedKeys, baseIndex: rhs.offset)
            if ls != rs { return ls > rs }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private func albumRankScore(
        _ album: YouTubeCollectionItem,
        qNorm: String,
        verifiedKeys: Set<String>,
        baseIndex: Int
    ) -> Int {
        var score = tasteScore(forArtist: album.artist ?? "", verifiedArtistNames: verifiedKeys)
        let titleNorm = Self.normalizeFilterText(album.title)
        let artistNorm = Self.normalizeFilterText(album.artist ?? "")
        if !qNorm.isEmpty {
            if titleNorm == qNorm { score += 60 }
            else if titleNorm.hasPrefix(qNorm) { score += 30 }
            else if titleNorm.contains(qNorm) { score += 15 }
            if artistNorm == qNorm { score += 55 }
            else if artistNorm.contains(qNorm) { score += 20 }
        }
        // Slight preference for original YouTube Music ranking among ties
        score += max(0, 20 - baseIndex)
        return score
    }

    /// Filters unrequested AI slop from tracks and boosts tracks by the user's favorite / recently listened artists.
    func filterAndRankTracks(
        _ tracks: [PlayableTrack],
        query: String,
        strictRecommendation: Bool = false,
        verifiedArtists: [YouTubeArtistRef] = []
    ) -> [PlayableTrack] {
        let allowAI = !strictRecommendation && Self.queryExplicitlyRequestsAI(query)
        let verifiedKeys = Set(verifiedArtists.map { Self.normalizeArtistKey($0.name) })
        let qNorm = Self.normalizeFilterText(query)

        let filtered = tracks.filter { track in
            let isAI = Self.isExplicitAIContent(title: track.title, artist: track.artist)
            let isSpam = Self.isSpamCompilation(title: track.title, artist: track.artist)
            if strictRecommendation {
                return !isAI && !isSpam
            }
            if isAI {
                return allowAI || Self.directlyMatchesQuery(query: query, title: track.title, artist: track.artist)
            }
            if isSpam {
                let qLow = Self.normalizeFilterText(query)
                let asksForKaraokeOrCover = qLow.contains("karaoke") || qLow.contains("tribute")
                    || qLow.contains("backing") || qLow.contains("cover") || qLow.contains("sing2")
                if asksForKaraokeOrCover { return true }
                let tLow = Self.normalizeFilterText(track.title + " " + track.artist)
                let hardKaraoke = tLow.contains("originally performed by") || tLow.contains("in the style of")
                    || tLow.contains("karaoke") || tLow.contains("sing2guitar") || tLow.contains("sing2piano")
                if hardKaraoke { return false }
                return Self.directlyMatchesQuery(query: query, title: track.title, artist: track.artist)
            }
            return true
        }

        return filtered.enumerated().sorted { lhs, rhs in
            let ls = trackRankScore(lhs.element, qNorm: qNorm, verifiedKeys: verifiedKeys, baseIndex: lhs.offset)
            let rs = trackRankScore(rhs.element, qNorm: qNorm, verifiedKeys: verifiedKeys, baseIndex: rhs.offset)
            if ls != rs { return ls > rs }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private func trackRankScore(
        _ track: PlayableTrack,
        qNorm: String,
        verifiedKeys: Set<String>,
        baseIndex: Int
    ) -> Int {
        var score = tasteScore(forArtist: track.artist, verifiedArtistNames: verifiedKeys)
        let titleNorm = Self.normalizeFilterText(track.title)
        let artistNorm = Self.normalizeFilterText(track.artist)
        if !qNorm.isEmpty {
            if titleNorm == qNorm { score += 50 }
            else if titleNorm.hasPrefix(qNorm) { score += 25 }
            else if titleNorm.contains(qNorm) { score += 12 }
            if artistNorm == qNorm { score += 45 }
            else if artistNorm.contains(qNorm) { score += 18 }
        }
        // Preserve YouTube Music's strong default ordering when scores are close
        score += max(0, 24 - baseIndex)
        return score
    }

    /// Fetches live autocomplete query suggestions from YouTube Music (`music/get_search_suggestions`).
    func fetchSearchSuggestions(query: String, limit: Int = 3) async -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let json = try? await postWebRemix(
                  endpoint: "music/get_search_suggestions",
                  body: ["input": trimmed]
              ) else { return [trimmed] }

        var results: [String] = []
        var seen = Set<String>()

        func collect(from obj: Any) {
            if let dict = obj as? [String: Any] {
                if let renderer = dict["searchSuggestionRenderer"] as? [String: Any],
                   let suggestion = renderer["suggestion"] as? [String: Any],
                   let runs = suggestion["runs"] as? [[String: Any]] {
                    let text = runs.compactMap { $0["text"] as? String }.joined()
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let key = text.lowercased()
                    if !text.isEmpty && seen.insert(key).inserted {
                        results.append(text)
                    }
                }
                for v in dict.values { collect(from: v) }
            } else if let arr = obj as? [Any] {
                for item in arr { collect(from: item) }
            }
        }

        collect(from: json)
        let exactKey = trimmed.lowercased()
        if !seen.contains(exactKey) {
            results.insert(trimmed, at: 0)
        }
        return Array(results.prefix(limit))
    }

    /// Searches official YouTube Music videos matching `query` (filtered against AI slop, karaoke, and random reaction spam).
    func searchVideos(query: String, limit: Int = 12) async -> [PlayableTrack] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let json = try? await postWebRemix(
                  endpoint: "search",
                  body: ["query": trimmed, "params": Self.videosSearchParams]
              ) else { return [] }
        var trackToArtist: [String: String] = [:]
        var nameToBrowse: [String: String] = [:]
        var albumToTrack: [String: String] = [:]
        var raw = Self.extractTracks(
            from: json,
            artistByTrack: &trackToArtist,
            artistByName: &nameToBrowse,
            albumByTrack: &albumToTrack
        )
        var continuation = Self.extractContinuationToken(from: json)
        var seenTokens = Set<String>()
        var pagesFetched = 1
        let maxPages = limit > 20 ? 3 : 1
        while pagesFetched < maxPages, raw.count < limit + 15, let token = continuation, !token.isEmpty, seenTokens.insert(token).inserted {
            guard let nextJSON = try? await postWebRemix(
                endpoint: "search",
                body: ["continuation": token]
            ) else { break }
            let nextRaw = Self.extractTracks(
                from: nextJSON,
                artistByTrack: &trackToArtist,
                artistByName: &nameToBrowse,
                albumByTrack: &albumToTrack
            )
            if nextRaw.isEmpty { break }
            recordCredits(in: nextJSON)
            raw.append(contentsOf: nextRaw)
            continuation = Self.extractContinuationToken(from: nextJSON)
            pagesFetched += 1
        }
        recordArtistLinks(trackToArtist, byName: nameToBrowse, albumByTrack: albumToTrack)
        recordCredits(in: json)

        let qLow = Self.normalizeFilterText(trimmed)
        let allowNoise = qLow.contains("reaction") || qLow.contains("unboxing") || qLow.contains("tutorial")
        var seen = Set<String>()
        let unique = raw.filter { seen.insert($0.id).inserted }.filter { v in
            if !allowNoise {
                let tLow = Self.normalizeFilterText(v.title)
                if tLow.contains("reaction") || tLow.contains("unboxing") || tLow.contains("tutorial") {
                    return false
                }
            }
            return true
        }
        let ranked = filterAndRankTracks(unique, query: trimmed, strictRecommendation: false)
        return Array(ranked.prefix(limit)).map { v in
            PlayableTrack(
                id: v.id, code: v.code, rawPos: v.rawPos, msgID: v.msgID,
                title: v.title, artist: v.artist, collectionTitle: "Video musical",
                year: v.year, duration: v.duration, coverURL: v.coverURL,
                thumbURL: v.thumbURL, isExplicit: v.isExplicit
            )
        }
    }

    /// Normalizes a music video title by stripping common video suffixes so it matches album track titles accurately.
    nonisolated static func normalizeVideoBaseTitle(_ raw: String) -> String {
        var s = normalizeFilterText(raw)
        let patterns = [
            #"\s*[\(\[]\s*(?:official\s*(?:music\s*)?video|music\s*video|lyric\s*video|lyrics|visualizer|visualiser|audio|official\s*audio|video\s*oficial|hd|4k|hq|live(?:\s+version|\s+from\s+[^\)\]]*)?|angry\s+live\s+version|acoustic|performance|vevo|behind\s+the\s+scenes|explicit|clean)\s*[\)\]]"#,
            #"\s*[-–|]\s*(?:official\s*(?:music\s*)?video|music\s*video|lyric\s*video|video\s*oficial|visualizer|official\s*audio).*$"#
        ]
        for pat in patterns {
            s = s.replacingOccurrences(of: pat, with: "", options: .regularExpression)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Trozos comparables de un título: sin artista, sin "feat." y sin etiquetas de video.
    nonisolated private static func songSegments(_ raw: String, artist: String) -> [String] {
        func clean(_ text: String) -> String {
            text.replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let artistKey = clean(normalizeFilterText(artist))
        let stripped = normalizeFilterText(raw)
            .replacingOccurrences(of: #"[\(\[][^\)\]]*\b(official|oficial|video|audio|lyrics?|visuali[sz]er|feat|ft|with|live|performance|4k|hd|explicit|clean|remaster(ed)?)\b[^\)\]]*[\)\]]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s[-–—|]\s|\s*\|\s*|:\s"#, with: "\n", options: .regularExpression)
        // Títulos tipo: BTS 'Dynamite' Official MV
        let quoted = stripped
            .components(separatedBy: "\n")
            .flatMap { line -> [String] in
                guard let r = line.range(of: #"(?<![\p{L}\p{N}])['"‘“][^"‘’“”]{2,80}?['"’”](?![\p{L}\p{N}])"#, options: .regularExpression) else { return [line] }
                return [line, String(line[r].dropFirst().dropLast())]
            }
        return quoted.compactMap { part in
            let key = clean(part
                .replacingOccurrences(of: #"\s(feat\.?|ft\.?)\s.*$"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\b(official\s+(music\s+)?video|official\s+audio|official\s+mv|lyric\s+video|music\s+video|video\s+oficial|visuali[sz]er)\b"#, with: " ", options: .regularExpression))
            guard !key.isEmpty else { return nil }
            if !artistKey.isEmpty && " \(key) ".contains(" \(artistKey) ") { return nil }
            return key
        }
    }

    /// Cómo se relaciona un video con el álbum. Solo cuentan palabras completas, nunca pedazos.
    nonisolated private static func albumLink(videoTitle: String, artist: String, trackKeys: Set<String>, albumKey: String, subtitles: [String], coreTokens: [String]) -> (track: Bool, album: Bool) {
        let segments = songSegments(videoTitle, artist: artist)
        let words = normalizeFilterText(videoTitle)
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let padded = " \(words) "
        func hasPhrase(_ phrase: String) -> Bool {
            let key = phrase
                .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Un nombre corto ("red", "her") aparece en demasiados títulos para servir de prueba.
            return (key.count >= 6 || key.contains(" ")) && padded.contains(" \(key) ")
        }
        let track = segments.contains { trackKeys.contains($0) }
        let album = (!albumKey.isEmpty && segments.contains(albumKey))
            || hasPhrase(albumKey)
            || subtitles.contains(where: hasPhrase)
            || (coreTokens.count >= 2 && coreTokens.allSatisfy { padded.contains(" \($0) ") })
        return (track, album)
    }

    /// Strictly verifies that a video's artist/channel belongs to the official artist (blocking fan accounts, lyrics channels, etc.).
    nonisolated static func isOfficialArtistMatch(videoArtist: String, targetArtist: String) -> Bool {
        let aKey = normalizeArtistKey(targetArtist)
        let rawLow = normalizeFilterText(videoArtist)
        let vKey = normalizeArtistKey(videoArtist)
        guard !aKey.isEmpty, !vKey.isEmpty else { return false }

        let fanNoise: Set<String> = [
            "fan", "fans", "fanpage", "updates", "update", "daily", "news",
            "lyrics", "lyric", "edits", "edit", "archive", "charts", "chart",
            "stan", "club", "brasil", "brazil", "mexico", "peru", "chile",
            "spain", "espana", "arg", "argentina", "colombia", "latam", "world",
            "clips", "moments", "karaoke", "cover", "covers", "tribute", "reaction",
            "reactions", "hq", "hd", "tv", "radio", "podcast", "network"
        ]

        let aCompact = aKey.replacingOccurrences(of: " ", with: "")
        let vCompact = vKey.replacingOccurrences(of: " ", with: "")

        // Exact match or official VEVO/Official/Music suffix (handles both "ArianaGrandeVEVO" and "Ariana Grande VEVO")
        if vCompact == aCompact || vCompact == "\(aCompact)vevo" || vCompact == "\(aCompact)official" || vCompact == "\(aCompact)music" {
            return true
        }

        // Check multi-artist credits (e.g. "Ariana Grande, The Weeknd" or "Lady Gaga & Ariana Grande")
        let sepPattern = #"(?:,|&|\bfeat\.?\b|\bft\.?\b|\bx\b|\band\b|\by\b)"#
        let parts = rawLow
            .replacingOccurrences(of: sepPattern, with: "|", options: .regularExpression)
            .components(separatedBy: "|")
            .map { normalizeArtistKey($0).replacingOccurrences(of: " ", with: "") }
            .filter { !$0.isEmpty }
        if parts.contains(where: { $0 == aCompact || $0 == "\(aCompact)vevo" || $0 == "\(aCompact)official" }) {
            let tokens = Set(rawLow.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
            if tokens.isDisjoint(with: fanNoise) {
                return true
            }
        }
        return false
    }

    /// Fetches official music videos strictly belonging to a specific album.
    /// Separates LIVE/TOUR albums from STUDIO albums and filters out unrelated TV appearances (e.g. SNL).
    func fetchAlbumVideos(artist: String, albumTitle: String, trackTitles: [String] = [], albumYear: String? = nil, browseId: String? = nil, limit: Int = 8) async -> [PlayableTrack] {
        let a = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = albumTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty else { return [] }

        let albumLow = Self.normalizeFilterText(t)
        let isLiveAlbum = albumLow.range(of: #"\b(live|en vivo|tour|concert|unplugged|session|sessions)\b"#, options: .regularExpression) != nil
        let albumMentionsTV = albumLow.contains("snl") || albumLow.contains("tiny desk") || albumLow.contains("mtv")

        let albumNorm = Self.normalizeVideoBaseTitle(t)
        // Extract edition subtitles (e.g. "eternal sunshine deluxe: brighter days ahead" -> "brighter days ahead")
        // so official short films / companion films match their deluxe edition universally.
        let subtitleParts = t
            .components(separatedBy: CharacterSet(charactersIn: ":—–()[]"))
            .map { Self.normalizeVideoBaseTitle($0) }
            .filter { part in
                part.count >= 5 &&
                part != albumNorm &&
                !["deluxe", "deluxe edition", "expanded edition", "standard edition", "live album", "tour live", "slightly deluxe", "bonus track version", "anniversary edition"].contains(part)
            }
        let targetYearInt = albumYear.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let trackKeys = Set(trackTitles.flatMap { Self.songSegments($0, artist: a) })
        let albumKey = Self.songSegments(t, artist: "").joined(separator: " ")
        let official = browseId.flatMap { albumOfficialVideos[$0] } ?? []
        let officialIDs = Set(official.map(\.msgID))

        var queries: [String] = []
        if isLiveAlbum {
            if !t.isEmpty { queries.append("\(a) \(t)") }
            for tr in trackTitles.prefix(6) {
                let base = Self.normalizeVideoBaseTitle(tr)
                if !base.isEmpty {
                    let q = "\(a) \(base) live"
                    if !queries.contains(q) { queries.append(q) }
                }
            }
        } else {
            if !t.isEmpty {
                queries.append("\(a) \(t)")
                queries.append("\(a) \(t) behind the scenes")
                queries.append("\(a) \(t) short film")
            }
            for tr in trackTitles.prefix(6) {
                let trimmed = tr.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    let q = "\(a) \(trimmed)"
                    if !queries.contains(q) { queries.append(q) }
                }
            }
        }
        guard !queries.isEmpty else { return official }

        var gathered: [PlayableTrack] = []
        await withTaskGroup(of: [PlayableTrack].self) { group in
            for q in queries {
                group.addTask { [weak self] in
                    guard let self else { return [] }
                    return await self.searchVideos(query: q, limit: 12)
                }
            }
            for await batch in group {
                gathered.append(contentsOf: batch)
            }
        }

        let tvKeywords = [
            "snl", "saturday night live", "jimmy fallon", "tonight show",
            "stephen colbert", "late show", "tiny desk", "graham norton",
            "kimmel", "bbc radio", "live lounge", "npr"
        ]
        let companionKeywords = [
            "behind the scenes", "making of", "short film", "visualizer", "visualiser",
            "teaser", "trailer", "detras de escenas", "cortometraje", "official video",
            "music video", "lyric video", "vevo"
        ]
        let versionQualifiers = ["extended", "remix", "acoustic", "a cappella", "acapella", "demo"]
        let rawTrackLows = trackTitles.map { Self.normalizeFilterText($0) }

        var seen = Set<String>()
        let unique = gathered.filter { !officialIDs.contains($0.msgID) && seen.insert($0.id).inserted }
        let coreAlbumTokens = albumNorm
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 4 && !["the", "live", "album", "tour", "deluxe", "edition", "expanded", "with", "from"].contains($0) }

        // Pre-filter obvious mismatches before calling player metadata for exact publishDate & description
        let candidates = unique.filter { v in
            let vLow = Self.normalizeFilterText(v.title)
            let videoIsLive = vLow.range(of: #"\b(live|en vivo|tour|concert|unplugged)\b"#, options: .regularExpression) != nil
            let videoIsTV = tvKeywords.contains { vLow.contains($0) }
            if isLiveAlbum {
                guard videoIsLive else { return false }
                if !albumMentionsTV && videoIsTV { return false }
            } else {
                if videoIsLive { return false }
            }
            for qWord in versionQualifiers {
                if vLow.contains(qWord) && !albumLow.contains(qWord) {
                    if !rawTrackLows.contains(where: { $0.contains(qWord) }) { return false }
                }
            }
            let link = Self.albumLink(videoTitle: v.title, artist: a, trackKeys: trackKeys, albumKey: albumKey, subtitles: subtitleParts, coreTokens: coreAlbumTokens)
            return link.track || link.album
        }

        // Fetch real publish dates, descriptions, and owner channel names so era/album checks are reliable
        await fetchMissingVideoDates(for: candidates + official, requireDescription: true)

        let scored: [(video: PlayableTrack, score: Int, sortKey: String)] = candidates.compactMap { v in
            let channelName = videoChannels[v.msgID] ?? ""
            let artistOK = Self.isOfficialArtistMatch(videoArtist: v.artist, targetArtist: a)
                || (!channelName.isEmpty && Self.isOfficialArtistMatch(videoArtist: channelName, targetArtist: a))
            guard artistOK else { return nil }

            let vLow = Self.normalizeFilterText(v.title)
            let descLow = Self.normalizeFilterText(videoDescriptions[v.msgID] ?? "")

            let link = Self.albumLink(videoTitle: v.title, artist: a, trackKeys: trackKeys, albumKey: albumKey, subtitles: subtitleParts, coreTokens: coreAlbumTokens)
            let descMentionsAlbum = (albumNorm.count >= 4 && descLow.contains(albumNorm))
                || subtitleParts.contains(where: { $0.count >= 5 && descLow.contains($0) })
            let isCompanion = companionKeywords.contains { vLow.contains($0) }

            let pubISO = videoPublishDates[v.msgID]
            let pubYear = pubISO.flatMap { Int($0.prefix(4)) } ?? Int(v.year ?? "")
            let pubMonth = pubISO.flatMap { $0.count >= 7 ? Int($0.dropFirst(5).prefix(2)) : nil }

            // Strict Date / Era verification (blocks e.g. 2024 videos from appearing inside a 2026 album)
            if let ay = targetYearInt {
                if let vy = pubYear {
                    if vy <= ay - 2 {
                        return nil
                    }
                    if vy == ay - 1 {
                        // Only allow late-year pre-release singles (July–Dec of ay-1) that directly tie to this album
                        let isLatePreRelease = (pubMonth ?? 0) >= 7
                        if !(descMentionsAlbum || (isLatePreRelease && (link.track || link.album))) {
                            return nil
                        }
                    }
                    if !isLiveAlbum && vy > ay + 1 && !descMentionsAlbum {
                        return nil
                    }
                } else {
                    // Undated videos require strong explicit album/subtitle/description proof
                    if !(descMentionsAlbum || link.album) {
                        return nil
                    }
                }
            }

            // Multi-signal confidence score
            var score = 0
            if descMentionsAlbum { score += 4 }
            if link.track || link.album { score += 3 }
            if let ay = targetYearInt, let vy = pubYear {
                if vy == ay { score += 2 }
                else if vy == ay + 1 { score += 1 }
            }
            if isCompanion { score += 1 }

            let minScore = isLiveAlbum ? 2 : 3
            guard score >= minScore else { return nil }
            return (video: v, score: score, sortKey: videoDateSortKey(for: v))
        }

        let sorted = scored.sorted { lhs, rhs in
            if lhs.sortKey != rhs.sortKey { return lhs.sortKey > rhs.sortKey }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let lTour = Self.normalizeFilterText(lhs.video.title).contains("tour") ? 1 : 0
            let rTour = Self.normalizeFilterText(rhs.video.title).contains("tour") ? 1 : 0
            return lTour > rTour
        }
        let found = sorted.prefix(max(0, limit - official.count)).map(\.video)
        return sortVideosByDate(official + found)
    }


    func formattedVideoDate(for video: PlayableTrack) -> String? {
        if let iso = videoPublishDates[video.msgID], !iso.isEmpty {
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.dateFormat = "yyyy-MM-dd"
            if let date = parser.date(from: String(iso.prefix(10))) {
                let out = DateFormatter()
                out.locale = Locale(identifier: "es_ES")
                out.dateFormat = "d MMM yyyy"
                return out.string(from: date).replacingOccurrences(of: ".", with: "")
            }
            return String(iso.prefix(4))
        }
        return video.year
    }

    func sortVideosByDate(_ videos: [PlayableTrack]) -> [PlayableTrack] {
        videos.sorted { lhs, rhs in
            let lKey = videoDateSortKey(for: lhs)
            let rKey = videoDateSortKey(for: rhs)
            if lKey != rKey { return lKey > rKey }
            return false
        }
    }

    private func videoDateSortKey(for video: PlayableTrack) -> String {
        if let iso = videoPublishDates[video.msgID], !iso.isEmpty {
            return String(iso.prefix(10))
        }
        if let y = video.year, y.count == 4, Int(y) != nil {
            return "\(y)-01-01"
        }
        return ""
    }

    func fetchMissingVideoDates(for videos: [PlayableTrack], requireDescription: Bool = false) async {
        let missingIDs = Array(Set(videos.map(\.msgID).filter {
            !$0.isEmpty && (videoPublishDates[$0] == nil || (requireDescription && videoDescriptions[$0] == nil))
        }))
        guard !missingIDs.isEmpty else { return }
        let apiKey = await YouTubeConfigStore.shared.apiKey
        var fetchedDates: [String: String] = [:]
        // Batch up to 6 concurrent lookups to keep load fast and avoid rate limits
        let chunkSize = 6
        var idx = 0
        while idx < missingIDs.count {
            let slice = Array(missingIDs[idx..<min(idx + chunkSize, missingIDs.count)])
            idx += chunkSize
            let batch = await withTaskGroup(of: (String, String?, String?, String?).self) { group in
                for vid in slice {
                    group.addTask {
                        let meta = await self.fetchVideoMetadata(videoId: vid, apiKey: apiKey)
                        return (vid, meta.publishDate, meta.description, meta.channelName)
                    }
                }
                var out: [(String, String?, String?, String?)] = []
                for await item in group { out.append(item) }
                return out
            }
            for (vid, dateStr, desc, channel) in batch {
                if let dateStr, !dateStr.isEmpty {
                    fetchedDates[vid] = dateStr
                }
                if let desc {
                    videoDescriptions[vid] = desc
                }
                if let channel, !channel.isEmpty {
                    videoChannels[vid] = channel
                }
            }
        }
        guard !fetchedDates.isEmpty else { return }
        for (k, v) in fetchedDates {
            videoPublishDates[k] = v
        }
        if let data = try? JSONEncoder().encode(videoPublishDates) {
            UserDefaults.standard.set(data, forKey: videoDatesKey)
        }
    }

    private func fetchVideoMetadata(videoId: String, apiKey: String) async -> (publishDate: String?, description: String?, channelName: String?) {
        guard let url = URL(string: "https://youtubei.googleapis.com/youtubei/v1/player?key=\(apiKey)&prettyPrint=false") else {
            return (nil, nil, nil)
        }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(YTClients.browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        let body: [String: Any] = [
            "context": ["client": ["clientName": "WEB", "clientVersion": YTClients.webVersion, "hl": "es", "gl": "US"]],
            "videoId": videoId
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, nil, nil)
        }
        let micro = json["microformat"] as? [String: Any]
        let renderer = micro?["playerMicroformatRenderer"] as? [String: Any]
        let details = json["videoDetails"] as? [String: Any]

        var pubDate: String? = nil
        if let pub = renderer?["publishDate"] as? String, !pub.isEmpty {
            pubDate = String(pub.prefix(10))
        } else if let up = renderer?["uploadDate"] as? String, !up.isEmpty {
            pubDate = String(up.prefix(10))
        }

        var desc: String? = ""
        if let d = details?["shortDescription"] as? String {
            desc = d
        } else if let dObj = renderer?["description"] as? [String: Any],
                  let simple = dObj["simpleText"] as? String {
            desc = simple
        }

        var channel: String? = nil
        if let owner = renderer?["ownerChannelName"] as? String, !owner.isEmpty {
            channel = owner
        } else if let author = details?["author"] as? String, !author.isEmpty {
            channel = author
        }

        return (pubDate, desc, channel)
    }

    /// Fetches all available official music videos for an artist, merged with their page carousel and sorted newest-first by release year.
    private func recordCredits(in node: Any) {
        if let dict = node as? [String: Any] {
            if let item = dict["musicResponsiveListItemRenderer"] as? [String: Any] {
                let videoId = (item["playlistItemData"] as? [String: Any])?["videoId"] as? String
                let columns = item["flexColumns"] as? [[String: Any]] ?? []
                if let videoId, columns.indices.contains(1),
                   let renderer = columns[1]["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
                   let runs = (renderer["text"] as? [String: Any])?["runs"] as? [[String: Any]] {
                    let ids = runs.compactMap { run -> String? in
                        let nav = run["navigationEndpoint"] as? [String: Any]
                        let id = (nav?["browseEndpoint"] as? [String: Any])?["browseId"] as? String
                        return id?.hasPrefix("UC") == true ? id : nil
                    }
                    creditedArtistIDs[videoId, default: []].formUnion(ids)
                }
                return
            }
            dict.values.forEach { recordCredits(in: $0) }
        } else if let array = node as? [Any] {
            array.forEach { recordCredits(in: $0) }
        }
    }

    func fetchArtistAllVideos(artistName: String, browseId: String? = nil, seedVideos: [PlayableTrack], limit: Int = 60) async -> [PlayableTrack] {
        let a = artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty else { return seedVideos }

        let perQueryLimit = max(limit, 40)
        async let q1 = searchVideos(query: a, limit: perQueryLimit)
        async let q2 = searchVideos(query: "\(a) vevo", limit: perQueryLimit)
        async let q3 = searchVideos(query: "\(a) official video", limit: perQueryLimit)
        async let q4 = searchVideos(query: "\(a) short film", limit: 20)
        async let q5 = searchVideos(query: "\(a) behind the scenes", limit: 40)
        async let q6 = searchVideos(query: "\(a) visualizer", limit: 20)
        async let q7 = searchVideos(query: "\(a) making of", limit: 20)
        let (r1, r2, r3, r4, r5, r6, r7) = await (q1, q2, q3, q4, q5, q6, q7)

        let noiseWords = [
            "reaction", "unboxing", "tutorial", "karaoke", "instrumental cover",
            "piano cover", "guitar cover", "dance cover", "tiktok compilation",
            "edit audio", "sped up", "slowed", "nightcore", "8d audio", "fan made"
        ]
        let officialOnly = (r1 + r2 + r3 + r4 + r5 + r6 + r7).filter { v in
            // Con la página del artista identificada, el nombre no basta: el video debe
            // estar acreditado a esa misma página (sola o como feat).
            if let browseId, browseId.hasPrefix("UC") {
                guard creditedArtistIDs[v.msgID]?.contains(browseId) == true else { return false }
            } else {
                guard Self.isOfficialArtistMatch(videoArtist: v.artist, targetArtist: a) else { return false }
            }
            let tLow = Self.normalizeFilterText(v.title)
            if noiseWords.contains(where: { tLow.contains($0) }) { return false }
            return true
        }

        let cacheKey = Self.normalizeArtistKey(a)
        let cachedPrior = artistVideosCache[cacheKey] ?? []
        var seen = Set<String>()
        var combined: [PlayableTrack] = []
        for v in cachedPrior + seedVideos + officialOnly {
            if seen.insert(v.id).inserted {
                combined.append(v)
            }
        }
        let sorted = sortVideosByDate(combined)
        if !cacheKey.isEmpty && !sorted.isEmpty {
            artistVideosCache[cacheKey] = sorted
        }
        return sorted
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
        let unique = candidates.filter { seen.insert($0.browseId).inserted }
        let ranked = filterAndRankAlbums(unique, query: trimmed, strictRecommendation: false)
        return Array(ranked.prefix(limit))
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

        let allowAI = Self.queryExplicitlyRequestsAI(trimmed)
        artists = artists.filter { a in
            if allowAI || Self.directlyMatchesQuery(query: trimmed, title: a.name, artist: a.name) {
                return true
            }
            return !Self.isExplicitAIContent(title: a.name)
        }
        artists = Self.rankArtists(artists, query: trimmed)
        // Boost artists the user already listens to / follows without breaking exact matches
        let exactNorm = Self.normalizeFilterText(trimmed)
        artists = artists.enumerated().sorted { lhs, rhs in
            let lExact = Self.normalizeFilterText(lhs.element.name) == exactNorm ? 1000 : 0
            let rExact = Self.normalizeFilterText(rhs.element.name) == exactNorm ? 1000 : 0
            let ls = lExact + tasteScore(forArtist: lhs.element.name) + max(0, 20 - lhs.offset)
            let rs = rExact + tasteScore(forArtist: rhs.element.name) + max(0, 20 - rhs.offset)
            if ls != rs { return ls > rs }
            return lhs.offset < rhs.offset
        }.map(\.element)
        tracks = filterAndRankTracks(tracks, query: trimmed, strictRecommendation: false, verifiedArtists: artists)
        // Store verified artist mappings last so official artist pages always win
        for a in artists {
            if let bid = a.browseId, bid.hasPrefix("UC") {
                nameToBrowse[a.name] = bid
            }
        }
        recordArtistLinks(trackToArtist, byName: nameToBrowse, albumByTrack: albumToTrack)
        let continuation = songsJSON.flatMap { Self.extractContinuationToken(from: $0) }
        return YouTubeSearchResult(artists: artists, tracks: tracks, songsContinuation: continuation)
    }

    /// Loads the next page of official song results using YouTube Music's continuation token.
    func fetchMoreSearchSongs(continuation: String, query: String) async -> (tracks: [PlayableTrack], nextContinuation: String?) {
        let token = continuation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty,
              let json = try? await postWebRemix(
                  endpoint: "search",
                  body: ["continuation": token]
              ) else {
            return ([], nil)
        }
        var trackToArtist: [String: String] = [:]
        var nameToBrowse: [String: String] = [:]
        var albumToTrack: [String: String] = [:]
        let rawTracks = Self.extractTracks(
            from: json,
            artistByTrack: &trackToArtist,
            artistByName: &nameToBrowse,
            albumByTrack: &albumToTrack
        )
        recordArtistLinks(trackToArtist, byName: nameToBrowse, albumByTrack: albumToTrack)
        let clean = filterAndRankTracks(rawTracks, query: query, strictRecommendation: false)
        let nextToken = Self.extractContinuationToken(from: json)
        return (clean, nextToken)
    }

    nonisolated private static func extractContinuationToken(from obj: Any) -> String? {
        if let dict = obj as? [String: Any] {
            if let cont = dict["nextContinuationData"] as? [String: Any],
               let token = cont["continuation"] as? String, !token.isEmpty {
                return token
            }
            if let contItem = dict["continuationItemRenderer"] as? [String: Any],
               let ep = contItem["continuationEndpoint"] as? [String: Any],
               let cmd = ep["continuationCommand"] as? [String: Any],
               let token = cmd["token"] as? String, !token.isEmpty {
                return token
            }
            for v in dict.values {
                if let found = extractContinuationToken(from: v) {
                    return found
                }
            }
        } else if let arr = obj as? [Any] {
            for item in arr {
                if let found = extractContinuationToken(from: item) {
                    return found
                }
            }
        }
        return nil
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
                let rawShelves = Self.extractShelves(from: json, artistByTrack: &trackToArtist, artistByName: &nameToBrowse)
                homeShelves = rawShelves.compactMap { shelf in
                    let cleanTracks = shelf.tracks.filter {
                        !Self.isExplicitAIContent(title: $0.title, artist: $0.artist) &&
                        !Self.isSpamCompilation(title: $0.title, artist: $0.artist)
                    }
                    if cleanTracks.isEmpty { return nil }
                    return YouTubeShelf(
                        id: shelf.id,
                        title: shelf.title,
                        tracks: cleanTracks
                    )
                }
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
                async let fullVideosTask = fetchArtistFullVideos(endpoint: parsed.videosMore, artistName: page.name, artistID: bid)
                let (fullAlbums, fullSingles, fullVideos) = await (fullAlbumsTask, fullSinglesTask, fullVideosTask)
                let priorCached = cachedArtistPage(name: name, browseId: bid)
                var mergedAlbums = Self.sortAndDedupeCollections(page.albums + fullAlbums)
                var mergedSingles = Self.sortAndDedupeCollections(page.singlesAndEPs + fullSingles)
                if fullAlbums.isEmpty, let prior = priorCached, prior.albums.count > mergedAlbums.count {
                    mergedAlbums = Self.sortAndDedupeCollections(mergedAlbums + prior.albums)
                }
                if fullSingles.isEmpty, let prior = priorCached, prior.singlesAndEPs.count > mergedSingles.count {
                    mergedSingles = Self.sortAndDedupeCollections(mergedSingles + prior.singlesAndEPs)
                }
                var seenVidIDs = Set<String>()
                let mergedVideos = (page.videos + fullVideos).filter { seenVidIDs.insert($0.id).inserted }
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
                    videos: mergedVideos,
                    similarArtists: page.similarArtists
                )
                if !page.topSongs.isEmpty || !page.albums.isEmpty || !page.singlesAndEPs.isEmpty {
                    storeArtistPageCache(page, queriedName: name)
                    return cachedArtistPage(name: name, browseId: bid) ?? Self.sanitizedArtistPage(page)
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
    private var albumOfficialVideos: [String: [PlayableTrack]] = [:]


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

        albumOfficialVideos[browseId] = baseTracks
            .filter { videoTypes[$0.msgID] == "MUSIC_VIDEO_TYPE_OMV" }
            .map { t in
                let thumb = URL(string: "https://i.ytimg.com/vi/\(t.msgID)/hqdefault.jpg")
                return PlayableTrack(
                    id: t.id, code: t.code, rawPos: 0, msgID: t.msgID, title: t.title,
                    artist: t.artist, collectionTitle: "Video musical", year: nil,
                    duration: t.duration, coverURL: thumb, thumbURL: thumb, isExplicit: t.isExplicit
                )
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
            thumbURL: track.thumbURL,
            isExplicit: track.isExplicit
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
        limit: Int = 20,
        allowVideos: Bool = false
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
                "isAudioOnly": !allowVideos,
                "enablePersistentPlaylistPanel": true,
                "tunerSettingValue": "AUTOMIX_SETTING_NORMAL"
            ]
            if let root = try? await postWebRemix(endpoint: "next", body: body) {
                let parsed = Self.extractPlaylistPanelTracks(
                    from: root,
                    artistByTrack: &artistByTrack,
                    artistByName: &artistByName,
                    allowVideos: allowVideos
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
                    if !allowVideos && track.isMusicVideo { continue }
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
        artistByName: inout [String: String],
        allowVideos: Bool = false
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
                thumbURL: crispThumb,
                isExplicit: Self.hasExplicitBadge(in: ppv) ? true : nil
            )
        }

        func isVideoPanelRenderer(_ ppv: [String: Any]) -> Bool {
            let nav = ppv["navigationEndpoint"] as? [String: Any]
            let watch = nav?["watchEndpoint"] as? [String: Any]
            let supported = watch?["watchEndpointMusicSupportedConfigs"] as? [String: Any]
            let cfg = supported?["watchEndpointMusicConfig"] as? [String: Any]
            if let mType = cfg?["musicVideoType"] as? String {
                if mType == "MUSIC_VIDEO_TYPE_OMV" || mType == "MUSIC_VIDEO_TYPE_UGC" {
                    return true
                }
            }
            return false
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
                        if allowVideos || !isVideoPanelRenderer(ppv) {
                            chosen = ppv
                        }
                    }
                    if let chosen, let track = parsePanelRenderer(chosen), seen.insert(track.id).inserted {
                        if allowVideos || !track.isMusicVideo {
                            tracks.append(track)
                        }
                    }
                    return
                }
                if let ppv = dict["playlistPanelVideoRenderer"] as? [String: Any] {
                    if allowVideos || !isVideoPanelRenderer(ppv) {
                        if let track = parsePanelRenderer(ppv), seen.insert(track.id).inserted {
                            if allowVideos || !track.isMusicVideo {
                                tracks.append(track)
                            }
                        }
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

    private enum YTFallbackPlayerClient: String, CaseIterable, Hashable, Sendable {
        case visionOS = "VISIONOS"
        case ios = "IOS"
        case androidVR = "ANDROID_VR"
        case android = "ANDROID"
        case mweb = "MWEB"
    }

    private func isBotCheckMessage(_ message: String) -> Bool {
        let lower = message.lowercased()
        let markers = [
            "bot",
            "login_required",
            "sign in",
            "inicia sesión",
            "inicia sesion",
            "not a bot",
            "no eres un bot",
            "confirm you",
            "confirma que"
        ]
        return markers.contains { lower.contains($0) }
    }

    private func isClientHealthy(_ client: YTFallbackPlayerClient, now: Date = Date()) -> Bool {
        if let until = clientCooldowns[client] {
            if now < until {
                return false
            }
            clientCooldowns.removeValue(forKey: client)
        }
        return true
    }

    private func markClientCooldown(_ client: YTFallbackPlayerClient, seconds: TimeInterval) {
        clientCooldowns[client] = Date().addingTimeInterval(seconds)
        if lastSuccessfulClient == client {
            lastSuccessfulClient = nil
        }
    }

    private func orderedPlayerClients() -> [YTFallbackPlayerClient] {
        let now = Date()
        let baseOrder: [YTFallbackPlayerClient] = [.visionOS, .ios, .androidVR, .android, .mweb]
        var healthy: [YTFallbackPlayerClient] = []
        var cooled: [YTFallbackPlayerClient] = []
        for client in baseOrder {
            if isClientHealthy(client, now: now) {
                healthy.append(client)
            } else {
                cooled.append(client)
            }
        }
        // Prefer the most recently working healthy client so consecutive songs skip blocked clients.
        if let preferred = lastSuccessfulClient,
           let idx = healthy.firstIndex(of: preferred), idx > 0 {
            healthy.remove(at: idx)
            healthy.insert(preferred, at: 0)
        }
        return healthy + cooled
    }

    func invalidateStreamCache(for videoId: String) {
        streamCache.removeValue(forKey: videoId)
    }

    /// Marks the client that served the last stream for `videoId` as unhealthy so retries rotate immediately.
    func markStreamFailure(for videoId: String) {
        streamCache.removeValue(forKey: videoId)
        if let failedClient = streamClientByVideoID.removeValue(forKey: videoId) {
            markClientCooldown(failedClient, seconds: 120)
        }
    }

    func resolveStream(videoId: String) async throws -> ResolvedYouTubeStream {
        if let cached = streamCache[videoId], cached.isValid {
            if let d = cached.duration, d.isFinite, d > 0 {
                recordResolvedDuration(d, for: videoId)
            }
            return cached
        }

        // Coalesce concurrent requests for the same videoId to avoid triggering rate limits / bot checks.
        if let existingTask = inFlightStreams[videoId] {
            return try await existingTask.value
        }

        let task = Task<ResolvedYouTubeStream, Error> { @MainActor [weak self] in
            guard let self else { throw YouTubeMusicError.noAudioStream }
            return try await self.resolveStreamWithFallback(videoId: videoId)
        }
        inFlightStreams[videoId] = task
        defer { inFlightStreams.removeValue(forKey: videoId) }
        return try await task.value
    }

    private func resolveStreamWithFallback(videoId: String) async throws -> ResolvedYouTubeStream {
        var token = await visitor.current()
        var liveKey = await YouTubeConfigStore.shared.apiKey
        let clients = orderedPlayerClients()
        var didRefreshIdentity = false
        var lastError: Error = YouTubeMusicError.noAudioStream

        for (index, client) in clients.enumerated() {
            if Task.isCancelled { throw CancellationError() }
            if index > 0 {
                // Short jittered backoff between fallback hops to avoid hammering InnerTube.
                let baseNs: UInt64 = index == 1 ? 180_000_000 : 300_000_000
                let jitterNs = UInt64.random(in: 0...140_000_000)
                try? await Task.sleep(nanoseconds: baseNs + jitterNs)
                if Task.isCancelled { throw CancellationError() }
            }

            do {
                var resolved = try await requestStream(
                    for: client,
                    videoId: videoId,
                    apiKey: liveKey,
                    visitorData: token
                )
                resolved.clientName = client.rawValue

                if let length = resolved.contentLength, length > 1,
                   let tok = token, !(await visitor.isVetted(tok)) {
                    let status = await probeLastByte(url: resolved.url, length: length, userAgent: resolved.userAgent)
                    if status == 206 {
                        await visitor.markVetted(tok)
                    } else if status == 403 {
                        markClientCooldown(client, seconds: 120)
                        if !didRefreshIdentity {
                            didRefreshIdentity = true
                            await YouTubeConfigStore.shared.refreshIfNeeded(session: session, force: true)
                            liveKey = await YouTubeConfigStore.shared.apiKey
                            token = await visitor.replace(tok)
                        }
                        lastError = YouTubeMusicError.badResponse(403)
                        continue
                    }
                }

                clientCooldowns.removeValue(forKey: client)
                lastSuccessfulClient = client
                streamClientByVideoID[videoId] = client
                streamCache[videoId] = resolved
                return resolved
            } catch YouTubeMusicError.unplayable(let reason) {
                lastError = YouTubeMusicError.unplayable(reason)
                let botCheck = isBotCheckMessage(reason)
                if botCheck {
                    markClientCooldown(client, seconds: 300)
                    if !didRefreshIdentity {
                        didRefreshIdentity = true
                        await YouTubeConfigStore.shared.refreshIfNeeded(session: session, force: true)
                        liveKey = await YouTubeConfigStore.shared.apiKey
                        if let tok = token {
                            token = await visitor.replace(tok)
                        } else {
                            token = await visitor.current()
                        }
                    }
                } else {
                    markClientCooldown(client, seconds: 60)
                }
                continue
            } catch YouTubeMusicError.badResponse(let code) {
                lastError = YouTubeMusicError.badResponse(code)
                if code == 429 {
                    markClientCooldown(client, seconds: 300)
                } else if code == 403 {
                    markClientCooldown(client, seconds: 120)
                    if !didRefreshIdentity {
                        didRefreshIdentity = true
                        await YouTubeConfigStore.shared.refreshIfNeeded(session: session, force: true)
                        liveKey = await YouTubeConfigStore.shared.apiKey
                        if let tok = token {
                            token = await visitor.replace(tok)
                        }
                    }
                }
                continue
            } catch YouTubeMusicError.noAudioStream {
                lastError = YouTubeMusicError.noAudioStream
                continue
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlErr as URLError where urlErr.code == .timedOut || urlErr.code == .networkConnectionLost || urlErr.code == .cannotConnectToHost {
                lastError = urlErr
                continue
            } catch {
                lastError = error
                continue
            }
        }

        throw lastError
    }

    private func requestStream(
        for client: YTFallbackPlayerClient,
        videoId: String,
        apiKey: String,
        visitorData: String?
    ) async throws -> ResolvedYouTubeStream {
        switch client {
        case .visionOS:
            return try await requestVisionOSStream(videoId: videoId, visitorData: visitorData)
        case .ios:
            return try await requestIOSStream(videoId: videoId, apiKey: apiKey, visitorData: visitorData)
        case .androidVR:
            return try await requestFallbackClientStream(
                videoId: videoId,
                apiKey: apiKey,
                visitorData: visitorData,
                clientName: "ANDROID_VR",
                clientId: "28",
                clientVersion: "1.60.19",
                userAgent: "com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
                extraClientFields: [
                    "deviceMake": "Oculus",
                    "deviceModel": "Quest 3",
                    "androidSdkVersion": 32,
                    "osName": "Android",
                    "osVersion": "12L"
                ],
                origin: "https://www.youtube.com"
            )
        case .android:
            return try await requestFallbackClientStream(
                videoId: videoId,
                apiKey: apiKey,
                visitorData: visitorData,
                clientName: "ANDROID",
                clientId: "3",
                clientVersion: "20.10.38",
                userAgent: "com.google.android.youtube/20.10.38 (Linux; U; Android 14) gzip",
                extraClientFields: [
                    "androidSdkVersion": 34,
                    "osName": "Android",
                    "osVersion": "14"
                ],
                origin: "https://www.youtube.com"
            )
        case .mweb:
            return try await requestFallbackClientStream(
                videoId: videoId,
                apiKey: apiKey,
                visitorData: visitorData,
                clientName: "MWEB",
                clientId: "2",
                clientVersion: "2.20250312.01.00",
                userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1",
                extraClientFields: [:],
                origin: "https://m.youtube.com"
            )
        }
    }

    private func requestFallbackClientStream(
        videoId: String,
        apiKey: String,
        visitorData: String?,
        clientName: String,
        clientId: String,
        clientVersion: String,
        userAgent: String,
        extraClientFields: [String: Any],
        origin: String
    ) async throws -> ResolvedYouTubeStream {
        guard let url = URL(string: "https://youtubei.googleapis.com/youtubei/v1/player?key=\(apiKey)&prettyPrint=false") else {
            throw YouTubeMusicError.invalidURL
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(origin, forHTTPHeaderField: "Origin")
        req.setValue("2", forHTTPHeaderField: "X-Goog-Api-Format-Version")
        req.setValue(clientId, forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue(clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        if let visitorData, !visitorData.isEmpty {
            req.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id")
        }

        var client: [String: Any] = [
            "clientName": clientName,
            "clientVersion": clientVersion,
            "hl": "es",
            "gl": "US"
        ]
        for (k, v) in extraClientFields { client[k] = v }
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
            return ((a["bitrate"] as? Int) ?? 0) > ((b["bitrate"] as? Int) ?? 0)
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
        var muxedVideoURL: URL? = Self.pickMuxedVideoURL(from: streamingData)
        let bestVideoOnlyURL: URL? = Self.pickVideoOnlyURL(from: streamingData, quality: .p1080)
        var videoOnlyURL: URL? = nil
        var videoResolutionNote = "\(clientName)-fallback: "
        if muxedVideoURL != nil {
            videoResolutionNote += "muxedMP4"
        } else if let hlsRaw = streamingData["hlsManifestUrl"] as? String,
                  let hlsURL = URL(string: hlsRaw) {
            muxedVideoURL = hlsURL
            videoResolutionNote += "hlsManifest"
        } else {
            videoOnlyURL = Self.pickVideoOnlyURL(from: streamingData)
            if videoOnlyURL != nil {
                videoResolutionNote += "videoOnlyAVC1"
            } else {
                videoResolutionNote += "noCompatibleVideo (adaptive=\(adaptive.count))"
            }
        }

        return ResolvedYouTubeStream(
            videoId: videoId,
            url: streamURL,
            userAgent: userAgent,
            mimeType: (chosen["mimeType"] as? String) ?? "audio/mp4",
            itag: (chosen["itag"] as? Int) ?? 140,
            contentLength: contentLength,
            duration: resolvedDuration,
            expiresAt: Date().addingTimeInterval(max(600, expiresIn)),
            muxedVideoURL: muxedVideoURL,
            muxedVideoUserAgent: (muxedVideoURL != nil || videoOnlyURL != nil || bestVideoOnlyURL != nil) ? userAgent : nil,
            videoOnlyURL: videoOnlyURL,
            bestVideoOnlyURL: bestVideoOnlyURL,
            videoResolutionNote: videoResolutionNote,
            clientName: clientName
        )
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

        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await session.data(for: req)
        } catch let err as URLError where err.code == .timedOut || err.code == .networkConnectionLost || err.code == .cannotConnectToHost {
            try? await Task.sleep(nanoseconds: 350_000_000)
            (data, resp) = try await session.data(for: req)
        }
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw YouTubeMusicError.badResponse(http.statusCode)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return json
    }


    private static func pickMuxedVideoURL(from streamingData: [String: Any], quality: VideoQualityOption = .current) -> URL? {
        let muxedFormats = (streamingData["formats"] as? [[String: Any]]) ?? []
        let preferLow = (quality == .p360)
        return muxedFormats
            .filter { fmt in
                guard let mime = (fmt["mimeType"] as? String)?.lowercased(),
                      let raw = fmt["url"] as? String, !raw.isEmpty else { return false }
                return mime.hasPrefix("video/mp4")
            }
            .sorted { a, b in
                let ia = (a["itag"] as? Int) ?? 0
                let ib = (b["itag"] as? Int) ?? 0
                if preferLow {
                    if ia == 18 && ib != 18 { return true }
                    if ib == 18 && ia != 18 { return false }
                    if ia == 22 && ib != 22 { return true }
                    if ib == 22 && ia != 22 { return false }
                } else {
                    if ia == 22 && ib != 22 { return true }
                    if ib == 22 && ia != 22 { return false }
                    if ia == 18 && ib != 18 { return true }
                    if ib == 18 && ia != 18 { return false }
                }
                return ((a["bitrate"] as? Int) ?? 0) > ((b["bitrate"] as? Int) ?? 0)
            }
            .first
            .flatMap { ($0["url"] as? String).flatMap(URL.init(string:)) }
    }

    private static func pickVideoOnlyURL(from streamingData: [String: Any], quality: VideoQualityOption = .current) -> URL? {
        let adaptive = (streamingData["adaptiveFormats"] as? [[String: Any]]) ?? []
        let mp4Video = adaptive.filter { fmt in
            guard let mime = (fmt["mimeType"] as? String)?.lowercased(),
                  let raw = fmt["url"] as? String, !raw.isEmpty else { return false }
            return mime.hasPrefix("video/mp4") && mime.contains("avc1")
        }
        let rank: [Int: Int]
        switch quality {
        case .auto, .p1080:
            rank = [
                137: 0, // 1080p H.264 (max sharpness)
                299: 1, // 1080p60 H.264
                136: 2, // 720p H.264 fallback
                298: 3, // 720p60 H.264 fallback
                135: 4, // 480p H.264
                134: 5  // 360p H.264
            ]
        case .p720:
            rank = [
                136: 0, // 720p H.264
                298: 1, // 720p60 H.264
                135: 2, // 480p H.264
                134: 3, // 360p H.264
                137: 4, // 1080p H.264
                299: 5  // 1080p60 H.264
            ]
        case .p360:
            rank = [
                134: 0, // 360p H.264
                135: 1, // 480p H.264
                136: 2, // 720p H.264
                298: 3, // 720p60 H.264
                137: 4, // 1080p H.264
                299: 5  // 1080p60 H.264
            ]
        }
        return mp4Video
            .sorted { a, b in
                let ia = (a["itag"] as? Int) ?? 0
                let ib = (b["itag"] as? Int) ?? 0
                let ra = rank[ia] ?? 99
                let rb = rank[ib] ?? 99
                if ra != rb { return ra < rb }
                return ((a["bitrate"] as? Int) ?? 0) > ((b["bitrate"] as? Int) ?? 0)
            }
            .first
            .flatMap { ($0["url"] as? String).flatMap(URL.init(string:)) }
    }

    /// Fallback player request using the iOS client to obtain an HLS, muxed MP4, or adaptive H.264 video stream when VISIONOS omits video formats.
    private func fetchIOSVideoStreamURL(videoId: String, apiKey: String, visitorData: String?) async -> (url: URL?, userAgent: String, isMuxed: Bool, note: String) {
        let iosVersion = "20.10.3"
        let iosUA = "com.google.ios.youtube/\(iosVersion) (iPhone17,2; U; CPU iOS 18_3_2 like Mac OS X;)"
        guard let url = URL(string: "https://youtubei.googleapis.com/youtubei/v1/player?key=\(apiKey)&prettyPrint=false") else {
            return (nil, iosUA, false, "IOS: invalidURL")
        }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(iosUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        req.setValue("2", forHTTPHeaderField: "X-Goog-Api-Format-Version")
        req.setValue("5", forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue(iosVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        if let visitorData, !visitorData.isEmpty {
            req.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id")
        }
        var client: [String: Any] = [
            "clientName": "IOS",
            "clientVersion": iosVersion,
            "deviceMake": "Apple",
            "deviceModel": "iPhone17,2",
            "osName": "iPhone",
            "osVersion": "18.3.2.22D82",
            "hl": "es",
            "gl": "US"
        ]
        if let visitorData, !visitorData.isEmpty { client["visitorData"] = visitorData }
        let body: [String: Any] = [
            "context": ["client": client],
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await session.data(for: req)
        } catch {
            return (nil, iosUA, false, "IOS: networkError=\(error.localizedDescription)")
        }
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            return (nil, iosUA, false, "IOS: HTTP \(http.statusCode)")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, iosUA, false, "IOS: invalidJSON")
        }
        if let playability = json["playabilityStatus"] as? [String: Any],
           let status = playability["status"] as? String,
           status != "OK" {
            let reason = (playability["reason"] as? String) ?? ""
            return (nil, iosUA, false, "IOS: playability=\(status) \(reason)")
        }
        guard let sData = json["streamingData"] as? [String: Any] else {
            return (nil, iosUA, false, "IOS: noStreamingData")
        }
        if let muxed = Self.pickMuxedVideoURL(from: sData) {
            return (muxed, iosUA, true, "IOS: muxedMP4")
        }
        if let hlsRaw = sData["hlsManifestUrl"] as? String, let hlsURL = URL(string: hlsRaw) {
            return (hlsURL, iosUA, true, "IOS: hlsManifest")
        }
        if let videoOnly = Self.pickVideoOnlyURL(from: sData) {
            return (videoOnly, iosUA, false, "IOS: videoOnlyAVC1")
        }
        let fmtCount = ((sData["formats"] as? [[String: Any]]) ?? []).count
        let adaptiveCount = ((sData["adaptiveFormats"] as? [[String: Any]]) ?? []).count
        return (nil, iosUA, false, "IOS: noCompatibleVideo (formats=\(fmtCount), adaptive=\(adaptiveCount))")
    }

    /// Full player request using the iOS client (audio AAC + muxed/HLS/adaptive H.264 video).
    /// Used automatically when VISIONOS returns LOGIN_REQUIRED, UNPLAYABLE, or empty streamingData.
    private func requestIOSStream(videoId: String, apiKey: String, visitorData: String?) async throws -> ResolvedYouTubeStream {
        guard let url = URL(string: "https://youtubei.googleapis.com/youtubei/v1/player?key=\(apiKey)&prettyPrint=false") else {
            throw YouTubeMusicError.invalidURL
        }
        let iosVersion = "20.10.3"
        let iosUA = "com.google.ios.youtube/\(iosVersion) (iPhone17,2; U; CPU iOS 18_3_2 like Mac OS X;)"
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(iosUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        req.setValue("2", forHTTPHeaderField: "X-Goog-Api-Format-Version")
        req.setValue("5", forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue(iosVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        if let visitorData, !visitorData.isEmpty {
            req.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id")
        }
        var client: [String: Any] = [
            "clientName": "IOS",
            "clientVersion": iosVersion,
            "deviceMake": "Apple",
            "deviceModel": "iPhone17,2",
            "osName": "iPhone",
            "osVersion": "18.3.2.22D82",
            "hl": "es",
            "gl": "US"
        ]
        if let visitorData, !visitorData.isEmpty { client["visitorData"] = visitorData }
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
            return ((a["bitrate"] as? Int) ?? 0) > ((b["bitrate"] as? Int) ?? 0)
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
        var muxedVideoURL: URL? = Self.pickMuxedVideoURL(from: streamingData)
        let bestVideoOnlyURL: URL? = Self.pickVideoOnlyURL(from: streamingData, quality: .p1080)
        var videoOnlyURL: URL? = nil
        var videoResolutionNote: String = "IOS-full: "
        if muxedVideoURL != nil {
            videoResolutionNote += "muxedMP4"
        } else if let hlsRaw = streamingData["hlsManifestUrl"] as? String,
                  let hlsURL = URL(string: hlsRaw) {
            muxedVideoURL = hlsURL
            videoResolutionNote += "hlsManifest"
        } else {
            videoOnlyURL = Self.pickVideoOnlyURL(from: streamingData)
            if videoOnlyURL != nil {
                videoResolutionNote += "videoOnlyAVC1"
            } else {
                videoResolutionNote += "noCompatibleVideo (adaptive=\(adaptive.count))"
            }
        }

        return ResolvedYouTubeStream(
            videoId: videoId,
            url: streamURL,
            userAgent: iosUA,
            mimeType: (chosen["mimeType"] as? String) ?? "audio/mp4",
            itag: (chosen["itag"] as? Int) ?? 140,
            contentLength: contentLength,
            duration: resolvedDuration,
            expiresAt: Date().addingTimeInterval(max(600, expiresIn)),
            muxedVideoURL: muxedVideoURL,
            muxedVideoUserAgent: (muxedVideoURL != nil || videoOnlyURL != nil || bestVideoOnlyURL != nil) ? iosUA : nil,
            videoOnlyURL: videoOnlyURL,
            bestVideoOnlyURL: bestVideoOnlyURL,
            videoResolutionNote: videoResolutionNote
        )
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
        var muxedVideoURL: URL? = Self.pickMuxedVideoURL(from: streamingData)
        let bestVideoOnlyURL: URL? = Self.pickVideoOnlyURL(from: streamingData, quality: .p1080)
        var muxedVideoUserAgent: String? = (muxedVideoURL != nil || bestVideoOnlyURL != nil) ? liveUA : nil
        var videoOnlyURL: URL? = nil
        var videoResolutionNote: String? = muxedVideoURL != nil ? "\(liveClientName): muxedMP4" : nil
        if muxedVideoURL == nil,
           let hlsRaw = streamingData["hlsManifestUrl"] as? String,
           let hlsURL = URL(string: hlsRaw) {
            muxedVideoURL = hlsURL
            muxedVideoUserAgent = liveUA
            videoResolutionNote = "\(liveClientName): hlsManifest"
        }
        if muxedVideoURL == nil {
            videoOnlyURL = Self.pickVideoOnlyURL(from: streamingData)
            if videoOnlyURL != nil {
                muxedVideoUserAgent = liveUA
                videoResolutionNote = "\(liveClientName): videoOnlyAVC1"
            }
        }
        if muxedVideoURL == nil && videoOnlyURL == nil {
            let vFormatsCount = ((streamingData["formats"] as? [[String: Any]]) ?? []).count
            let vHasHLS = (streamingData["hlsManifestUrl"] as? String) != nil
            let vCipherOnly = adaptive.filter { fmt in
                guard let mime = (fmt["mimeType"] as? String)?.lowercased(),
                      mime.hasPrefix("video/") else { return false }
                return (fmt["url"] as? String)?.isEmpty != false && (fmt["signatureCipher"] != nil || fmt["cipher"] != nil)
            }.count
            let iosStream = await fetchIOSVideoStreamURL(videoId: videoId, apiKey: liveKey, visitorData: visitorData)
            if let iosURL = iosStream.url {
                if iosStream.isMuxed {
                    muxedVideoURL = iosURL
                } else {
                    videoOnlyURL = iosURL
                }
                muxedVideoUserAgent = iosStream.userAgent
                videoResolutionNote = iosStream.note
            } else {
                videoResolutionNote = "\(liveClientName): formats=\(vFormatsCount), hls=\(vHasHLS), cipherOnlyVideo=\(vCipherOnly) | \(iosStream.note)"
            }
        }

        return ResolvedYouTubeStream(
            videoId: videoId,
            url: streamURL,
            userAgent: liveUA,
            mimeType: (chosen["mimeType"] as? String) ?? "audio/mp4",
            itag: (chosen["itag"] as? Int) ?? 140,
            contentLength: contentLength,
            duration: resolvedDuration,
            expiresAt: Date().addingTimeInterval(max(600, expiresIn)),
            muxedVideoURL: muxedVideoURL,
            muxedVideoUserAgent: muxedVideoUserAgent,
            videoOnlyURL: videoOnlyURL,
            bestVideoOnlyURL: bestVideoOnlyURL,
            videoResolutionNote: videoResolutionNote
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
        var json = try? await postWebRemix(endpoint: "browse", body: body)
        if json == nil {
            try? await Task.sleep(nanoseconds: 350_000_000)
            json = try? await postWebRemix(endpoint: "browse", body: body)
        }
        guard let json else {
            return []
        }
        var items: [YouTubeCollectionItem] = []
        Self.collectCollectionTwoRowItems(in: json, into: &items)
        // La cuadrícula viene por páginas: sin seguirlas faltan álbumes en discografías largas.
        var continuation = Self.extractContinuationToken(from: json)
        var seenTokens = Set<String>()
        var pages = 1
        while pages < 6, let token = continuation, seenTokens.insert(token).inserted {
            guard let next = try? await postWebRemix(endpoint: "browse", body: ["continuation": token]) else { break }
            let before = items.count
            Self.collectCollectionTwoRowItems(in: next, into: &items)
            if items.count == before { break }
            continuation = Self.extractContinuationToken(from: next)
            pages += 1
        }
        return items
    }

    private func fetchArtistFullVideos(endpoint: CollectionBrowseEndpoint?, artistName: String, artistID: String) async -> [PlayableTrack] {
        guard let endpoint, !endpoint.browseId.isEmpty else { return [] }
        var body: [String: Any] = ["browseId": endpoint.browseId]
        if let params = endpoint.params, !params.isEmpty {
            body["params"] = params
        }
        guard let json = try? await postWebRemix(endpoint: "browse", body: body) else {
            return []
        }
        var trackToArtist: [String: String] = [:]
        var nameToBrowse: [String: String] = [:]
        var albumToTrack: [String: String] = [:]
        var raw = Self.extractTracks(
            from: json,
            artistByTrack: &trackToArtist,
            artistByName: &nameToBrowse,
            albumByTrack: &albumToTrack
        )
        recordCredits(in: json)
        var continuation = Self.extractContinuationToken(from: json)
        var seenTokens = Set<String>()
        var pagesFetched = 1
        while pagesFetched < 4, let token = continuation, !token.isEmpty, seenTokens.insert(token).inserted {
            guard let nextJSON = try? await postWebRemix(
                endpoint: "browse",
                body: ["continuation": token]
            ) else { break }
            let nextRaw = Self.extractTracks(
                from: nextJSON,
                artistByTrack: &trackToArtist,
                artistByName: &nameToBrowse,
                albumByTrack: &albumToTrack
            )
            if nextRaw.isEmpty { break }
            recordCredits(in: nextJSON)
            raw.append(contentsOf: nextRaw)
            continuation = Self.extractContinuationToken(from: nextJSON)
            pagesFetched += 1
        }
        recordArtistLinks(trackToArtist, byName: nameToBrowse, albumByTrack: albumToTrack)
        var seen = Set<String>()
        return raw.compactMap { v in
            guard seen.insert(v.id).inserted else { return nil }
            // Las páginas siguientes pueden traer "sugerencias" de otros canales.
            let credits = creditedArtistIDs[v.msgID] ?? []
            guard credits.contains(artistID)
                || (credits.isEmpty && Self.isOfficialArtistMatch(videoArtist: v.artist, targetArtist: artistName)) else { return nil }
            let resolvedArtist = (v.artist == "YouTube Music" || v.artist.isEmpty) ? artistName : v.artist
            return PlayableTrack(
                id: v.id, code: v.code, rawPos: v.rawPos, msgID: v.msgID,
                title: v.title, artist: resolvedArtist, collectionTitle: "Video musical",
                year: v.year, duration: v.duration, coverURL: v.coverURL,
                thumbURL: v.thumbURL, isExplicit: v.isExplicit
            )
        }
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
        let folded = item.title
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // \p{L} conserva cualquier alfabeto; si el título es solo símbolos ("+", "÷") se usa tal cual.
        let clean = folded
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let year = extractCollectionYear(item.subtitle) ?? 0
        return "\(clean.isEmpty ? folded : clean)::\(year)"
    }

    private static func sortAndDedupeCollections(_ items: [YouTubeCollectionItem]) -> [YouTubeCollectionItem] {
        var seenBrowseIDs = Set<String>()
        var indexByKey: [String: Int] = [:]
        var unique: [YouTubeCollectionItem] = []
        for item in items {
            guard seenBrowseIDs.insert(item.browseId).inserted else { continue }
            let key = normalizedCollectionKey(item)
            if let i = indexByKey[key] {
                // Entre la versión limpia y la explícita se queda la explícita.
                if item.isExplicit == true && unique[i].isExplicit != true { unique[i] = item }
                continue
            }
            indexByKey[key] = unique.count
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
    ) -> (page: YouTubeArtistPage, albumsMore: CollectionBrowseEndpoint?, singlesMore: CollectionBrowseEndpoint?, videosMore: CollectionBrowseEndpoint?) {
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
        var videosMore: CollectionBrowseEndpoint?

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
                                artist: track.artist == "YouTube Music" ? name : Self.cleanTopicSuffix(track.artist),
                                collectionTitle: track.collectionTitle,
                                year: track.year,
                                duration: track.duration,
                                coverURL: track.coverURL,
                                thumbURL: track.thumbURL,
                                isExplicit: track.isExplicit
                            )
                            topSongs.append(fixed)
                        }
                    }
                } else if let carousel = sec["musicCarouselShelfRenderer"] as? [String: Any] {
                    let header = carousel["header"] as? [String: Any]
                    let basic = header?["musicCarouselShelfBasicHeaderRenderer"] as? [String: Any]
                    let title = (textFromRuns(basic?["title"]) ?? "").folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                    let items = carousel["contents"] as? [Any] ?? []

                    if title.contains("album") {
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
                        if videosMore == nil {
                            videosMore = extractMoreBrowseEndpoint(from: basic)
                        }
                        for entry in items {
                            if let vid = parseTwoRowItem(entry, artistByTrack: &artistByTrack, artistByName: &artistByName), seenVideos.insert(vid.id).inserted {
                                let resolvedArtist = (vid.artist == "YouTube Music" || vid.artist.isEmpty) ? name : Self.cleanTopicSuffix(vid.artist)
                                let tagged = PlayableTrack(
                                    id: vid.id, code: vid.code, rawPos: vid.rawPos, msgID: vid.msgID,
                                    title: vid.title, artist: resolvedArtist, collectionTitle: "Video musical",
                                    year: vid.year, duration: vid.duration, coverURL: vid.coverURL,
                                    thumbURL: vid.thumbURL, isExplicit: vid.isExplicit
                                )
                                videos.append(tagged)
                            }
                        }
                    } else if title.contains("tambien") || title.contains("similar") || title.contains("fan") || title.contains("oyente") || title.contains("gusta") || title.contains("related") || title.contains("parecid") {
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
        let sortedVideos = videos.sorted { (Int($0.year ?? "") ?? 0) > (Int($1.year ?? "") ?? 0) }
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
            videos: sortedVideos,
            similarArtists: similarArtists
        )
        return (page: page, albumsMore: albumsMore, singlesMore: singlesMore, videosMore: videosMore)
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
                        if let rText = run["text"] as? String, !rText.isEmpty, !isGenericLabel(rText) {
                            album = rText
                        }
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
                if parts.count >= 2, !parts[1].isEmpty, isGenericLabel(album) { album = parts[1] }
            }
        }

        // Some YouTube Music list layouts place the album link in cols[2] or later flex columns
        if cols.count > 2 {
            for col in cols.dropFirst(2) {
                let renderer = col["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any]
                let textDict = renderer?["text"] as? [String: Any]
                let runs = textDict?["runs"] as? [[String: Any]] ?? []
                for run in runs {
                    if let nav = run["navigationEndpoint"] as? [String: Any],
                       let browse = nav["browseEndpoint"] as? [String: Any],
                       let bid = browse["browseId"] as? String,
                       bid.hasPrefix("MPREb_") || bid.hasPrefix("OLAK5uy_") {
                        albumByTrack["yt_\(vid)"] = bid
                        if let rText = run["text"] as? String, !rText.isEmpty, !isGenericLabel(rText) {
                            album = rText
                        }
                    }
                }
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
        let extractedYear = parts.first(where: { $0.range(of: #"^(?:19|20)\d{2}$"#, options: .regularExpression) != nil })
        return PlayableTrack(
            id: "yt_\(vid)",
            code: "yt",
            rawPos: 0,
            msgID: vid,
            title: title,
            artist: artist,
            collectionTitle: "YouTube Music",
            year: extractedYear,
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
                        results.append(YouTubeCollectionItem(id: bid, title: title, subtitle: subtitle, browseId: bid, coverURL: cover, isExplicit: hasExplicitBadge(in: item) ? true : nil))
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


// MARK: - Direct On-Device YouTube Downloader (Zero Render / Zero Cloudflare Bandwidth)

struct DownloadedTrackRecord: Codable, Identifiable, Hashable {
    let id: String
    let track: PlayableTrack
    let fileName: String
    let coverFileName: String?
    let fileSizeBytes: Int64
    let downloadedAt: Date
    let playlistTitle: String?

    var albumGroupKey: String {
        let col = track.collectionTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !col.isEmpty && col != "video musical" && col != "single" && col != "canción" {
            return "\(artist)|\(col)"
        }
        return "\(artist)|\(track.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }
}

@MainActor
final class YouTubeDirectDownloader: NSObject, ObservableObject, UIDocumentPickerDelegate {
    static let shared = YouTubeDirectDownloader()

    private let folderBookmarkKey = "bm.yt.downloadFolderBookmark.v1"
    private let folderNameKey = "bm.yt.downloadFolderName.v1"
    private let useAppFolderKey = "bm.yt.useAppDownloadsFolder.v1"
    private let downloadLyricsEnabledKey = "bm.yt.downloadLyricsEnabled.v1"

    @Published private(set) var savedFolderName: String?
    @Published var downloadLyricsEnabled: Bool = {
        let key = "bm.yt.downloadLyricsEnabled.v1"
        if UserDefaults.standard.object(forKey: key) == nil { return true }
        return UserDefaults.standard.bool(forKey: key)
    }() {
        didSet {
            UserDefaults.standard.set(downloadLyricsEnabled, forKey: downloadLyricsEnabledKey)
        }
    }
    @Published private(set) var activeTrackIDs: Set<String> = []
    @Published private(set) var downloadProgress: [String: Double] = [:]
    @Published private(set) var downloadedTracks: [DownloadedTrackRecord] = []

    func progress(for key: String) -> Double? {
        guard activeTrackIDs.contains(key) else { return nil }
        return downloadProgress[key] ?? 0.05
    }

    private var onFolderPicked: ((URL?) -> Void)?
    private var albumDownloadTasks: [String: Task<Void, Never>] = [:]

    var appDownloadsFolderURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("Babydoll Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var indexFileURL: URL {
        appDownloadsFolderURL.appendingPathComponent(".index.json")
    }

    private var coversFolderURL: URL {
        let dir = appDownloadsFolderURL.appendingPathComponent(".covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var formattedTotalSize: String {
        let total = downloadedTracks.reduce(Int64(0)) { $0 + $1.fileSizeBytes }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }

    func downloadedTracks(for mode: AppSourceMode) -> [DownloadedTrackRecord] {
        switch mode {
        case .youtube:
            return downloadedTracks.filter { $0.track.code == "yt" }
        case .babydoll:
            return downloadedTracks.filter { $0.track.code != "yt" }
        }
    }

    func formattedTotalSize(for mode: AppSourceMode) -> String {
        let total = downloadedTracks(for: mode).reduce(Int64(0)) { $0 + $1.fileSizeBytes }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }

    private override init() {
        super.init()
        if UserDefaults.standard.bool(forKey: useAppFolderKey) {
            savedFolderName = "En mi iPhone (Babydoll Downloads)"
        } else {
            savedFolderName = UserDefaults.standard.string(forKey: folderNameKey)
        }
        loadDownloadedIndex()
    }

    func isDownloaded(_ trackID: String) -> Bool {
        localFileURL(for: trackID) != nil
    }

    func localFileURL(for trackID: String) -> URL? {
        guard let rec = downloadedTracks.first(where: { $0.id == trackID }) else { return nil }
        let url = appDownloadsFolderURL.appendingPathComponent(rec.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func localCoverURL(for trackID: String) -> URL? {
        guard let rec = downloadedTracks.first(where: { $0.id == trackID }),
              let coverName = rec.coverFileName else { return nil }
        let url = coversFolderURL.appendingPathComponent(coverName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func removeExternalFileIfPresent(named fileName: String) {
        guard let folderURL = resolveSavedFolderURL() else { return }
        let accessed = folderURL.startAccessingSecurityScopedResource()
        defer { if accessed { folderURL.stopAccessingSecurityScopedResource() } }
        let target = folderURL.appendingPathComponent(fileName)
        let coordinator = NSFileCoordinator()
        var coordError: NSError?
        coordinator.coordinate(writingItemAt: target, options: .forDeleting, error: &coordError) { url in
            if FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    func deleteDownload(trackID: String) {
        deleteDownloads(trackIDs: [trackID])
    }

    func deleteDownloads(trackIDs: [String]) {
        let idSet = Set(trackIDs)
        guard !idSet.isEmpty else { return }
        let fm = FileManager.default
        let targets = downloadedTracks.filter { idSet.contains($0.id) }
        let remaining = downloadedTracks.filter { !idSet.contains($0.id) }
        let stillUsedFiles = Set(remaining.map { $0.fileName.lowercased() })
        let stillUsedCovers = Set(remaining.compactMap { $0.coverFileName?.lowercased() })

        for rec in targets {
            if !stillUsedFiles.contains(rec.fileName.lowercased()) {
                let fileURL = appDownloadsFolderURL.appendingPathComponent(rec.fileName)
                try? fm.removeItem(at: fileURL)
                removeExternalFileIfPresent(named: rec.fileName)
            }
            if let coverName = rec.coverFileName, !stillUsedCovers.contains(coverName.lowercased()) {
                let coverURL = coversFolderURL.appendingPathComponent(coverName)
                try? fm.removeItem(at: coverURL)
            }
            LyricsService.shared.deleteOfflineLyrics(for: rec.id)
        }
        downloadedTracks = remaining
        saveDownloadedIndex()
    }

    func deleteAllDownloads(for mode: AppSourceMode? = nil) {
        let ids: [String]
        if let mode {
            ids = downloadedTracks(for: mode).map(\.id)
        } else {
            ids = downloadedTracks.map(\.id)
        }
        deleteDownloads(trackIDs: ids)
    }

    func downloadBabydollTrack(_ track: PlayableTrack, playlistTitle: String? = nil) {
        guard track.code != "yt", let remoteURL = track.downloadURL ?? track.streamURL else { return }
        guard !activeTrackIDs.contains(track.id) else { return }
        ensureFolderThenRun { [weak self] in
            self?.performBabydollTrackDownload(track: track, remoteURL: remoteURL, playlistTitle: playlistTitle)
        }
    }

    private func performBabydollTrackDownload(track: PlayableTrack, remoteURL: URL, playlistTitle: String?) {
        guard !activeTrackIDs.contains(track.id) else { return }
        activeTrackIDs.insert(track.id)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        Task {
            defer { activeTrackIDs.remove(track.id); downloadProgress.removeValue(forKey: track.id) }
            do {
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("BabydollDownloads", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let baseName = sanitizeFilename("\(track.artist) - \(track.title)")
                let ext = remoteURL.pathExtension.isEmpty ? "m4a" : remoteURL.pathExtension.lowercased()
                let rawTemp = dir.appendingPathComponent("\(UUID().uuidString).\(ext)")
                let finalURL = dir.appendingPathComponent("\(baseName).\(ext)")
                defer { try? FileManager.default.removeItem(at: rawTemp) }

                let (data, resp) = try await URLSession.shared.data(from: remoteURL)
                if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw makeDownloadError("HTTP \(http.statusCode) al descargar la canción.")
                }
                try data.write(to: rawTemp, options: .atomic)

                let metadata = await buildMetadataItems(for: track)
                let fileType: AVFileType = (ext == "mp4") ? .mp4 : .m4a
                let outURL: URL
                if ext == "m4a" || ext == "mp4" {
                    outURL = await embedMetadata(into: rawTemp, fileType: fileType, metadata: metadata, outputURL: finalURL)
                } else {
                    if FileManager.default.fileExists(atPath: finalURL.path) {
                        try? FileManager.default.removeItem(at: finalURL)
                    }
                    try FileManager.default.moveItem(at: rawTemp, to: finalURL)
                    outURL = finalURL
                }

                let savedFileName = try persistCopyAndRecord(track: track, tempURL: outURL, playlistTitle: playlistTitle)

                if let folderURL = resolveSavedFolderURL() {
                    if let savedName = try? saveToSecurityScopedFolder(fileURL: outURL, folderURL: folderURL, preferredFileName: savedFileName) {
                        try? FileManager.default.removeItem(at: outURL)
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        presentInfoAlert(
                            title: "Descarga completa",
                            message: "Se guardó \(savedName) en \(savedFolderName ?? folderURL.lastPathComponent) y en Biblioteca › Descargas."
                        )
                        return
                    }
                }
                try? FileManager.default.removeItem(at: outURL)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                presentInfoAlert(
                    title: "Descarga completa",
                    message: "Se guardó \(savedFileName) en Biblioteca › Descargas."
                )
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                presentErrorAlert(message: error.localizedDescription)
            }
        }
    }

    private func loadDownloadedIndex() {
        guard let data = try? Data(contentsOf: indexFileURL),
              let items = try? JSONDecoder().decode([DownloadedTrackRecord].self, from: data) else {
            downloadedTracks = []
            return
        }
        let fm = FileManager.default
        downloadedTracks = items.filter {
            fm.fileExists(atPath: appDownloadsFolderURL.appendingPathComponent($0.fileName).path)
        }
    }

    private func saveDownloadedIndex() {
        if let data = try? JSONEncoder().encode(downloadedTracks) {
            try? data.write(to: indexFileURL, options: .atomic)
        }
    }

    private func cacheCoverLocally(for track: PlayableTrack) async -> String? {
        guard let artURL = track.coverURL ?? track.thumbURL else { return nil }
        var req = URLRequest(url: artURL, timeoutInterval: 15)
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (rawData, _) = try? await URLSession.shared.data(for: req),
              let img = UIImage(data: rawData),
              let jpegData = img.jpegData(compressionQuality: 0.88) else {
            return nil
        }
        let safeID = sanitizeFilename(track.id)
        let coverName = "\(safeID).jpg"
        let dest = coversFolderURL.appendingPathComponent(coverName)
        do {
            try jpegData.write(to: dest, options: .atomic)
            return coverName
        } catch {
            return nil
        }
    }

    private func shortIDHash(_ id: String) -> String {
        let digest = SHA256.hash(data: Data(id.utf8))
        return digest.prefix(3).map { String(format: "%02x", $0) }.joined()
    }

    private func uniqueDownloadFileName(for track: PlayableTrack, proposedFileName: String) -> String {
        // Si ya existe un registro para el mismo track.id, reutiliza su nombre actual (no renombra descargas existentes)
        if let existing = downloadedTracks.first(where: { $0.id == track.id }) {
            return existing.fileName
        }

        let usedByOthers = Set(
            downloadedTracks
                .filter { $0.id != track.id }
                .map { $0.fileName.lowercased() }
        )
        let fm = FileManager.default
        let proposedExists = fm.fileExists(atPath: appDownloadsFolderURL.appendingPathComponent(proposedFileName).path)
        if !usedByOthers.contains(proposedFileName.lowercased()) && !proposedExists {
            return proposedFileName
        }

        let ext = (proposedFileName as NSString).pathExtension
        let stem = (proposedFileName as NSString).deletingPathExtension
        let suffix = " - \(shortIDHash(track.id))"
        let maxStemLen = max(1, 80 - suffix.count)
        let trimmedStem = String(stem.prefix(maxStemLen)).trimmingCharacters(in: .whitespacesAndNewlines)
        let finalStem = trimmedStem + suffix
        return ext.isEmpty ? finalStem : "\(finalStem).\(ext)"
    }

    @discardableResult
    private func persistCopyAndRecord(track: PlayableTrack, tempURL: URL, playlistTitle: String? = nil) throws -> String {
        let fm = FileManager.default
        let resolvedName = uniqueDownloadFileName(for: track, proposedFileName: tempURL.lastPathComponent)
        let dest = appDownloadsFolderURL.appendingPathComponent(resolvedName)
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        try fm.copyItem(at: tempURL, to: dest)
        let fileSize = ((try? fm.attributesOfItem(atPath: dest.path)[.size]) as? NSNumber)?.int64Value ?? 0

        let record = DownloadedTrackRecord(
            id: track.id,
            track: track,
            fileName: resolvedName,
            coverFileName: nil,
            fileSizeBytes: fileSize,
            downloadedAt: Date(),
            playlistTitle: playlistTitle
        )
        downloadedTracks.removeAll { $0.id == track.id }
        downloadedTracks.insert(record, at: 0)
        saveDownloadedIndex()

        // Busca carátula y letras después en segundo plano y actualiza el registro
        let shouldFetchLyrics = downloadLyricsEnabled
        Task { [weak self] in
            guard let self else { return }
            if let coverName = await self.cacheCoverLocally(for: track) {
                if let idx = self.downloadedTracks.firstIndex(where: { $0.id == track.id }) {
                    let existing = self.downloadedTracks[idx]
                    let updated = DownloadedTrackRecord(
                        id: existing.id,
                        track: existing.track,
                        fileName: existing.fileName,
                        coverFileName: coverName,
                        fileSizeBytes: existing.fileSizeBytes,
                        downloadedAt: existing.downloadedAt,
                        playlistTitle: existing.playlistTitle
                    )
                    self.downloadedTracks[idx] = updated
                    self.saveDownloadedIndex()
                }
            }
            if shouldFetchLyrics {
                let asset = AVURLAsset(url: dest)
                let durCM = (try? await asset.load(.duration)) ?? .zero
                let durSec = durCM.seconds
                let validDur = (durSec.isFinite && durSec > 10) ? durSec : 0
                let lyricsState = await LyricsService.shared.fetchLyrics(for: track, duration: validDur)
                LyricsService.shared.saveOfflineLyrics(lyricsState, for: track.id)
            }
        }

        return resolvedName
    }

    func useAppDownloadsFolder() {
        _ = appDownloadsFolderURL
        UserDefaults.standard.removeObject(forKey: folderBookmarkKey)
        UserDefaults.standard.set(true, forKey: useAppFolderKey)
        let name = "En mi iPhone (Babydoll Downloads)"
        UserDefaults.standard.set(name, forKey: folderNameKey)
        savedFolderName = name
    }

    func isDownloading(_ id: String) -> Bool {
        activeTrackIDs.contains(id)
    }

    func pickFolder(completion: ((URL?) -> Void)? = nil) {
        guard let top = topViewController() else {
            completion?(nil)
            return
        }
        onFolderPicked = completion
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = self
        picker.allowsMultipleSelection = false
        picker.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        top.present(picker, animated: true)
    }

    func clearFolder() {
        UserDefaults.standard.removeObject(forKey: folderBookmarkKey)
        UserDefaults.standard.removeObject(forKey: folderNameKey)
        UserDefaults.standard.removeObject(forKey: useAppFolderKey)
        savedFolderName = nil
    }

    @discardableResult
    func savePickedFolderURL(_ url: URL) -> Result<String, Error> {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let folderName = url.lastPathComponent.isEmpty ? "Archivos" : url.lastPathComponent
        do {
            let data = try createBookmarkData(for: url)
            UserDefaults.standard.set(false, forKey: useAppFolderKey)
            UserDefaults.standard.set(data, forKey: folderBookmarkKey)
            UserDefaults.standard.set(folderName, forKey: folderNameKey)
            savedFolderName = folderName
            return .success(folderName)
        } catch {
            return .failure(error)
        }
    }

    private func createBookmarkData(for url: URL) throws -> Data {
        do {
            return try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        }
    }

    nonisolated func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else {
            Task { @MainActor in
                let cb = self.onFolderPicked
                self.onFolderPicked = nil
                cb?(nil)
            }
            return
        }
        let accessed = url.startAccessingSecurityScopedResource()
        let result: Result<Data, Error>
        do {
            if let minimal = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
                result = .success(minimal)
            } else {
                result = .success(try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil))
            }
        } catch {
            result = .failure(error)
        }
        if accessed {
            url.stopAccessingSecurityScopedResource()
        }
        let folderName = url.lastPathComponent.isEmpty ? "Archivos" : url.lastPathComponent
        Task { @MainActor in
            switch result {
            case .success(let data):
                UserDefaults.standard.set(data, forKey: self.folderBookmarkKey)
                UserDefaults.standard.set(folderName, forKey: self.folderNameKey)
                self.savedFolderName = folderName
                let cb = self.onFolderPicked
                self.onFolderPicked = nil
                cb?(url)
            case .failure(let error):
                self.presentErrorAlert(message: error.localizedDescription)
                let cb = self.onFolderPicked
                self.onFolderPicked = nil
                cb?(nil)
            }
        }
    }

    nonisolated func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        Task { @MainActor in
            let cb = self.onFolderPicked
            self.onFolderPicked = nil
            cb?(nil)
        }
    }

    private func saveFolderBookmark(_ url: URL) {
        _ = savePickedFolderURL(url)
    }

    private func resolveSavedFolderURL() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: folderBookmarkKey) else { return nil }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale) else {
            clearFolder()
            return nil
        }
        if isStale {
            saveFolderBookmark(url)
        }
        return url
    }

    private func ensureFolderThenRun(_ action: @escaping () -> Void) {
        if UserDefaults.standard.bool(forKey: useAppFolderKey) || resolveSavedFolderURL() != nil {
            action()
        } else {
            // Save directly to En mi iPhone / Babydoll Music / Babydoll Downloads so downloads always work
            useAppDownloadsFolder()
            action()
        }
    }

    func downloadAndShare(track: PlayableTrack, playlistTitle: String? = nil) {
        guard track.code == "yt", !track.msgID.isEmpty else { return }
        guard !activeTrackIDs.contains(track.id) else { return }
        ensureFolderThenRun { [weak self] in
            self?.performTrackDownload(track: track, playlistTitle: playlistTitle)
        }
    }

    private func performTrackDownload(track: PlayableTrack, playlistTitle: String? = nil) {
        guard !activeTrackIDs.contains(track.id) else { return }
        activeTrackIDs.insert(track.id)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        Task {
            defer { activeTrackIDs.remove(track.id); downloadProgress.removeValue(forKey: track.id) }
            do {
                let tempURL = try await downloadTrackToTemp(track: track)
                // Always persist locally for the Apple Music–style Descargas library & offline playback
                let savedFileName = try persistCopyAndRecord(track: track, tempURL: tempURL, playlistTitle: playlistTitle)

                if let folderURL = resolveSavedFolderURL() {
                    if let savedName = try? saveToSecurityScopedFolder(fileURL: tempURL, folderURL: folderURL, preferredFileName: savedFileName) {
                        try? FileManager.default.removeItem(at: tempURL)
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        presentInfoAlert(
                            title: "Descarga completa",
                            message: "Se guardó \(savedName) en \(savedFolderName ?? folderURL.lastPathComponent) y en Biblioteca › Descargas."
                        )
                        return
                    }
                }
                if UserDefaults.standard.bool(forKey: useAppFolderKey) {
                    let savedName = savedFileName
                    try? FileManager.default.removeItem(at: tempURL)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    presentInfoAlert(
                        title: "Descarga completa",
                        message: "Se guardó \(savedName) en Biblioteca › Descargas y en Archivos › En mi iPhone › Babydoll Music › Babydoll Downloads."
                    )
                    return
                }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                presentShareSheet(items: [tempURL])
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                presentErrorAlert(message: error.localizedDescription)
            }
        }
    }

    func cancelDownload(for key: String) {
        albumDownloadTasks[key]?.cancel()
        albumDownloadTasks.removeValue(forKey: key)
        activeTrackIDs.remove(key)
        downloadProgress.removeValue(forKey: key)
    }

    func downloadAlbumSilently(tracks: [PlayableTrack], key: String, albumTitle: String) {
        guard !tracks.isEmpty else { return }
        guard !activeTrackIDs.contains(key) else { return }
        activeTrackIDs.insert(key)
        downloadProgress[key] = 0.03
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.albumDownloadTasks.removeValue(forKey: key)
                self.activeTrackIDs.remove(key)
                self.downloadProgress.removeValue(forKey: key)
            }
            let trimmedAlbum = albumTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            var savedCount = 0

            for (idx, tr) in tracks.enumerated() {
                if Task.isCancelled { return }
                let effectivePos = tr.rawPos > 0 ? tr.rawPos : (idx + 1)
                let effectiveCollection = tr.collectionTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? trimmedAlbum
                    : tr.collectionTitle

                if tr.code == "yt", !tr.msgID.isEmpty {
                    let enriched = PlayableTrack(
                        id: tr.id,
                        code: tr.code,
                        rawPos: effectivePos,
                        msgID: tr.msgID,
                        title: tr.title,
                        artist: tr.artist,
                        collectionTitle: effectiveCollection,
                        year: tr.year,
                        duration: tr.duration,
                        coverURL: tr.coverURL,
                        thumbURL: tr.thumbURL,
                        isExplicit: tr.isExplicit
                    )
                    if !self.isDownloaded(enriched.id),
                       let url = try? await self.downloadTrackToTemp(track: enriched),
                       !Task.isCancelled,
                       (try? self.persistCopyAndRecord(track: enriched, tempURL: url)) != nil {
                        savedCount += 1
                    } else if self.isDownloaded(enriched.id) {
                        savedCount += 1
                    }
                } else if tr.code != "yt", let remoteURL = tr.downloadURL ?? tr.streamURL {
                    if !self.isDownloaded(tr.id) {
                        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("BabydollDownloads", isDirectory: true)
                        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        let ext = remoteURL.pathExtension.isEmpty ? "m4a" : remoteURL.pathExtension.lowercased()
                        let rawTemp = dir.appendingPathComponent("\(UUID().uuidString).\(ext)")
                        defer { try? FileManager.default.removeItem(at: rawTemp) }
                        if let downloaded = try? await self.downloadRemoteFile(
                            url: remoteURL,
                            userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)",
                            destination: rawTemp,
                            progressKey: nil
                        ), !Task.isCancelled,
                           (try? self.persistCopyAndRecord(track: tr, tempURL: downloaded, playlistTitle: effectiveCollection)) != nil {
                            savedCount += 1
                        }
                    } else {
                        savedCount += 1
                    }
                }

                if Task.isCancelled { return }
                self.downloadProgress[key] = Double(idx + 1) / Double(max(1, tracks.count))
            }

            if savedCount > 0 {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } else if !Task.isCancelled {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
        }
        albumDownloadTasks[key] = task
    }

    func downloadAndShareAlbum(tracks: [PlayableTrack], albumTitle: String) {
        let ytTracks = tracks.filter { $0.code == "yt" && !$0.msgID.isEmpty }
        guard !ytTracks.isEmpty else { return }
        let key = "album_\(albumTitle)"
        guard !activeTrackIDs.contains(key) else { return }
        ensureFolderThenRun { [weak self] in
            self?.performAlbumDownload(ytTracks: ytTracks, key: key, albumTitle: albumTitle)
        }
    }

    private func performAlbumDownload(ytTracks: [PlayableTrack], key: String, albumTitle: String) {
        guard !activeTrackIDs.contains(key) else { return }
        activeTrackIDs.insert(key)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        Task {
            defer { activeTrackIDs.remove(key); downloadProgress.removeValue(forKey: key) }
            let trimmedAlbum = albumTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            var savedPairs: [(track: PlayableTrack, url: URL, fileName: String)] = []

            for (idx, tr) in ytTracks.enumerated() {
                let effectivePos = tr.rawPos > 0 ? tr.rawPos : (idx + 1)
                let effectiveCollection = tr.collectionTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? trimmedAlbum
                    : tr.collectionTitle
                let enriched = PlayableTrack(
                    id: tr.id,
                    code: tr.code,
                    rawPos: effectivePos,
                    msgID: tr.msgID,
                    title: tr.title,
                    artist: tr.artist,
                    collectionTitle: effectiveCollection,
                    year: tr.year,
                    duration: tr.duration,
                    coverURL: tr.coverURL,
                    thumbURL: tr.thumbURL,
                    isExplicit: tr.isExplicit
                )
                if let url = try? await downloadTrackToTemp(track: enriched),
                   let savedName = try? persistCopyAndRecord(track: enriched, tempURL: url) {
                    savedPairs.append((enriched, url, savedName))
                }
                downloadProgress[key] = Double(idx + 1) / Double(max(1, ytTracks.count))
            }

            guard !savedPairs.isEmpty else {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                presentErrorAlert(message: "No se pudo descargar ninguna canción del álbum.")
                return
            }

            if let folderURL = resolveSavedFolderURL() {
                var savedCount = 0
                for pair in savedPairs {
                    if (try? saveToSecurityScopedFolder(fileURL: pair.url, folderURL: folderURL, preferredFileName: pair.fileName)) != nil {
                        try? FileManager.default.removeItem(at: pair.url)
                        savedCount += 1
                    }
                }
                if savedCount > 0 {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    presentInfoAlert(
                        title: "Álbum descargado",
                        message: "Se guardaron \(savedCount) de \(ytTracks.count) pistas en \(savedFolderName ?? folderURL.lastPathComponent) y en Biblioteca › Descargas."
                    )
                    return
                }
            }

            if UserDefaults.standard.bool(forKey: useAppFolderKey) {
                for pair in savedPairs {
                    try? FileManager.default.removeItem(at: pair.url)
                }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                presentInfoAlert(
                    title: "Álbum descargado",
                    message: "Se guardaron \(savedPairs.count) de \(ytTracks.count) pistas en Biblioteca › Descargas."
                )
                return
            }

            UINotificationFeedbackGenerator().notificationOccurred(.success)
            presentShareSheet(items: savedPairs.map(\.url))
        }
    }

    private func saveToSecurityScopedFolder(fileURL: URL, folderURL: URL, preferredFileName: String? = nil) throws -> String {
        let accessed = folderURL.startAccessingSecurityScopedResource()
        defer { if accessed { folderURL.stopAccessingSecurityScopedResource() } }
        let targetName = preferredFileName ?? fileURL.lastPathComponent
        let dest = folderURL.appendingPathComponent(targetName)
        let coordinator = NSFileCoordinator()
        var coordError: NSError?
        var writeError: Error?
        coordinator.coordinate(writingItemAt: dest, options: .forReplacing, error: &coordError) { targetURL in
            do {
                let fm = FileManager.default
                if fm.fileExists(atPath: targetURL.path) {
                    try fm.removeItem(at: targetURL)
                }
                try fm.copyItem(at: fileURL, to: targetURL)
            } catch {
                writeError = error
            }
        }
        if let coordError { throw coordError }
        if let writeError { throw writeError }
        return dest.lastPathComponent
    }

    private func sanitizeFilename(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "BabydollDownload" : String(cleaned.prefix(80))
    }

    private func isHLS(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "m3u8" || url.absoluteString.lowercased().contains(".m3u8")
    }

    private func makeDownloadError(_ message: String) -> NSError {
        NSError(domain: "BabydollDownloader", code: -1011, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func parseTotalLength(from response: HTTPURLResponse) -> Int64? {
        if let cr = response.value(forHTTPHeaderField: "Content-Range") ?? response.value(forHTTPHeaderField: "content-range"),
           let slashIdx = cr.lastIndex(of: "/") {
            let totalStr = cr[cr.index(after: slashIdx)...].trimmingCharacters(in: .whitespaces)
            if let total = Int64(totalStr), total > 0 { return total }
        }
        if let cl = response.value(forHTTPHeaderField: "Content-Length") ?? response.value(forHTTPHeaderField: "content-length"),
           let len = Int64(cl.trimmingCharacters(in: .whitespaces)), len > 0 {
            return len
        }
        return nil
    }

    private func downloadRemoteFile(url: URL, userAgent: String, destination: URL, progressKey: String? = nil) async throws -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try? fm.removeItem(at: destination)
        }

        // YouTube googlevideo.com CDNs often return HTTP 403 (-1011) on un-ranged full downloads.
        // Download in 2 MB byte-range chunks (matching AVPlayer / yt-dlp behavior).
        let chunkSize: Int64 = 2 * 1024 * 1024
        var offset: Int64 = 0
        var totalLength: Int64? = nil

        fm.createFile(atPath: destination.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: destination) else {
            throw makeDownloadError("No se pudo crear el archivo temporal.")
        }
        defer { try? handle.close() }

        while true {
            let endByte = (totalLength.map { min(offset + chunkSize - 1, $0 - 1) }) ?? (offset + chunkSize - 1)
            var req = URLRequest(url: url, timeoutInterval: 60)
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("*/*", forHTTPHeaderField: "Accept")
            req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            req.setValue("bytes=\(offset)-\(endByte)", forHTTPHeaderField: "Range")

            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                throw makeDownloadError("Respuesta inválida del servidor.")
            }

            if !(200...299).contains(http.statusCode) {
                try? handle.close()
                try? fm.removeItem(at: destination)
                throw makeDownloadError("HTTP \(http.statusCode) al descargar desde YouTube.")
            }

            if totalLength == nil {
                totalLength = parseTotalLength(from: http)
            }

            if data.isEmpty { break }
            try handle.write(contentsOf: data)
            offset += Int64(data.count)
            if let progressKey, let total = totalLength, total > 0 {
                let pct = min(0.98, max(0.02, Double(offset) / Double(total)))
                downloadProgress[progressKey] = pct
            }

            // Server ignored Range and returned the full body in one shot
            if http.statusCode == 200 { break }
            if let total = totalLength, offset >= total { break }
            if Int64(data.count) < chunkSize && totalLength == nil { break }
        }

        return destination
    }

    private func buildMetadataItems(for track: PlayableTrack) async -> [AVMetadataItem] {
        var items: [AVMetadataItem] = []

        func makeStringItem(_ key: AVMetadataKey, value: String) -> AVMutableMetadataItem {
            let item = AVMutableMetadataItem()
            item.keySpace = .iTunes
            item.key = key as NSString
            item.value = value as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            return item
        }

        let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            items.append(makeStringItem(.iTunesMetadataKeySongName, value: title))
        }
        let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if !artist.isEmpty {
            items.append(makeStringItem(.iTunesMetadataKeyArtist, value: artist))
        }
        if !artist.isEmpty {
            items.append(makeStringItem(.iTunesMetadataKeyAlbumArtist, value: artist))
        }
        let album = track.collectionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !album.isEmpty {
            items.append(makeStringItem(.iTunesMetadataKeyAlbum, value: album))
        }
        if let year = track.year?.trimmingCharacters(in: .whitespacesAndNewlines), !year.isEmpty {
            items.append(makeStringItem(.iTunesMetadataKeyReleaseDate, value: year))
        }
        // Standard MP4/M4A iTunes track number (`trkn`): 8 bytes big-endian [0, 0, numHi, numLo, totalHi, totalLo, 0, 0]
        if !track.isMusicVideo && track.rawPos > 0 {
            let num = UInt16(min(track.rawPos, Int(UInt16.max)))
            let trknBytes: [UInt8] = [0, 0, UInt8((num >> 8) & 0xFF), UInt8(num & 0xFF), 0, 0, 0, 0]
            let trknItem = AVMutableMetadataItem()
            trknItem.keySpace = .iTunes
            trknItem.key = AVMetadataKey.iTunesMetadataKeyTrackNumber as NSString
            trknItem.value = Data(trknBytes) as NSData
            trknItem.dataType = kCMMetadataBaseDataType_RawData as String
            items.append(trknItem)
        }

        if let artURL = track.coverURL ?? track.thumbURL {
            var req = URLRequest(url: artURL, timeoutInterval: 15)
            req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            if let (rawData, _) = try? await URLSession.shared.data(for: req),
               let img = UIImage(data: rawData),
               let jpegData = img.jpegData(compressionQuality: 0.92) {
                let artItem = AVMutableMetadataItem()
                artItem.keySpace = .iTunes
                artItem.key = AVMetadataKey.iTunesMetadataKeyCoverArt as NSString
                artItem.value = jpegData as NSData
                artItem.dataType = kCMMetadataBaseDataType_JPEG as String
                items.append(artItem)
            }
        }
        return items
    }

    private func embedMetadata(into inputURL: URL, fileType: AVFileType, metadata: [AVMetadataItem], outputURL: URL) async -> URL {
        guard !metadata.isEmpty else { return inputURL }
        let asset = AVURLAsset(url: inputURL)
        let fm = FileManager.default
        if fm.fileExists(atPath: outputURL.path) {
            try? fm.removeItem(at: outputURL)
        }
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            return inputURL
        }
        exporter.outputURL = outputURL
        exporter.outputFileType = fileType
        exporter.metadata = metadata
        exporter.shouldOptimizeForNetworkUse = true
        await exporter.export()
        if exporter.status == .completed {
            if inputURL != outputURL {
                try? fm.removeItem(at: inputURL)
            }
            return outputURL
        }
        return inputURL
    }

    private func downloadTrackToTemp(track: PlayableTrack, allowRetry: Bool = true) async throws -> URL {
        let stream = try await YouTubeMusicService.shared.resolveStream(videoId: track.msgID)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("BabydollDownloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let baseName = sanitizeFilename("\(track.artist) - \(track.title)")
        async let metaTask = buildMetadataItems(for: track)

        do {
            if track.isMusicVideo {
                // Always prefer highest-quality H.264 video (1080p/1080p60) + best audio muxed into MP4,
                // even when HLS is present for inline playback.
                let bestVideoURL = [stream.bestVideoOnlyURL, stream.videoOnlyURL]
                    .compactMap { $0 }
                    .first { !isHLS($0) }
                if let videoOnly = bestVideoURL, !isHLS(stream.url) {
                    let audioTemp = dir.appendingPathComponent("\(UUID().uuidString).m4a")
                    let videoTemp = dir.appendingPathComponent("\(UUID().uuidString).mp4")
                    let finalURL = dir.appendingPathComponent("\(baseName).mp4")
                    defer {
                        try? FileManager.default.removeItem(at: audioTemp)
                        try? FileManager.default.removeItem(at: videoTemp)
                    }
                    async let aTask = downloadRemoteFile(url: stream.url, userAgent: stream.userAgent, destination: audioTemp, progressKey: track.id)
                    async let vTask = downloadRemoteFile(url: videoOnly, userAgent: stream.muxedVideoUserAgent ?? stream.userAgent, destination: videoTemp, progressKey: track.id)
                    let (localAudio, localVideo) = try await (aTask, vTask)
                    let metadata = await metaTask
                    return try await muxAudioAndVideo(audioURL: localAudio, videoURL: localVideo, outputURL: finalURL, metadata: metadata)
                }
                if let muxed = stream.muxedVideoURL, !isHLS(muxed) {
                    let rawTemp = dir.appendingPathComponent("\(UUID().uuidString).mp4")
                    let finalURL = dir.appendingPathComponent("\(baseName).mp4")
                    _ = try await downloadRemoteFile(
                        url: muxed,
                        userAgent: stream.muxedVideoUserAgent ?? stream.userAgent,
                        destination: rawTemp
                    )
                    let metadata = await metaTask
                    let tagged = await embedMetadata(into: rawTemp, fileType: .mp4, metadata: metadata, outputURL: finalURL)
                    if tagged == rawTemp {
                        let fm = FileManager.default
                        if fm.fileExists(atPath: finalURL.path) { try? fm.removeItem(at: finalURL) }
                        try fm.moveItem(at: rawTemp, to: finalURL)
                        return finalURL
                    }
                    return tagged
                }
            }

            // Audio-only direct download (.m4a) with embedded metadata & cover art
            let rawTemp = dir.appendingPathComponent("\(UUID().uuidString).m4a")
            let finalURL = dir.appendingPathComponent("\(baseName).m4a")
            _ = try await downloadRemoteFile(url: stream.url, userAgent: stream.userAgent, destination: rawTemp)
            let metadata = await metaTask
            let tagged = await embedMetadata(into: rawTemp, fileType: .m4a, metadata: metadata, outputURL: finalURL)
            if tagged == rawTemp {
                let fm = FileManager.default
                if fm.fileExists(atPath: finalURL.path) { try? fm.removeItem(at: finalURL) }
                try fm.moveItem(at: rawTemp, to: finalURL)
                return finalURL
            }
            return tagged
        } catch {
            if allowRetry {
                YouTubeMusicService.shared.invalidateStreamCache(for: track.msgID)
                return try await downloadTrackToTemp(track: track, allowRetry: false)
            }
            throw error
        }
    }

    private func muxAudioAndVideo(audioURL: URL, videoURL: URL, outputURL: URL, metadata: [AVMetadataItem] = []) async throws -> URL {
        let composition = AVMutableComposition()
        let videoAsset = AVURLAsset(url: videoURL)
        let audioAsset = AVURLAsset(url: audioURL)

        let vTracks = try await videoAsset.loadTracks(withMediaType: .video)
        let aTracks = try await audioAsset.loadTracks(withMediaType: .audio)
        let vDur = try await videoAsset.load(.duration)
        let aDur = try await audioAsset.load(.duration)
        let range = CMTimeRange(start: .zero, duration: min(vDur, aDur))

        if let vSrc = vTracks.first,
           let vDst = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try vDst.insertTimeRange(range, of: vSrc, at: .zero)
        }
        if let aSrc = aTracks.first,
           let aDst = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try aDst.insertTimeRange(range, of: aSrc, at: .zero)
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: outputURL.path) {
            try? fm.removeItem(at: outputURL)
        }
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)
            ?? AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw URLError(.cannotCreateFile)
        }
        exporter.outputURL = outputURL
        exporter.outputFileType = .mp4
        if !metadata.isEmpty {
            exporter.metadata = metadata
        }
        exporter.shouldOptimizeForNetworkUse = true
        await exporter.export()
        if exporter.status == .completed {
            return outputURL
        }
        throw exporter.error ?? URLError(.cannotCreateFile)
    }

    private func topViewController() -> UIViewController? {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
            return nil
        }
        var top = root
        while let presented = top.presentedViewController {
            top = presented
        }
        return top
    }

    private func presentShareSheet(items: [Any]) {
        guard let top = topViewController() else { return }
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let pop = vc.popoverPresentationController {
            pop.sourceView = top.view
            pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
        }
        top.present(vc, animated: true)
    }

    private func presentInfoAlert(title: String, message: String) {
        guard let top = topViewController() else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        top.present(alert, animated: true)
    }

    private func presentErrorAlert(message: String) {
        guard let top = topViewController() else { return }
        let alert = UIAlertController(title: "Error al descargar", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        top.present(alert, animated: true)
    }
}
