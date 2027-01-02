import Foundation
import SwiftUI
import Compression

// MARK: - Models

enum ListeningSource: String, Codable, CaseIterable, Sendable {
    case babydoll = "babydoll"
    case youtube = "youtube"
    case spotifyImport = "spotify_import"
    case appleMusicImport = "apple_music_import"
    case babydollImport = "babydoll_import"

    var displayName: String {
        switch self {
        case .babydoll: return "Babydoll"
        case .youtube: return "YouTube Music"
        case .spotifyImport: return "Spotify"
        case .appleMusicImport: return "Apple Music"
        case .babydollImport: return "Babydoll (Backup)"
        }
    }
}

enum ListeningTimeRange: String, CaseIterable, Identifiable {
    case fourWeeks = "4w"
    case sixMonths = "6m"
    case thisYear = "year"
    case allTime = "all"

    var id: String { rawValue }

    func shortTitle(t: (String, String, String) -> String) -> String {
        switch self {
        case .fourWeeks: return t("4 sem", "4W", "4 sem")
        case .sixMonths: return t("6 m", "6M", "6 m")
        case .thisYear: return t("Año", "Year", "Ano")
        case .allTime: return t("Todo", "All", "Tudo")
        }
    }

    var startDate: Date? {
        let cal = Calendar.current
        let now = Date()
        switch self {
        case .fourWeeks:
            return cal.date(byAdding: .day, value: -28, to: now)
        case .sixMonths:
            return cal.date(byAdding: .day, value: -180, to: now)
        case .thisYear:
            return cal.date(from: cal.dateComponents([.year], from: now))
        case .allTime:
            return nil
        }
    }
}

struct ListeningEvent: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let trackID: String
    let title: String
    let artist: String
    let album: String
    let timestamp: Date
    let msPlayed: Int
    let trackDurationMs: Int
    let source: ListeningSource
    let qualifiedPlay: Bool
    let completed: Bool
    let skipped: Bool
    var coverURLString: String?

    static func makeFingerprint(source: ListeningSource, timestamp: Date, artist: String, title: String) -> String {
        let bucket = Int64((timestamp.timeIntervalSince1970 / 2.0).rounded())
        let normArtist = normalizeKey(artist)
        let normTitle = normalizeKey(title)
        return "\(source.rawValue)|\(bucket)|\(normArtist)|\(normTitle)"
    }

    static func normalizeKey(_ raw: String) -> String {
        raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

struct RankedListeningItem: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let plays: Int
    let msPlayed: Int
    let trackID: String?
    let coverURLString: String?
    let source: ListeningSource?
}

struct ListeningStatsSnapshot: Sendable {
    let totalPlays: Int
    let totalSkipped: Int
    let totalMsPlayed: Int64
    let uniqueArtists: Int
    let uniqueTracks: Int
    let completionRate: Double
    let skipRate: Double
    let currentStreakDays: Int
    let longestStreakDays: Int
    let peakTimeSlotLabel: String
    let sourceCounts: [ListeningSource: Int]
    let topTracks: [RankedListeningItem]
    let topArtists: [RankedListeningItem]
    let topAlbums: [RankedListeningItem]

    var totalMinutes: Int { Int(totalMsPlayed / 60_000) }
    var totalHours: Double { Double(totalMsPlayed) / 3_600_000.0 }

    static let empty = ListeningStatsSnapshot(
        totalPlays: 0,
        totalSkipped: 0,
        totalMsPlayed: 0,
        uniqueArtists: 0,
        uniqueTracks: 0,
        completionRate: 0,
        skipRate: 0,
        currentStreakDays: 0,
        longestStreakDays: 0,
        peakTimeSlotLabel: "—",
        sourceCounts: [:],
        topTracks: [],
        topArtists: [],
        topAlbums: []
    )
}

struct ListeningImportSummary: Sendable {
    var importedCount: Int = 0
    var duplicateCount: Int = 0
    var skippedInvalidCount: Int = 0
    var detectedSources: Set<String> = []
    var errors: [String] = []

    var totalProcessed: Int { importedCount + duplicateCount }
}

private struct BabydollHistoryExportEnvelope: Codable {
    let format: String
    let version: Int
    let exportedAt: Date
    let eventCount: Int
    let events: [ListeningEvent]
}

// MARK: - Persistent Store & Analytics Engine

@MainActor
final class ListeningHistoryStore: ObservableObject {
    static let shared = ListeningHistoryStore()

    @Published private(set) var events: [ListeningEvent] = []
    @Published private(set) var isImporting = false
    @Published private(set) var revision: Int = 0

    private var eventIDs: Set<String> = []
    private var saveWorkItem: DispatchWorkItem?
    private let saveQueue = DispatchQueue(label: "com.babydollmusic.listening-history-save", qos: .utility)

