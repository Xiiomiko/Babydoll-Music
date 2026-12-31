import Foundation
import SwiftUI

enum BabydollDeepLink {
    static let scheme = "babydollmusic"

    static func track(_ track: PlayableTrack) -> URL? {
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = "track"
        var items: [URLQueryItem] = [
            URLQueryItem(name: "code", value: track.code),
            URLQueryItem(name: "id", value: track.id),
            URLQueryItem(name: "msg", value: track.msgID),
            URLQueryItem(name: "pos", value: String(track.rawPos)),
            URLQueryItem(name: "title", value: track.title),
            URLQueryItem(name: "artist", value: track.artist),
            URLQueryItem(name: "album", value: track.collectionTitle),
        ]
        if track.isMusicVideo {
            items.append(URLQueryItem(name: "video", value: "1"))
        }
        comps.queryItems = items
        return comps.url
    }

    static func album(browseId: String, title: String, artist: String) -> URL? {
        guard !browseId.isEmpty else { return nil }
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = "album"
        comps.queryItems = [
            URLQueryItem(name: "id", value: browseId),
            URLQueryItem(name: "title", value: title),
            URLQueryItem(name: "artist", value: artist),
        ]
        return comps.url
    }

    static func artist(name: String, browseId: String? = nil) -> URL? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = "artist"
        var items = [URLQueryItem(name: "name", value: trimmed)]
        if let browseId, !browseId.isEmpty {
            items.append(URLQueryItem(name: "id", value: browseId))
        }
        comps.queryItems = items
        return comps.url
    }
}

enum AppConfig {
    static let apiBaseURL = "https://YOUR-API-BACKEND.onrender.com"
    static let catalogURL = URL(string: "\(apiBaseURL)/api/catalog")!
    static let r2BaseURL = "https://YOUR-R2-BUCKET.r2.dev"
    static let telegramBotBase = "https://t.me/babydollmusicbot"
    static let supportURL = URL(string: "https://t.me/BabydollSupport")!
    static let channelURL = URL(string: "https://t.me/babydollmusiic")!
    static let appVersion = "1.0.0"

    static func resolveCoverURL(_ raw: String?) -> URL? {
        guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        // Strip leading "./" or handle relative /static/ paths
        if trimmed.hasPrefix("/") {
            trimmed = apiBaseURL + trimmed
        } else if !trimmed.hasPrefix("http://") && !trimmed.hasPrefix("https://") {
            trimmed = apiBaseURL + "/" + trimmed
        }
        // Avoid AVIF-only delivery from Cloudinary f_auto on older decoders
        if trimmed.contains("res.cloudinary.com") && trimmed.contains("/upload/f_auto") {
            trimmed = trimmed.replacingOccurrences(of: "/upload/f_auto", with: "/upload/f_jpg")
        }
        if let direct = URL(string: trimmed) {
            return direct
        }
        if let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            return URL(string: encoded)
        }
        return nil
    }

    static func trackStreamURL(code: String, rawPos: Int) -> URL? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, rawPos >= 1 else { return nil }
        // Match JS encodeURIComponent(code) so special chars/spaces never produce nil URLs
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.~")
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) ?? trimmed
        return URL(string: "\(r2BaseURL)/tracks/\(encoded)_\(rawPos)")
    }

    static func collectionDownloadURL(code: String) -> URL? {
        guard !code.isEmpty else { return nil }
        return URL(string: "\(telegramBotBase)?start=\(code)")
    }

    static func trackDownloadURL(code: String, rawPos: Int) -> URL? {
        guard !code.isEmpty, rawPos >= 1 else { return nil }
        let stripped = code.hasPrefix("b_") ? String(code.dropFirst(2)) : code
        return URL(string: "\(telegramBotBase)?start=bt_\(rawPos)_\(stripped)")
    }
}

/// Decodes a JSON field that may be either a plain String or a localized dictionary (`es`, `en`, `pt`).
enum LocalizedText: Codable, Hashable {
    case plain(String)
    case localized([String: String])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let str = try? container.decode(String.self) {
            self = .plain(str)
        } else if let dict = try? container.decode([String: String].self) {
            self = .localized(dict)
        } else {
            self = .plain("")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .plain(let s): try container.encode(s)
        case .localized(let d): try container.encode(d)
        }
    }

    func text(for language: AppLanguage) -> String {
        switch self {
        case .plain(let s):
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        case .localized(let d):
            let preferred = d[language.rawValue]
                ?? d["es"]
                ?? d["en"]
                ?? d["pt"]
                ?? d.values.first
                ?? ""
            return preferred.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

/// Decodes an ID that may arrive as Int or String in `orden_visual` or `tracks`.
struct FlexibleID: Codable, Hashable {
    let stringValue: String

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let intVal = try? container.decode(Int.self) {
            stringValue = String(intVal)
        } else if let strVal = try? container.decode(String.self) {
            stringValue = strVal
        } else {
            stringValue = ""
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(stringValue)
    }
}

struct CatalogResponse: Codable {
    let albums: [CatalogNode]?
    let collaborations: [CatalogNode]?
    let videos: [VideoNode]?
}

struct TrackNode: Codable, Hashable {
    let id: FlexibleID?
    let title: String
    let artist: String?
    let dur: Int?
}

struct CatalogNode: Codable, Hashable, Identifiable {
    let name: String?
    let era: String?
    let year: String?
    let kind: String?
    let code: String?
    let cover: String?
    let coverLg: String?
    let coverMd: String?
    let coverThumb: String?
    let sections: [CatalogNode]?
    let tracks: [TrackNode]?
    let orden_visual: [FlexibleID]?
    let description: LocalizedText?
    let credits: String?

    var id: String {
        if let code, !code.isEmpty { return "code_\(code)" }
        return "node_\(displayTitle)_\(year ?? "")"
    }

    var displayTitle: String {
        if let name, !name.isEmpty { return name }
        if let era, !era.isEmpty { return era }
        return "Sin título"
    }

    var isSingleOrEP: Bool {
        (kind ?? "").lowercased() == "single"
    }

    /// All candidate cover URLs in priority order, including recursive section fallback
    /// so collaborations or parent nodes without a direct cover still show artwork.
    func candidateCoverURLs(preferLarge: Bool = false) -> [URL] {
        let rawList: [String?] = preferLarge
            ? [coverLg, cover, coverMd, coverThumb]
            : [coverMd, cover, coverLg, coverThumb]
        var urls = rawList.compactMap { AppConfig.resolveCoverURL($0) }
        if urls.isEmpty, let secs = sections {
            for sec in secs {
                urls.append(contentsOf: sec.candidateCoverURLs(preferLarge: preferLarge))
                if !urls.isEmpty { break }
            }
        }
        var seen = Set<String>()
        return urls.filter { seen.insert($0.absoluteString).inserted }
    }

    var bestCoverURL: URL? {
        candidateCoverURLs(preferLarge: true).first
    }

    var cardCoverURL: URL? {
        candidateCoverURLs(preferLarge: false).first
    }

    var thumbCoverURL: URL? {
        let rawList: [String?] = [coverThumb, coverMd, cover, coverLg]
        if let direct = rawList.compactMap({ AppConfig.resolveCoverURL($0) }).first {
            return direct
        }
        return candidateCoverURLs(preferLarge: false).first
    }

    var hasSubsections: Bool {
        !(sections ?? []).isEmpty
    }

    /// Returns playable tracks ordered by `orden_visual` while keeping each track's ORIGINAL 1-based `rawPos`
    /// so Cloudflare R2 URLs (`tracks/{code}_{rawPos}`) and Telegram links (`bt_{rawPos}_...`) stay exact.
    func orderedPlayableTracks(fallbackArtist: String? = nil, fallbackCoverURL: URL? = nil, fallbackThumbURL: URL? = nil) -> [PlayableTrack] {
        guard let rawTracks = tracks, !rawTracks.isEmpty, let itemCode = code, !itemCode.isEmpty else {
            return []
        }
        let artLg = bestCoverURL ?? fallbackCoverURL
        let artThumb = thumbCoverURL ?? fallbackThumbURL ?? artLg
        let mapped: [PlayableTrack] = rawTracks.enumerated().map { idx, t in
            let rawPos = idx + 1
            return PlayableTrack(
                id: "\(itemCode)_\(rawPos)",
                code: itemCode,
                rawPos: rawPos,
                msgID: t.id?.stringValue ?? "",
                title: t.title,
                artist: (t.artist?.isEmpty == false ? t.artist! : (fallbackArtist ?? "Ariana Grande")),
                collectionTitle: displayTitle,
                year: year,
                duration: Double(t.dur ?? 0),
                coverURL: artLg,
                thumbURL: artThumb
            )
        }

        guard let order = orden_visual, !order.isEmpty else {
            return mapped
        }
        var positionMap: [String: Int] = [:]
        for (i, fid) in order.enumerated() where !fid.stringValue.isEmpty {
            positionMap[fid.stringValue] = i
        }
        return mapped.enumerated().sorted { a, b in
            let rankA = positionMap[a.element.msgID] ?? Int.max
            let rankB = positionMap[b.element.msgID] ?? Int.max
            if rankA != rankB { return rankA < rankB }
            return a.offset < b.offset
        }.map { $0.element }
    }

    /// Recursively collects all playable tracks inside this node and its subsections.
    func allTracksRecursive(parentCoverURL: URL? = nil, parentThumbURL: URL? = nil) -> [PlayableTrack] {
        let currentCover = bestCoverURL ?? parentCoverURL
        let currentThumb = thumbCoverURL ?? parentThumbURL
        var result = orderedPlayableTracks(fallbackCoverURL: currentCover, fallbackThumbURL: currentThumb)
        if let sections {
            for sec in sections {
                result.append(contentsOf: sec.allTracksRecursive(parentCoverURL: currentCover, parentThumbURL: currentThumb))
            }
        }
        return result
    }

    var totalTrackCount: Int {
        let own = tracks?.count ?? 0
        let nested = (sections ?? []).reduce(0) { $0 + $1.totalTrackCount }
        return own + nested
    }
}

struct VideoNode: Codable, Hashable, Identifiable {
    let title: String
    let year: String?
    let link: String?
    let cover: String?
    let coverLg: String?
    let coverMd: String?
    let coverThumb: String?

    var id: String {
        "\(title)_\(year ?? "")_\(link ?? "")"
    }

    var bestCoverURL: URL? {
        AppConfig.resolveCoverURL(coverLg ?? coverMd ?? cover ?? coverThumb)
    }

    var telegramURL: URL? {
        guard let link, !link.isEmpty else { return nil }
        return URL(string: link)
    }
}

struct PlayableTrack: Codable, Hashable, Identifiable {
    let id: String          // "\(code)_\(rawPos)"
    let code: String
    let rawPos: Int         // 1-based index in raw JSON tracks array
    let msgID: String
    let title: String
    let artist: String
    let collectionTitle: String
    let year: String?
    let duration: Double
    let coverURL: URL?
    let thumbURL: URL?
    var isExplicit: Bool? = nil

    var streamURL: URL? {
        AppConfig.trackStreamURL(code: code, rawPos: rawPos)
    }

    var downloadURL: URL? {
        AppConfig.trackDownloadURL(code: code, rawPos: rawPos)
    }

    /// Direct in-app deep link (babydollmusic://) so recipients with the app open this exact song or video.
    var shareableURL: URL? {
        BabydollDeepLink.track(self)
    }

    /// True when this YouTube Music item is an official music video (shows inline video player & ±15s controls).
    var isMusicVideo: Bool {
        code == "yt" && collectionTitle == "Video musical"
    }

    var formattedDuration: String {
        guard duration > 0 else { return "" }
        let total = Int(duration.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// Matches common alternate versions for shuffle filtering.
    var isInstrumental: Bool { title.localizedCaseInsensitiveContains("instrumental") }
    var isAcapella: Bool {
        title.localizedCaseInsensitiveContains("acapella") || title.localizedCaseInsensitiveContains("a cappella")
    }
    var isDemo: Bool { title.localizedCaseInsensitiveContains("demo") }
    var isLive: Bool {
        title.localizedCaseInsensitiveContains("(live") || title.localizedCaseInsensitiveContains("live at") || title.localizedCaseInsensitiveContains("live from")
    }
    var isRemix: Bool { title.localizedCaseInsensitiveContains("remix") }
}

struct UserPlaylist: Codable, Hashable, Identifiable {
    let id: UUID
    var name: String
    var trackIDs: [String]
    var createdAt: Date
    // Opcionales para que las playlists ya guardadas se sigan leyendo
    var folderID: UUID?
    var isFavorite: Bool?
    var updatedAt: Date?
    var lastPlayedAt: Date?
    var coverFile: String?

    init(id: UUID = UUID(), name: String, trackIDs: [String] = [], createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.trackIDs = trackIDs
        self.createdAt = createdAt
    }
}

enum AppTheme: String, CaseIterable, Codable, Identifiable {
    case system, dark, light
    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }
}

enum AppLanguage: String, CaseIterable, Codable, Identifiable {
    case es, en, pt
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .es: return "Español"
        case .en: return "English"
        case .pt: return "Português"
        }
    }
}

enum RepeatMode: String, Codable {
    case off, all, one
}