    private static var storeURL: URL {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let dir = appSupport.appendingPathComponent("BabydollMusicHistory", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir.appendingPathComponent("listening_history_v1.json")
    }

    private init() {
        loadFromDisk()
    }

    // MARK: - Recording Live Plays

    func recordPlayback(
        track: PlayableTrack,
        msPlayed: Int,
        trackDurationMs: Int,
        userSkipped: Bool,
        timestamp: Date = Date()
    ) {
        let clampedMs = max(0, msPlayed)
        // Ignore sub-2-second accidental taps
        guard clampedMs >= 2_000 else { return }

        let qualified: Bool = {
            if clampedMs >= 30_000 { return true }
            if trackDurationMs > 0 && clampedMs >= (trackDurationMs / 2) { return true }
            return false
        }()
        let completed = trackDurationMs > 0 && Double(clampedMs) >= Double(trackDurationMs) * 0.85
        let skipped = userSkipped && !qualified
        let source: ListeningSource = (track.code == "yt") ? .youtube : .babydoll
        let id = ListeningEvent.makeFingerprint(
            source: source,
            timestamp: timestamp,
            artist: track.artist,
            title: track.title
        )
        guard !eventIDs.contains(id) else { return }

        let event = ListeningEvent(
            id: id,
            trackID: track.id,
            title: track.title,
            artist: track.artist,
            album: track.collectionTitle,
            timestamp: timestamp,
            msPlayed: clampedMs,
            trackDurationMs: max(0, trackDurationMs),
            source: source,
            qualifiedPlay: qualified,
            completed: completed,
            skipped: skipped,
            coverURLString: (track.thumbURL ?? track.coverURL)?.absoluteString
        )
        appendEvent(event)
        scheduleSave()
    }

    private func appendEvent(_ event: ListeningEvent) {
        eventIDs.insert(event.id)
        events.append(event)
        revision += 1
    }

    func resetAllHistory() {
        events = []
        eventIDs = []
        revision += 1
        saveWorkItem?.cancel()
        let url = Self.storeURL
        saveQueue.async {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Analytics (Spotify / Apple Music Replay style)

    func computeStats(range: ListeningTimeRange) -> ListeningStatsSnapshot {
        guard !events.isEmpty else { return .empty }
        let cutoff = range.startDate
        let filtered = cutoff.map { start in events.filter { $0.timestamp >= start } } ?? events
        guard !filtered.isEmpty else { return .empty }

        var totalPlays = 0
        var totalCompleted = 0
        var totalSkipped = 0
        var totalMs: Int64 = 0
        var uniqueArtistsSet = Set<String>()
        var uniqueTracksSet = Set<String>()
        var sourceCounts: [ListeningSource: Int] = [:]
        var slotCounts: [Int: Int] = [0: 0, 1: 0, 2: 0, 3: 0]

        struct Agg {
            var title: String
            var subtitle: String
            var plays: Int = 0
            var ms: Int = 0
            var trackID: String?
            var cover: String?
            var source: ListeningSource?
        }

        var trackAgg: [String: Agg] = [:]
        var artistAgg: [String: Agg] = [:]
        var albumAgg: [String: Agg] = [:]

        var playDays = Set<Date>()
        let cal = Calendar.current

        for ev in filtered {
            totalMs += Int64(max(0, ev.msPlayed))
            if ev.skipped { totalSkipped += 1 }
            if ev.qualifiedPlay {
                totalPlays += 1
                if ev.completed { totalCompleted += 1 }
                sourceCounts[ev.source, default: 0] += 1
                playDays.insert(cal.startOfDay(for: ev.timestamp))

                let hour = cal.component(.hour, from: ev.timestamp)
                let slot: Int
                switch hour {
                case 6..<12: slot = 0 // Mañana
                case 12..<18: slot = 1 // Tarde
                case 18..<23: slot = 2 // Noche
                default: slot = 3 // Madrugada
                }
                slotCounts[slot, default: 0] += 1
            }

            let artistKey = ListeningEvent.normalizeKey(ev.artist)
            let titleKey = ListeningEvent.normalizeKey(ev.title)
            let trackKey = "\(artistKey)|\(titleKey)"
            let albumName = ev.album.trimmingCharacters(in: .whitespacesAndNewlines)
            let albumKey = albumName.isEmpty ? "" : "\(artistKey)|\(ListeningEvent.normalizeKey(albumName))"

            if ev.qualifiedPlay {
                if !artistKey.isEmpty { uniqueArtistsSet.insert(artistKey) }
                if !titleKey.isEmpty { uniqueTracksSet.insert(trackKey) }
            }

            // Aggregate tracks
            if !titleKey.isEmpty {
                var a = trackAgg[trackKey] ?? Agg(
                    title: ev.title,
                    subtitle: ev.artist.isEmpty ? "Desconocido" : ev.artist,
                    trackID: ev.trackID,
                    cover: ev.coverURLString,
                    source: ev.source
                )
                if ev.qualifiedPlay { a.plays += 1 }
                a.ms += max(0, ev.msPlayed)
                if a.cover == nil { a.cover = ev.coverURLString }
                if a.trackID == nil || a.trackID?.isEmpty == true { a.trackID = ev.trackID }
                trackAgg[trackKey] = a
            }

            // Aggregate artists
            if !artistKey.isEmpty {
                var a = artistAgg[artistKey] ?? Agg(
                    title: ev.artist,
                    subtitle: "",
                    trackID: nil,
                    cover: ev.coverURLString,
                    source: ev.source
                )
                if ev.qualifiedPlay { a.plays += 1 }
                a.ms += max(0, ev.msPlayed)
                if a.cover == nil { a.cover = ev.coverURLString }
                artistAgg[artistKey] = a
            }

            // Aggregate albums
            if !albumKey.isEmpty {
                var a = albumAgg[albumKey] ?? Agg(
                    title: albumName,
                    subtitle: ev.artist.isEmpty ? "Desconocido" : ev.artist,
                    trackID: nil,
                    cover: ev.coverURLString,
                    source: ev.source
                )
                if ev.qualifiedPlay { a.plays += 1 }
                a.ms += max(0, ev.msPlayed)
                if a.cover == nil { a.cover = ev.coverURLString }
                albumAgg[albumKey] = a
            }
        }

        let (curStreak, maxStreak) = Self.computeStreaks(days: playDays, calendar: cal)
        let peakLabel: String = {
            guard totalPlays > 0, let best = slotCounts.max(by: { $0.value < $1.value }) else { return "—" }
            switch best.key {
            case 0: return "Mañana"
            case 1: return "Tarde"
            case 2: return "Noche"
            default: return "Madrugada"
            }
        }()

        let topTracks = trackAgg
            .filter { $0.value.plays > 0 || $0.value.ms >= 30_000 }
            .sorted { ($0.value.plays, $0.value.ms) > ($1.value.plays, $1.value.ms) }
            .prefix(25)
            .map { key, v in
                RankedListeningItem(
                    id: "trk_\(key)",
                    title: v.title,
                    subtitle: v.subtitle,
                    plays: v.plays,
                    msPlayed: v.ms,
                    trackID: v.trackID,
                    coverURLString: v.cover,
                    source: v.source
                )
            }

        let topArtists = artistAgg
            .filter { $0.value.plays > 0 || $0.value.ms >= 30_000 }
            .sorted { ($0.value.ms, $0.value.plays) > ($1.value.ms, $1.value.plays) }
            .prefix(20)
            .map { key, v in
                RankedListeningItem(
                    id: "art_\(key)",
                    title: v.title,
                    subtitle: "\(v.plays) reproducciones",
                    plays: v.plays,
                    msPlayed: v.ms,
                    trackID: nil,
                    coverURLString: v.cover,
                    source: v.source
                )
            }

        let topAlbums = albumAgg
            .filter { $0.value.plays > 0 || $0.value.ms >= 30_000 }
            .sorted { ($0.value.ms, $0.value.plays) > ($1.value.ms, $1.value.plays) }
            .prefix(20)
            .map { key, v in
                RankedListeningItem(
                    id: "alb_\(key)",
                    title: v.title,
                    subtitle: v.subtitle,
                    plays: v.plays,
                    msPlayed: v.ms,
                    trackID: nil,
                    coverURLString: v.cover,
                    source: v.source
                )
            }

        let denom = max(1, totalPlays + totalSkipped)
        return ListeningStatsSnapshot(
            totalPlays: totalPlays,
            totalSkipped: totalSkipped,
            totalMsPlayed: totalMs,
            uniqueArtists: uniqueArtistsSet.count,
            uniqueTracks: uniqueTracksSet.count,
            completionRate: totalPlays > 0 ? Double(totalCompleted) / Double(totalPlays) : 0,
            skipRate: (totalPlays + totalSkipped) > 0 ? Double(totalSkipped) / Double(denom) : 0,
            currentStreakDays: curStreak,
            longestStreakDays: maxStreak,
            peakTimeSlotLabel: peakLabel,
            sourceCounts: sourceCounts,
            topTracks: Array(topTracks),
            topArtists: Array(topArtists),
            topAlbums: Array(topAlbums)
        )
    }

    private static func computeStreaks(days: Set<Date>, calendar: Calendar) -> (current: Int, longest: Int) {
        guard !days.isEmpty else { return (0, 0) }
        let sorted = days.sorted()
        var longest = 1
        var run = 1
        for i in 1..<sorted.count {
            let diff = calendar.dateComponents([.day], from: sorted[i - 1], to: sorted[i]).day ?? 0
            if diff == 1 {
                run += 1
                if run > longest { longest = run }
            } else if diff > 1 {
                run = 1
            }
        }
        let today = calendar.startOfDay(for: Date())
        guard let lastDay = sorted.last else { return (0, longest) }
        let daysSinceLast = calendar.dateComponents([.day], from: lastDay, to: today).day ?? 99
        if daysSinceLast > 1 {
            return (0, longest)
        }
        var current = 1
        var idx = sorted.count - 1
        while idx > 0 {
            let diff = calendar.dateComponents([.day], from: sorted[idx - 1], to: sorted[idx]).day ?? 0
            if diff == 1 {
                current += 1
                idx -= 1
            } else {
                break
            }
        }
        return (current, longest)
    }

    // MARK: - Portable Export (JSON & CSV)

    func makeExportJSONData() -> Data {
        let envelope = BabydollHistoryExportEnvelope(
            format: "babydoll_listening_history",
            version: 1,
            exportedAt: Date(),
            eventCount: events.count,
            events: events.sorted { $0.timestamp < $1.timestamp }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(envelope)) ?? Data("{}".utf8)
    }

    func makeExportCSVData() -> Data {
        let iso = ISO8601DateFormatter()
        var lines: [String] = [
            "timestamp,title,artist,album,ms_played,track_duration_ms,source,qualified_play,completed,skipped,track_id"
        ]
        for ev in events.sorted(by: { $0.timestamp < $1.timestamp }) {
            let row = [
                csvEscape(iso.string(from: ev.timestamp)),
                csvEscape(ev.title),
                csvEscape(ev.artist),
                csvEscape(ev.album),
                "\(ev.msPlayed)",
                "\(ev.trackDurationMs)",
                csvEscape(ev.source.rawValue),
                ev.qualifiedPlay ? "1" : "0",
                ev.completed ? "1" : "0",
                ev.skipped ? "1" : "0",
                csvEscape(ev.trackID)
            ].joined(separator: ",")
            lines.append(row)
        }
        return Data(lines.joined(separator: "\n").utf8)
    }

    func writeTempExportFile(format: String) -> URL? {
        let dir = FileManager.default.temporaryDirectory
        let stamp = Int(Date().timeIntervalSince1970)
        if format == "csv" {
            let url = dir.appendingPathComponent("BabydollMusic-Historial-\(stamp).csv")
            try? makeExportCSVData().write(to: url, options: .atomic)
            return url
        } else {
            let url = dir.appendingPathComponent("BabydollMusic-Historial-\(stamp).json")
            try? makeExportJSONData().write(to: url, options: .atomic)
            return url
        }
    }

    private func csvEscape(_ s: String) -> String {
        if s.contains(",") || s.contains("\"") || s.contains("\n") || s.contains("\r") {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }

    // MARK: - Unified Import (Spotify JSON/ZIP, Apple Music CSV/ZIP, Babydoll JSON)

    func importFiles(urls: [URL]) async -> ListeningImportSummary {
        isImporting = true
        defer { isImporting = false }

        var rawFiles: [(name: String, data: Data)] = []
        var summary = ListeningImportSummary()

        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let lowerName = url.lastPathComponent.lowercased()
                if lowerName.hasSuffix(".zip") {
                    let extracted = await Task.detached(priority: .userInitiated) {
                        Self.extractMusicFilesFromZip(data: data)
                    }.value
                    if extracted.isEmpty {
                        summary.errors.append("No se encontraron archivos JSON/CSV compatibles en \(url.lastPathComponent).")
                    } else {
                        rawFiles.append(contentsOf: extracted)
                    }
                } else {
                    rawFiles.append((url.lastPathComponent, data))
                }
            } catch {
                summary.errors.append("No se pudo leer \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }

        // Parse off main actor for smooth UI
        let parsed = await Task.detached(priority: .userInitiated) {
            Self.parseImportedRawFiles(rawFiles)
        }.value

        summary.skippedInvalidCount += parsed.invalidCount
        summary.detectedSources.formUnion(parsed.sources)
        summary.errors.append(contentsOf: parsed.errors)

        var newEvents: [ListeningEvent] = []
        for ev in parsed.events {
            if eventIDs.contains(ev.id) {
                summary.duplicateCount += 1
            } else {
                eventIDs.insert(ev.id)
                newEvents.append(ev)
                summary.importedCount += 1
            }
        }

        if !newEvents.isEmpty {
            events.append(contentsOf: newEvents)
            events.sort { $0.timestamp < $1.timestamp }
            revision += 1
            scheduleSave()
            // Feed imported qualified plays into RecommendationEngine so the algorithm learns immediately
            RecommendationEngine.shared.ingestImportedEvents(newEvents)
        }

        return summary
    }

    private struct ParsedBatch: Sendable {
        var events: [ListeningEvent] = []
        var invalidCount: Int = 0
        var sources: Set<String> = []
        var errors: [String] = []
    }

    private nonisolated static func parseImportedRawFiles(_ files: [(name: String, data: Data)]) -> ParsedBatch {
        var batch = ParsedBatch()
        // Collect Apple Music artist lookup map from companion files first
        var appleArtistByTrack: [String: String] = [:]
        var applePlayActivityCSVs: [Data] = []

        for file in files {
            let lower = file.name.lowercased()
            if lower.hasSuffix(".json") {
                if lower.contains("library tracks") {
                    mergeAppleLibraryTracksJSON(data: file.data, into: &appleArtistByTrack)
                } else if let babydollEvents = tryParseBabydollJSON(data: file.data) {
                    batch.events.append(contentsOf: babydollEvents)
                    batch.sources.insert("Babydoll Backup")
                } else if let spotifyResult = tryParseSpotifyJSON(data: file.data) {
                    batch.events.append(contentsOf: spotifyResult.events)
                    batch.invalidCount += spotifyResult.invalid
                    if !spotifyResult.events.isEmpty {
                        batch.sources.insert("Spotify")
                    }
                }
            } else if lower.hasSuffix(".csv") {
                if lower.contains("play activity") {
                    applePlayActivityCSVs.append(file.data)
                } else if lower.contains("daily tracks") || lower.contains("recently played") || lower.contains("track play history") {
                    mergeAppleCompanionCSV(data: file.data, into: &appleArtistByTrack)
                } else if lower.contains("babydoll") || isBabydollCSV(data: file.data) {
                    let res = parseBabydollCSV(data: file.data)
                    batch.events.append(contentsOf: res.events)
                    batch.invalidCount += res.invalid
                    if !res.events.isEmpty { batch.sources.insert("Babydoll Backup") }
                } else {
                    // Fallback: inspect CSV header
                    let text = String(decoding: file.data.prefix(600), as: UTF8.self).lowercased()
                    if text.contains("play duration milliseconds") || text.contains("song name") {
                        applePlayActivityCSVs.append(file.data)
                    }
                }
            }
        }

        for csvData in applePlayActivityCSVs {
            let res = parseApplePlayActivityCSV(data: csvData, artistLookup: appleArtistByTrack)
            batch.events.append(contentsOf: res.events)
            batch.invalidCount += res.invalid
            if !res.events.isEmpty {
                batch.sources.insert("Apple Music")
            }
        }

        return batch
    }

    // MARK: - Babydoll JSON/CSV Parsers

    private nonisolated static func tryParseBabydollJSON(data: Data) -> [ListeningEvent]? {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let env = try? dec.decode(BabydollHistoryExportEnvelope.self, from: data),
              env.format == "babydoll_listening_history" else { return nil }
        return env.events.map { ev in
            ListeningEvent(
                id: ev.id,
                trackID: ev.trackID,
                title: ev.title,
                artist: ev.artist,
                album: ev.album,
                timestamp: ev.timestamp,
                msPlayed: ev.msPlayed,
                trackDurationMs: ev.trackDurationMs,
                source: ev.source,
                qualifiedPlay: ev.qualifiedPlay,
                completed: ev.completed,
                skipped: ev.skipped,
                coverURLString: ev.coverURLString
            )
        }
    }

    private nonisolated static func isBabydollCSV(data: Data) -> Bool {
        let head = String(decoding: data.prefix(300), as: UTF8.self).lowercased()
        return head.hasPrefix("timestamp,title,artist,album,ms_played")
    }

    private nonisolated static func parseBabydollCSV(data: Data) -> (events: [ListeningEvent], invalid: Int) {
        let text = String(decoding: data, as: UTF8.self)
        let rows = parseCSVRows(text)
        guard rows.count > 1 else { return ([], 0) }
        let iso = ISO8601DateFormatter()
        var out: [ListeningEvent] = []
        var invalid = 0
        for row in rows.dropFirst() {
            guard row.count >= 11, let date = iso.date(from: row[0]) else {
                invalid += 1
                continue
            }
            let title = row[1]
            let artist = row[2]
            let album = row[3]
            let ms = Int(row[4]) ?? 0
            let dur = Int(row[5]) ?? 0
            let src = ListeningSource(rawValue: row[6]) ?? .babydollImport
            let qualified = row[7] == "1"
            let completed = row[8] == "1"
            let skipped = row[9] == "1"
            let trackID = row[10]
            let id = ListeningEvent.makeFingerprint(source: src, timestamp: date, artist: artist, title: title)
            out.append(ListeningEvent(
                id: id, trackID: trackID, title: title, artist: artist, album: album,
                timestamp: date, msPlayed: ms, trackDurationMs: dur, source: src,
                qualifiedPlay: qualified, completed: completed, skipped: skipped, coverURLString: nil
            ))
        }
        return (out, invalid)
    }

    // MARK: - Spotify JSON Parser (Extended Streaming History + 1-year Account Data)

    private nonisolated static func tryParseSpotifyJSON(data: Data) -> (events: [ListeningEvent], invalid: Int)? {
        guard let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return nil
        }
        let isoWithFrac = ISO8601DateFormatter()
        isoWithFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let iso = ISO8601DateFormatter()
        let acctDF = DateFormatter()
        acctDF.locale = Locale(identifier: "en_US_POSIX")
        acctDF.timeZone = TimeZone(secondsFromGMT: 0)
        acctDF.dateFormat = "yyyy-MM-dd HH:mm"

        var out: [ListeningEvent] = []
        var invalid = 0
        for item in arr {
            // Extended Streaming History format
            if let tsStr = item["ts"] as? String {
                guard let title = (item["master_metadata_track_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !title.isEmpty else {
                    // Podcast or non-music item
                    continue
                }
                let artist = (item["master_metadata_album_artist_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let album = (item["master_metadata_album_album_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let ms = (item["ms_played"] as? Int) ?? Int((item["ms_played"] as? Double) ?? 0)
                guard ms >= 2_000, let date = isoWithFrac.date(from: tsStr) ?? iso.date(from: tsStr) else {
                    invalid += 1
                    continue
                }
                let reasonEnd = (item["reason_end"] as? String)?.lowercased() ?? ""
                let explicitlySkipped = (item["skipped"] as? Bool) ?? (reasonEnd == "fwdbtn")
                let qualified = ms >= 30_000
                let completed = reasonEnd == "trackdone"
                let skipped = explicitlySkipped && !qualified
                let trackURI = (item["spotify_track_uri"] as? String) ?? "sp_\(ListeningEvent.normalizeKey(artist))_\(ListeningEvent.normalizeKey(title))"
                let id = ListeningEvent.makeFingerprint(source: .spotifyImport, timestamp: date, artist: artist, title: title)
                out.append(ListeningEvent(
                    id: id, trackID: trackURI, title: title, artist: artist, album: album,
                    timestamp: date, msPlayed: ms, trackDurationMs: 0, source: .spotifyImport,
                    qualifiedPlay: qualified, completed: completed, skipped: skipped, coverURLString: nil
                ))
            } else if let endStr = item["endTime"] as? String {
                // 1-year Account Data format
                guard let title = (item["trackName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !title.isEmpty else {
                    invalid += 1
                    continue
                }
                let artist = (item["artistName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let ms = (item["msPlayed"] as? Int) ?? Int((item["msPlayed"] as? Double) ?? 0)
                guard ms >= 2_000, let date = acctDF.date(from: endStr) else {
                    invalid += 1
                    continue
                }
                let qualified = ms >= 30_000
                let id = ListeningEvent.makeFingerprint(source: .spotifyImport, timestamp: date, artist: artist, title: title)
                let trackID = "sp_\(ListeningEvent.normalizeKey(artist))_\(ListeningEvent.normalizeKey(title))"
                out.append(ListeningEvent(
                    id: id, trackID: trackID, title: title, artist: artist, album: "",
                    timestamp: date, msPlayed: ms, trackDurationMs: 0, source: .spotifyImport,
                    qualifiedPlay: qualified, completed: false, skipped: !qualified, coverURLString: nil
                ))
            }
        }
        return (out, invalid)
    }

    // MARK: - Apple Music CSV/JSON Parsers

    private nonisolated static func mergeAppleLibraryTracksJSON(data: Data, into lookup: inout [String: String]) {
        guard let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return }
        for item in arr {
            guard let title = (item["Title"] as? String) ?? (item["Song Name"] as? String),
                  let artist = (item["Artist"] as? String),
                  !title.isEmpty, !artist.isEmpty else { continue }
            lookup[ListeningEvent.normalizeKey(title)] = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private nonisolated static func mergeAppleCompanionCSV(data: Data, into lookup: inout [String: String]) {
        let text = String(decoding: data, as: UTF8.self)
        let rows = parseCSVRows(text)
        guard rows.count > 1 else { return }
        let header = rows[0].map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let descIdx = header.firstIndex(where: { $0.contains("track description") || $0.contains("track name") }) else { return }
        for row in rows.dropFirst() where descIdx < row.count {
            let desc = row[descIdx]
            // Format is typically "Artist - Song Title"
            let parts = desc.components(separatedBy: " - ")
            if parts.count >= 2 {
                let artist = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let title = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespacesAndNewlines)
                if !artist.isEmpty && !title.isEmpty {
                    lookup[ListeningEvent.normalizeKey(title)] = artist
                }
            }
        }
    }

    private nonisolated static func parseApplePlayActivityCSV(
        data: Data,
        artistLookup: [String: String]
    ) -> (events: [ListeningEvent], invalid: Int) {
        let text = String(decoding: data, as: UTF8.self)
        let rows = parseCSVRows(text)
        guard rows.count > 1 else { return ([], 0) }
        let header = rows[0].map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }

        func col(_ names: [String]) -> Int? {
            header.firstIndex { h in names.contains { h == $0 || h.contains($0) } }
        }

        guard let songIdx = col(["song name", "content name", "title"]),
              let tsIdx = col(["event start timestamp", "event end timestamp", "event received timestamp"]),
              let msIdx = col(["play duration milliseconds"]) else {
            return ([], rows.count - 1)
        }
        let artistIdx = col(["artist name"])
        let albumIdx = col(["container name", "album name"])
        let durIdx = col(["media duration in milliseconds"])
        let reasonIdx = col(["event reason hint type", "end reason type"])
        let eventTypeIdx = col(["event type"])

        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let iso = ISO8601DateFormatter()

        // Group contiguous pause/resume segments of the same song within 10 minutes
        struct Segment {
            var title: String
            var artist: String
            var album: String
            var timestamp: Date
            var msPlayed: Int
            var trackDurationMs: Int
            var skipped: Bool
            var completed: Bool
        }
        var segments: [Segment] = []
        var invalid = 0

        for row in rows.dropFirst() {
            guard songIdx < row.count, tsIdx < row.count, msIdx < row.count else { continue }
            if let etIdx = eventTypeIdx, etIdx < row.count {
                let et = row[etIdx].uppercased()
                if et.contains("SCRUB") || et.contains("LYRIC") { continue }
            }
            let title = row[songIdx].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            let ms = Int(Double(row[msIdx].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0)
            guard ms >= 2_000 else { continue }
            let tsStr = row[tsIdx].trimmingCharacters(in: .whitespacesAndNewlines)
            guard let date = isoFrac.date(from: tsStr) ?? iso.date(from: tsStr) else {
                invalid += 1
                continue
            }

            let rawArtist = (artistIdx.flatMap { $0 < row.count ? row[$0] : nil } ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let artist = rawArtist.isEmpty ? (artistLookup[ListeningEvent.normalizeKey(title)] ?? "") : rawArtist
            let album = (albumIdx.flatMap { $0 < row.count ? row[$0] : nil } ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let dur = durIdx.flatMap { $0 < row.count ? Int(Double(row[$0]) ?? 0) : nil } ?? 0
            let reason = (reasonIdx.flatMap { $0 < row.count ? row[$0] : nil } ?? "").uppercased()
            let completed = reason.contains("NATURAL_END") || (dur > 0 && Double(ms) >= Double(dur) * 0.85)
            let skipped = reason.contains("SKIP") || reason.contains("FORWARD")

            if let last = segments.last,
               ListeningEvent.normalizeKey(last.title) == ListeningEvent.normalizeKey(title),
               abs(date.timeIntervalSince(last.timestamp)) < 600,
               !last.completed {
                var merged = last
                merged.msPlayed += ms
                merged.completed = completed || (merged.trackDurationMs > 0 && Double(merged.msPlayed) >= Double(merged.trackDurationMs) * 0.85)
                merged.skipped = skipped && !merged.completed
                segments[segments.count - 1] = merged
            } else {
                segments.append(Segment(
                    title: title, artist: artist, album: album, timestamp: date,
                    msPlayed: ms, trackDurationMs: dur, skipped: skipped, completed: completed
                ))
            }
        }

        let events = segments.map { seg -> ListeningEvent in
            let qualified = seg.msPlayed >= 30_000 || (seg.trackDurationMs > 0 && seg.msPlayed >= seg.trackDurationMs / 2)
            let id = ListeningEvent.makeFingerprint(source: .appleMusicImport, timestamp: seg.timestamp, artist: seg.artist, title: seg.title)
            let trackID = "am_\(ListeningEvent.normalizeKey(seg.artist))_\(ListeningEvent.normalizeKey(seg.title))"
            return ListeningEvent(
                id: id,
                trackID: trackID,
                title: seg.title,
                artist: seg.artist,
                album: seg.album,
                timestamp: seg.timestamp,
                msPlayed: seg.msPlayed,
                trackDurationMs: seg.trackDurationMs,
                source: .appleMusicImport,
                qualifiedPlay: qualified,
                completed: seg.completed,
                skipped: seg.skipped && !qualified,
                coverURLString: nil
            )
        }
        return (events, invalid)
    }

    // MARK: - RFC-4180 CSV Parser

    private nonisolated static func parseCSVRows(_ input: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        let chars = Array(input)
        var i = 0
        // Strip UTF-8 BOM if present
        if chars.first == "\u{FEFF}" { i = 1 }
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        field.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(c)
                }
            } else {
                if c == "\"" {
                    inQuotes = true
                } else if c == "," {
                    row.append(field)
                    field = ""
                } else if c == "\n" {
                    row.append(field)
                    rows.append(row)
                    row = []
                    field = ""
                } else if c == "\r" {
                    // skip CR; LF handles row end
                } else {
                    field.append(c)
                }
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }

    // MARK: - Minimal Pure-Swift ZIP Reader (Stored + Deflate via Compression)

    private nonisolated static func extractMusicFilesFromZip(data: Data) -> [(name: String, data: Data)] {
        let bytes = [UInt8](data)
        let count = bytes.count
        guard count >= 22 else { return [] }

        func readUInt16(_ offset: Int) -> UInt16 {
            guard offset + 2 <= count else { return 0 }
            return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        }
        func readUInt32(_ offset: Int) -> UInt32 {
            guard offset + 4 <= count else { return 0 }
            return UInt32(bytes[offset])
                | (UInt32(bytes[offset + 1]) << 8)
                | (UInt32(bytes[offset + 2]) << 16)
                | (UInt32(bytes[offset + 3]) << 24)
        }

        // Locate End of Central Directory (signature 0x06054b50)
        let minOffset = max(0, count - 65557)
        var eocdOffset: Int?
        var pos = count - 22
        while pos >= minOffset {
            if readUInt32(pos) == 0x06054b50 {
                eocdOffset = pos
                break
            }
            pos -= 1
        }
        guard let eocd = eocdOffset else { return [] }
        let totalEntries = Int(readUInt16(eocd + 10))
        let cdOffset = Int(readUInt32(eocd + 16))
        guard cdOffset >= 0 && cdOffset < count else { return [] }

        var results: [(name: String, data: Data)] = []
        var cursor = cdOffset
        let maxUncompressedBytes = 64 * 1024 * 1024 // 64 MB safety cap per entry

        for _ in 0..<totalEntries {
            guard cursor + 46 <= count, readUInt32(cursor) == 0x02014b50 else { break }
            let method = Int(readUInt16(cursor + 10))
            let compSize = Int(readUInt32(cursor + 20))
            let uncompSize = Int(readUInt32(cursor + 24))
            let nameLen = Int(readUInt16(cursor + 28))
            let extraLen = Int(readUInt16(cursor + 30))
            let commentLen = Int(readUInt16(cursor + 32))
            let localHeaderOffset = Int(readUInt32(cursor + 42))

            guard cursor + 46 + nameLen <= count else { break }
            let nameBytes = Array(bytes[(cursor + 46)..<(cursor + 46 + nameLen)])
            let entryName = String(decoding: nameBytes, as: UTF8.self)
            cursor += 46 + nameLen + extraLen + commentLen

            let lower = entryName.lowercased()
            // Only decompress JSON, CSV, or nested ZIPs from Spotify/Apple exports
            let wanted = lower.hasSuffix(".json") || lower.hasSuffix(".csv") || lower.hasSuffix(".zip")
            guard wanted, uncompSize > 0, uncompSize <= maxUncompressedBytes else { continue }
            guard localHeaderOffset + 30 <= count, readUInt32(localHeaderOffset) == 0x04034b50 else { continue }
            let localNameLen = Int(readUInt16(localHeaderOffset + 26))
            let localExtraLen = Int(readUInt16(localHeaderOffset + 28))
            let dataStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            guard dataStart + compSize <= count else { continue }

            let payload: Data?
            if method == 0 {
                payload = Data(bytes[dataStart..<(dataStart + compSize)])
            } else if method == 8 {
                let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: uncompSize)
                defer { dst.deallocate() }
                let decodedCount = bytes.withUnsafeBufferPointer { buf -> Int in
                    guard let base = buf.baseAddress else { return 0 }
                    return compression_decode_buffer(
                        dst, uncompSize,
                        base.advanced(by: dataStart), compSize,
                        nil, COMPRESSION_ZLIB
                    )
                }
                payload = decodedCount > 0 ? Data(bytes: dst, count: decodedCount) : nil
            } else {
                payload = nil
            }

            if let payload {
                if lower.hasSuffix(".zip") {
                    results.append(contentsOf: extractMusicFilesFromZip(data: payload))
                } else {
                    results.append((entryName, payload))
                }
            }
        }
        return results
    }

    // MARK: - Persistence

    private func loadFromDisk() {
        let url = Self.storeURL
        guard let data = try? Data(contentsOf: url) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let decoded = try? dec.decode([ListeningEvent].self, from: data) {
            events = decoded
            eventIDs = Set(decoded.map(\.id))
        }
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let snapshot = events
        let url = Self.storeURL
        let item = DispatchWorkItem {
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            guard let data = try? enc.encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
        saveWorkItem = item
        saveQueue.asyncAfter(deadline: .now() + 0.8, execute: item)
    }
}
