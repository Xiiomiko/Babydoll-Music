import Foundation
import Combine

/// Exact syllable timing inside a word (used by Apple Music TTML & LyricsPlus V2).
struct LyricSyllable: Identifiable, Equatable, Codable {
    let id: Int
    let start: Double
    let end: Double
    let charStart: Int
    let charCount: Int
}

struct LyricWord: Identifiable, Equatable, Codable {
    let id: Int
    /// Timestamp in seconds when the word begins.
    let time: Double
    /// Optional exact end timestamp in seconds (from TTML / LyricsPlus `time + duration`).
    let endTime: Double?
    let text: String
    /// Optional per-syllable sub-timings mapped onto character offsets in `text`.
    let syllables: [LyricSyllable]

    init(
        id: Int,
        time: Double,
        text: String,
        endTime: Double? = nil,
        syllables: [LyricSyllable] = []
    ) {
        self.id = id
        self.time = time
        self.endTime = endTime
        self.text = text
        self.syllables = syllables
    }

    /// Computes normalized 0...1 character-sweep progress at playback timestamp `current`.
    /// When real syllable sub-timings exist, the sweep pauses and accelerates per syllable
    /// exactly like Apple Music Sing.
    func sweepProgress(at current: Double, fallbackEnd: Double) -> Double {
        let clampedEnd = max(fallbackEnd, time + 0.08)
        if !syllables.isEmpty {
            let totalChars = max(1, text.count)
            if let first = syllables.first, current <= first.start { return 0.0 }
            if let last = syllables.last, current >= last.end { return 1.0 }
            for (idx, syl) in syllables.enumerated() {
                if current < syl.start {
                    if idx > 0 {
                        let prev = syllables[idx - 1]
                        return min(1.0, max(0.0, Double(prev.charStart + prev.charCount) / Double(totalChars)))
                    }
                    return 0.0
                }
                if current <= syl.end {
                    let frac = (current - syl.start) / max(0.03, syl.end - syl.start)
                    let pos = Double(syl.charStart) + min(1.0, max(0.0, frac)) * Double(syl.charCount)
                    return min(1.0, max(0.0, pos / Double(totalChars)))
                }
            }
            return 1.0
        }
        let raw = (current - time) / max(0.08, clampedEnd - time)
        return min(1.0, max(0.0, raw))
    }
}

struct LyricWordTiming {
    let word: String
    let start: Double
    let end: Double
    let sourceWord: LyricWord?

    func progress(at current: Double) -> Double {
        if let sourceWord {
            return sourceWord.sweepProgress(at: current, fallbackEnd: end)
        }
        let raw = (current - start) / max(0.08, end - start)
        return min(1.0, max(0.0, raw))
    }
}

struct LyricLine: Identifiable, Equatable, Codable {
    let id: Int
    /// Timestamp in seconds for synced lyrics; nil for plain unsynced lyrics.
    let time: Double?
    /// End timestamp in seconds (explicit from TTML/LyricsPlus, or next line's start time).
    let endTime: Double?
    let text: String
    /// Per-word timestamps parsed from TTML, LyricsPlus V2, or ELRC (`<mm:ss.xx>word`).
    let words: [LyricWord]
    /// True when `words` came from real word/syllable timestamps.
    let hasWordTimestamps: Bool
    /// True for Apple Music-style backing vocals / coros rendered smaller right under the main line.
    let isBackground: Bool
    /// True for secondary duet vocalists (`v2`, etc.) aligned to the trailing (right) side like Apple Music.
    let isOppositeAligned: Bool

    init(
        id: Int,
        time: Double?,
        endTime: Double?,
        text: String,
        words: [LyricWord],
        hasWordTimestamps: Bool,
        isBackground: Bool = false,
        isOppositeAligned: Bool = false
    ) {
        self.id = id
        self.time = time
        self.endTime = endTime
        self.text = text
        self.words = words
        self.hasWordTimestamps = hasWordTimestamps
        self.isBackground = isBackground
        self.isOppositeAligned = isOppositeAligned
    }

    /// Returns per-word start/end windows for smooth karaoke rendering.
    /// Uses real syllable/word timestamps when available; otherwise distributes timing evenly
    /// weighted by word length across `[time, endTime]`.
    func wordTimings(fallbackDuration: Double = 3.5) -> [(word: String, start: Double, end: Double)] {
        wordTimingEntries(fallbackDuration: fallbackDuration).map { (word: $0.word, start: $0.start, end: $0.end) }
    }

    /// True only when this line carries real per-syllable sub-timings (TTML / LyricsPlus).
    var hasSyllableTimestamps: Bool {
        hasWordTimestamps && words.contains { $0.syllables.count > 1 }
    }

    /// Rich word-timing entries carrying optional per-syllable sweep data.
    /// Returns empty when the line has no real word/syllable timestamps so line-synced
    /// lyrics render naturally line-by-line instead of being forced into fake sweeps.
    func wordTimingEntries(fallbackDuration: Double = 3.5) -> [LyricWordTiming] {
        guard hasWordTimestamps, !words.isEmpty else { return [] }
        let lineEnd = endTime ?? ((words.last?.endTime ?? words.last?.time ?? 0) + 1.2)
        return words.enumerated().map { idx, w in
            let nextStart = (idx + 1 < words.count) ? words[idx + 1].time : max(lineEnd, w.time + 0.45)
            let resolvedEnd: Double
            if let explicitEnd = w.endTime, explicitEnd > w.time + 0.04 {
                resolvedEnd = explicitEnd
            } else {
                resolvedEnd = max(nextStart, w.time + 0.12)
            }
            return LyricWordTiming(word: w.text, start: w.time, end: resolvedEnd, sourceWord: w)
        }
    }
}

enum LyricsProvider: String, CaseIterable, Identifiable {
    case lyricsPlus
    case unison
    case betterLyrics
    case biniLyrics
    case simpMusic
    case netease
    case kugou
    case qqMusic
    case lrclib
    case lyricsOvh

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .lyricsPlus:   return "LyricsPlus"
        case .unison:       return "Unison"
        case .betterLyrics: return "BetterLyrics"
        case .biniLyrics:   return "BiniLyrics"
        case .simpMusic:    return "SimpMusic"
        case .netease:      return "NetEase"
        case .kugou:        return "KuGou"
        case .qqMusic:      return "QQ Music"
        case .lrclib:       return "LRCLIB"
        case .lyricsOvh:    return "Lyrics.ovh"
        }
    }

    var systemIcon: String {
        switch self {
        case .lyricsPlus:   return "sparkles"
        case .unison:       return "waveform.path.ecg"
        case .betterLyrics: return "music.note.list"
        case .biniLyrics:   return "waveform.badge.mic"
        case .simpMusic:    return "play.rectangle.on.rectangle"
        case .netease:      return "globe"
        case .kugou:        return "music.mic"
        case .qqMusic:      return "music.note.tv"
        case .lrclib:       return "text.quote"
        case .lyricsOvh:    return "doc.plaintext"
        }
    }
}

enum LyricsState: Equatable {
    case idle
    case loading
    case loaded(lines: [LyricLine], isSynced: Bool, isELRC: Bool, isKaraokeForInstrumental: Bool)
    case instrumental
    case disabledForAlbum
    case notFound
}

// MARK: - API Models

private struct LRCLibRecord: Decodable {
    let id: Int?
    let trackName: String?
    let artistName: String?
    let albumName: String?
    let duration: Double?
    let instrumental: Bool?
    let plainLyrics: String?
    let syncedLyrics: String?
}

private struct LyricsPlusResponse: Decodable {
    let type: String?
    let metadata: LyricsPlusMetadata?
    let lyrics: [LyricsPlusLine]?
}

private struct LyricsPlusMetadata: Decodable {
    let source: String?
    let title: String?
    let trackName: String?
    let artist: String?
    let artistName: String?
    let album: String?
    let totalDuration: String?
    let duration: Double?
}

private struct LyricsPlusElement: Decodable {
    let singer: String?
    let key: String?
}

private struct LyricsPlusLine: Decodable {
    let time: Double?
    let duration: Double?
    let endTime: Double?
    let text: String?
    let syllabus: [LyricsPlusToken]?
    let words: [LyricsPlusToken]?
    let element: LyricsPlusElement?
    let agent: String?
}

private struct LyricsPlusToken: Decodable {
    let time: Double?
    let duration: Double?
    let endTime: Double?
    let text: String?
    let isBackground: Bool?
}

private struct BiniLyricsResponse: Decodable {
    let results: [BiniLyricsResult]?
}

private struct BiniLyricsResult: Decodable {
    let trackName: String?
    let title: String?
    let name: String?
    let artistName: String?
    let artist: String?
    let albumName: String?
    let album: String?
    let duration: Double?
    let durationMs: Double?
    let lyricsUrl: String?
    let ttml: String?
}

@MainActor
final class LyricsService: ObservableObject {
    static let shared = LyricsService()

    private var cache: [String: LyricsState] = [:]

    @Published private(set) var activeProviderByTrack: [String: LyricsProvider] = [:]
    @Published private(set) var providerResultsByTrack: [String: [LyricsProvider: LyricsState]] = [:]
    @Published private(set) var revision: Int = 0

    func activeProvider(for trackID: String) -> LyricsProvider? {
        activeProviderByTrack[trackID]
    }

    func cachedProviderResult(for trackID: String, provider: LyricsProvider) -> LyricsState? {
        providerResultsByTrack[trackID]?[provider]
    }

    private func recordProviderResult(trackID: String, provider: LyricsProvider, state: LyricsState, setActive: Bool) {
        var dict = providerResultsByTrack[trackID] ?? [:]
        dict[provider] = state
        providerResultsByTrack[trackID] = dict
        if setActive {
            activeProviderByTrack[trackID] = provider
        }
    }
    private let session: URLSession

    private final class TransientErrorFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        func mark() {
            lock.lock()
            flag = true
            lock.unlock()
        }
        var hadError: Bool {
            lock.lock()
            defer { lock.unlock() }
            return flag
        }
    }

    @TaskLocal private static var currentTransientErrorFlag: TransientErrorFlag?

    private func trackedData(from url: URL) async throws -> (Data, URLResponse) {
        do {
            let result = try await session.data(from: url)
            if let http = result.1 as? HTTPURLResponse, (500...599).contains(http.statusCode) {
                Self.currentTransientErrorFlag?.mark()
            }
            return result
        } catch {
            if let urlError = error as? URLError, urlError.code != .cancelled {
                Self.currentTransientErrorFlag?.mark()
            }
            throw error
        }
    }

    private func trackedData(for request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            let result = try await session.data(for: request)
            if let http = result.1 as? HTTPURLResponse, (500...599).contains(http.statusCode) {
                Self.currentTransientErrorFlag?.mark()
            }
            return result
        } catch {
            if let urlError = error as? URLError, urlError.code != .cancelled {
                Self.currentTransientErrorFlag?.mark()
            }
            throw error
        }
    }
    private let syncOffsetsKey = "bm.lyrics.syncOffsets.v1"
    @Published private(set) var syncOffsets: [String: Double] = [:]

    func syncOffset(for trackID: String) -> Double {
        syncOffsets[trackID] ?? 0.0
    }

    func adjustSyncOffset(by delta: Double, for trackID: String) {
        let raw = (syncOffsets[trackID] ?? 0.0) + delta
        let updated = min(15.0, max(-15.0, (raw * 10.0).rounded() / 10.0))
        if abs(updated) < 0.01 {
            syncOffsets.removeValue(forKey: trackID)
        } else {
            syncOffsets[trackID] = updated
        }
        UserDefaults.standard.set(syncOffsets, forKey: syncOffsetsKey)
    }

    func resetSyncOffset(for trackID: String) {
        syncOffsets.removeValue(forKey: trackID)
        UserDefaults.standard.set(syncOffsets, forKey: syncOffsetsKey)
    }

    func clearCache(for trackID: String) {
        cache.removeValue(forKey: trackID)
    }

    /// Mirrors for LyricsPlus V2 (Apple Music–style syllable/word-synced JSON, no API key required).
    private static let lyricsPlusMirrors: [String] = [
        "https://lyricsplus.binimum.org"
    ]

    /// BiniLyrics serves Apple Music TTML files directly by metadata.
    private static let biniLyricsEndpoint = "https://lyrics-api.binimum.org/getLyrics"

    /// BetterLyrics API serves Apple Music-format TTML (word/syllable timing) by metadata.
    private static let betterLyricsEndpoints: [String] = []

    /// SimpMusic Lyrics API serves synced LRC/rich-sync lyrics by YouTube video ID or text search.
    private static let simpMusicBaseURL = "https://api-lyrics.simpmusic.org/v1"
    private static let simpMusicEnabled = false

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.httpAdditionalHeaders = [
            "User-Agent": "BabydollMusic-iOS/1.0 (https://babydollmusic.app)"
        ]
        self.session = URLSession(configuration: config)
        if let saved = UserDefaults.standard.dictionary(forKey: syncOffsetsKey) as? [String: Double] {
            self.syncOffsets = saved
        }
    }

    func cachedLyrics(for trackID: String) -> LyricsState? {
        cache[trackID]
    }

    // MARK: - Offline Lyrics Storage (synced word/syllable JSON + manual sync offset)

    private struct OfflineLyricsPayload: Codable {
        let lines: [LyricLine]
        let isSynced: Bool
        let isELRC: Bool
        let isKaraokeForInstrumental: Bool
        let syncOffset: Double?
    }

    private var offlineLyricsFolderURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("Babydoll Downloads", isDirectory: true)
            .appendingPathComponent(".lyrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func sanitizedLyricsFileName(for trackID: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let clean = trackID.components(separatedBy: forbidden).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (clean.isEmpty ? "track" : clean) + ".lyrics.json"
    }

    private func offlineLyricsURL(for trackID: String) -> URL {
        offlineLyricsFolderURL.appendingPathComponent(sanitizedLyricsFileName(for: trackID))
    }

    func hasOfflineLyrics(for trackID: String) -> Bool {
        FileManager.default.fileExists(atPath: offlineLyricsURL(for: trackID).path)
    }

    func saveOfflineLyrics(_ state: LyricsState, for trackID: String) {
        guard case let .loaded(lines, isSynced, isELRC, isKaraokeForInstrumental) = state, !lines.isEmpty else {
            return
        }
        let payload = OfflineLyricsPayload(
            lines: lines,
            isSynced: isSynced,
            isELRC: isELRC,
            isKaraokeForInstrumental: isKaraokeForInstrumental,
            syncOffset: syncOffsets[trackID]
        )
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: offlineLyricsURL(for: trackID), options: .atomic)
        }
    }

    func loadOfflineLyrics(for trackID: String) -> LyricsState? {
        let url = offlineLyricsURL(for: trackID)
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(OfflineLyricsPayload.self, from: data),
              !payload.lines.isEmpty else {
            return nil
        }
        if let savedOffset = payload.syncOffset, syncOffsets[trackID] == nil, abs(savedOffset) >= 0.01 {
            syncOffsets[trackID] = savedOffset
            UserDefaults.standard.set(syncOffsets, forKey: syncOffsetsKey)
        }
        return .loaded(
            lines: payload.lines,
            isSynced: payload.isSynced,
            isELRC: payload.isELRC,
            isKaraokeForInstrumental: payload.isKaraokeForInstrumental
        )
    }

    func deleteOfflineLyrics(for trackID: String) {
        let url = offlineLyricsURL(for: trackID)
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - Caches Disk Storage (solo letras encontradas, nunca .notFound)

    private struct CachedLyricsPayload: Codable {
        let lines: [LyricLine]
        let isSynced: Bool
        let isELRC: Bool
        let isKaraokeForInstrumental: Bool
        let providerRawValue: String?
    }

    private var diskLyricsCacheFolderURL: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = caches.appendingPathComponent("BabydollLyricsCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func diskLyricsCacheURL(for trackID: String) -> URL {
        diskLyricsCacheFolderURL.appendingPathComponent(sanitizedLyricsFileName(for: trackID))
    }

    private func saveDiskCachedLyrics(_ state: LyricsState, provider: LyricsProvider?, for trackID: String) {
        guard case let .loaded(lines, isSynced, isELRC, isKaraokeForInstrumental) = state, !lines.isEmpty else {
            return
        }
        let payload = CachedLyricsPayload(
            lines: lines,
            isSynced: isSynced,
            isELRC: isELRC,
            isKaraokeForInstrumental: isKaraokeForInstrumental,
            providerRawValue: provider?.rawValue
        )
        let url = diskLyricsCacheURL(for: trackID)
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(payload) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func loadDiskCachedLyrics(for trackID: String) -> (state: LyricsState, provider: LyricsProvider?)? {
        let url = diskLyricsCacheURL(for: trackID)
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(CachedLyricsPayload.self, from: data),
              !payload.lines.isEmpty else {
            return nil
        }
        let state: LyricsState = .loaded(
            lines: payload.lines,
            isSynced: payload.isSynced,
            isELRC: payload.isELRC,
            isKaraokeForInstrumental: payload.isKaraokeForInstrumental
        )
        let provider = payload.providerRawValue.flatMap { LyricsProvider(rawValue: $0) }
        return (state, provider)
    }

    private func deleteDiskCachedLyrics(for trackID: String) {
        try? FileManager.default.removeItem(at: diskLyricsCacheURL(for: trackID))
    }

    func fetchLyrics(for track: PlayableTrack, duration: Double) async -> LyricsState {
        if let existing = cache[track.id] {
            return existing
        }

        if let offline = loadOfflineLyrics(for: track.id) {
            cache[track.id] = offline
            return offline
        }

        if let disk = loadDiskCachedLyrics(for: track.id) {
            cache[track.id] = disk.state
            if let provider = disk.provider {
                activeProviderByTrack[track.id] = provider
                recordProviderResult(trackID: track.id, provider: provider, state: disk.state, setActive: true)
            }
            return disk.state
        }

        if Self.isLyricsDisabledAlbum(track.collectionTitle) {
            cache[track.id] = .disabledForAlbum
            return .disabledForAlbum
        }

        let isInstrumentalTrack = Self.isInstrumentalTitle(track.title)
        let isLiveOrTimingVariant = Self.isLiveOrTimingVariantTitle(track.title)
        let isAlternateTrack = Self.isAlternateVersionTitle(track.title)
        let isYouTubeTrack = (track.code == "yt")
        let hasKnownDuration = duration > 10
        let allowDurationConstraint = !isInstrumentalTrack && (!isAlternateTrack || isLiveOrTimingVariant) && (!isYouTubeTrack || hasKnownDuration)
        let maxDurationDelta: Double = isLiveOrTimingVariant ? 3.5 : (isYouTubeTrack ? 12.0 : 8.0)

        let sanitizedTitle = Self.sanitizeForSearch(track.title)
        let cleanTitle = Self.cleanTrackTitle(sanitizedTitle)
        let exactTitle = Self.restoreContractions(cleanTitle)
        let searchPrimaryTitle = isLiveOrTimingVariant ? sanitizedTitle : exactTitle
        let artistCandidates = Self.artistCandidates(Self.sanitizeForSearch(track.artist))
        let primaryArtist = artistCandidates.first ?? ""
        let rawCleanAlbum = Self.sanitizeForSearch(track.collectionTitle)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAlbum: String = {
            if isYouTubeTrack {
                let lower = rawCleanAlbum.lowercased()
                if lower == "youtube music" || lower == "youtube" || lower == "canción" || lower == "cancion" || lower == "song" || lower == "video" || lower == "vídeo" || lower == "álbum" || lower == "album" || lower == "sencillo" || lower == "single" {
                    return ""
                }
            }
            return rawCleanAlbum
        }()

        guard !exactTitle.isEmpty, !primaryArtist.isEmpty else {
            cache[track.id] = .notFound
            return .notFound
        }

        let errorFlag = TransientErrorFlag()
        let priorityOrder: [LyricsProvider] = [
            .lyricsPlus, .unison, .betterLyrics, .biniLyrics, .simpMusic, .netease, .lrclib
        ]
        let preferredProvider = priorityOrder[0]

        var collectedResults: [LyricsProvider: LyricsState] = [:]

        await Self.$currentTransientErrorFlag.withValue(errorFlag) {
            // Consulta los proveedores principales en paralelo respetando el orden de preferencia
            await withTaskGroup(of: (LyricsProvider, LyricsState?).self) { group in
                group.addTask {
                    let s = await self.fetchFromLyricsPlus(
                        title: searchPrimaryTitle,
                        artist: primaryArtist,
                        artistCandidates: artistCandidates,
                        album: allowDurationConstraint ? cleanAlbum : "",
                        duration: allowDurationConstraint ? duration : 0,
                        enforceDuration: allowDurationConstraint,
                        isKaraokeForInstrumental: isInstrumentalTrack,
                        requireLiveMatch: isLiveOrTimingVariant,
                        maxDurationDelta: maxDurationDelta
                    )
                    return (.lyricsPlus, s)
                }
                group.addTask {
                    let s = await self.fetchFromUnison(
                        track: track,
                        duration: duration,
                        isKaraokeForInstrumental: isInstrumentalTrack
                    )
                    return (.unison, s)
                }
                group.addTask {
                    let s = await self.fetchFromBetterLyrics(
                        title: searchPrimaryTitle,
                        artist: primaryArtist,
                        album: allowDurationConstraint ? cleanAlbum : "",
                        duration: allowDurationConstraint ? duration : 0,
                        isKaraokeForInstrumental: isInstrumentalTrack
                    )
                    return (.betterLyrics, s)
                }
                group.addTask {
                    let s = await self.fetchFromBiniLyrics(
                        title: searchPrimaryTitle,
                        artist: primaryArtist,
                        artistCandidates: artistCandidates,
                        album: allowDurationConstraint ? cleanAlbum : "",
                        duration: allowDurationConstraint ? duration : 0,
                        enforceDuration: allowDurationConstraint,
                        isKaraokeForInstrumental: isInstrumentalTrack,
                        requireLiveMatch: isLiveOrTimingVariant,
                        maxDurationDelta: maxDurationDelta
                    )
                    return (.biniLyrics, s)
                }
                group.addTask {
                    let s = await self.fetchFromSimpMusic(
                        track: track,
                        title: searchPrimaryTitle,
                        artist: primaryArtist,
                        duration: duration,
                        isKaraokeForInstrumental: isInstrumentalTrack
                    )
                    return (.simpMusic, s)
                }
                group.addTask {
                    let s = await self.fetchFromNetEase(
                        title: searchPrimaryTitle,
                        artist: primaryArtist,
                        artistCandidates: artistCandidates,
                        duration: allowDurationConstraint ? duration : 0,
                        isKaraokeForInstrumental: isInstrumentalTrack
                    )
                    return (.netease, s)
                }
                group.addTask {
                    if let exact = await self.fetchExact(
                        artist: primaryArtist,
                        title: searchPrimaryTitle,
                        album: allowDurationConstraint ? cleanAlbum : "",
                        duration: allowDurationConstraint ? duration : 0
                    ) {
                        let state = await Self.buildState(from: exact, isKaraokeForInstrumental: isInstrumentalTrack)
                        if case .loaded = state {
                            return (.lrclib, state)
                        }
                    }
                    return (.lrclib, nil)
                }

                for await (provider, maybeState) in group {
                    if Task.isCancelled {
                        group.cancelAll()
                        return
                    }
                    if let state = maybeState, case .loaded = state {
                        collectedResults[provider] = state
                        self.recordProviderResult(trackID: track.id, provider: provider, state: state, setActive: false)
                        // Si llegó letra por sílabas del proveedor preferido, cancela el resto de inmediato
                        if provider == preferredProvider,
                           case .loaded(_, _, let isELRC, _) = state, isELRC {
                            group.cancelAll()
                            break
                        }
                    }
                }
            }

            if Task.isCancelled { return }

            // Fallback estrictamente ordenado de búsqueda LRCLib si no hubo resultado aún
            if collectedResults.isEmpty && !Task.isCancelled {
                var searchQueries: [String] = []
                searchQueries.append("\(primaryArtist) \(searchPrimaryTitle)")
                if searchPrimaryTitle != exactTitle {
                    searchQueries.append("\(primaryArtist) \(exactTitle)")
                }
                if cleanTitle != exactTitle {
                    searchQueries.append("\(primaryArtist) \(cleanTitle)")
                }
                var seenQueries = Set<String>()
                searchQueries = searchQueries.filter { seenQueries.insert($0.lowercased()).inserted }

                for q in searchQueries {
                    if Task.isCancelled { return }
                    let trimmed = q.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    if let best = await self.searchStrictMatch(
                        query: trimmed,
                        cleanTitle: exactTitle,
                        rawTargetTitle: track.title,
                        expectedAlbum: cleanAlbum,
                        artistCandidates: artistCandidates,
                        targetDuration: duration,
                        enforceDuration: allowDurationConstraint,
                        preferVocalForKaraoke: isInstrumentalTrack || (isAlternateTrack && !isLiveOrTimingVariant),
                        requireLiveMatch: isLiveOrTimingVariant,
                        maxDurationDelta: maxDurationDelta
                    ) {
                        if Task.isCancelled { return }
                        let state = Self.buildState(from: best, isKaraokeForInstrumental: isInstrumentalTrack)
                        if case .loaded(_, let isSynced, _, _) = state {
                            collectedResults[.lrclib] = state
                            self.recordProviderResult(trackID: track.id, provider: .lrclib, state: state, setActive: false)
                            if isSynced { break }
                        }
                    }
                }
            }

            // Reintento sin corte de duración para pistas de YouTube Music
            if collectedResults.isEmpty && isYouTubeTrack && !Task.isCancelled {
                if let lpRelaxed = await self.fetchFromLyricsPlus(
                    title: exactTitle,
                    artist: primaryArtist,
                    artistCandidates: artistCandidates,
                    album: "",
                    duration: 0,
                    enforceDuration: false,
                    isKaraokeForInstrumental: false,
                    requireLiveMatch: false,
                    maxDurationDelta: maxDurationDelta
                ), !Task.isCancelled {
                    collectedResults[.lyricsPlus] = lpRelaxed
                    self.recordProviderResult(trackID: track.id, provider: .lyricsPlus, state: lpRelaxed, setActive: false)
                } else if !Task.isCancelled, let ttmlRelaxed = await self.fetchFromBiniLyrics(
                    title: exactTitle,
                    artist: primaryArtist,
                    artistCandidates: artistCandidates,
                    album: "",
                    duration: 0,
                    enforceDuration: false,
                    isKaraokeForInstrumental: false,
                    requireLiveMatch: false,
                    maxDurationDelta: maxDurationDelta
                ), !Task.isCancelled {
                    collectedResults[.biniLyrics] = ttmlRelaxed
                    self.recordProviderResult(trackID: track.id, provider: .biniLyrics, state: ttmlRelaxed, setActive: false)
                } else if !Task.isCancelled, let lrclibRelaxed = await self.searchStrictMatch(
                    query: "\(primaryArtist) \(exactTitle)",
                    cleanTitle: exactTitle,
                    rawTargetTitle: track.title,
                    expectedAlbum: "",
                    artistCandidates: artistCandidates,
                    targetDuration: 0,
                    enforceDuration: false,
                    preferVocalForKaraoke: false,
                    requireLiveMatch: false,
                    maxDurationDelta: maxDurationDelta
                ), !Task.isCancelled {
                    let state = Self.buildState(from: lrclibRelaxed, isKaraokeForInstrumental: false)
                    if case .loaded = state {
                        collectedResults[.lrclib] = state
                        self.recordProviderResult(trackID: track.id, provider: .lrclib, state: state, setActive: false)
                    }
                }
            }
        }

        // Nunca escribir cache, activeProvider ni disco si la tarea fue cancelada
        guard !Task.isCancelled else {
            return .notFound
        }

        // Selección respetando prioridad: 1) ELRC (sílabas), 2) sincronizada por líneas, 3) texto plano
        var bestELRC: (LyricsProvider, LyricsState)?
        var bestSynced: (LyricsProvider, LyricsState)?
        var bestPlain: (LyricsProvider, LyricsState)?

        for provider in priorityOrder {
            guard let state = collectedResults[provider],
                  case .loaded(_, let isSynced, let isELRC, _) = state else { continue }
            if isELRC && bestELRC == nil {
                bestELRC = (provider, state)
            } else if isSynced && bestSynced == nil {
                bestSynced = (provider, state)
            } else if bestPlain == nil {
                bestPlain = (provider, state)
            }
        }

        let hadTransientError = errorFlag.hadError

        if let (provider, state) = bestELRC {
            cache[track.id] = state
            activeProviderByTrack[track.id] = provider
            saveDiskCachedLyrics(state, provider: provider, for: track.id)
            return state
        }

        if let (provider, state) = bestSynced ?? bestPlain {
            // No guardar como definitiva una letra solo por líneas si hubo errores transitorios de proveedores
            if !hadTransientError {
                cache[track.id] = state
                activeProviderByTrack[track.id] = provider
                saveDiskCachedLyrics(state, provider: provider, for: track.id)
            }
            return state
        }

        // Solo guardar .notFound si ningún proveedor tuvo error de red, timeout o 5xx
        if !hadTransientError && !isYouTubeTrack {
            cache[track.id] = .notFound
        }
        return .notFound
    }

    /// Manually fetches or switches to a specific lyrics provider for the given track.
    /// Keeps the currently displayed lyrics intact if the chosen provider returns no match.
    func selectOrFetchLyrics(for track: PlayableTrack, duration: Double, from provider: LyricsProvider) async -> LyricsState {
        // Instant switch if we already fetched a valid lyric from this provider
        if let cached = providerResultsByTrack[track.id]?[provider], case .loaded = cached {
            cache[track.id] = cached
            activeProviderByTrack[track.id] = provider
            saveDiskCachedLyrics(cached, provider: provider, for: track.id)
            revision &+= 1
            return cached
        }

        let isInstrumentalTrack = Self.isInstrumentalTitle(track.title)
        let isLiveOrTimingVariant = Self.isLiveOrTimingVariantTitle(track.title)
        let isAlternateTrack = Self.isAlternateVersionTitle(track.title)
        let isYouTubeTrack = (track.code == "yt")
        let hasKnownDuration = duration > 10
        let allowDurationConstraint = !isInstrumentalTrack && (!isAlternateTrack || isLiveOrTimingVariant) && (!isYouTubeTrack || hasKnownDuration)
        let maxDurationDelta: Double = isLiveOrTimingVariant ? 3.5 : (isYouTubeTrack ? 14.0 : 8.0)

        let sanitizedTitle = Self.sanitizeForSearch(track.title)
        let cleanTitle = Self.cleanTrackTitle(sanitizedTitle)
        let exactTitle = Self.restoreContractions(cleanTitle)
        let searchPrimaryTitle = isLiveOrTimingVariant ? sanitizedTitle : exactTitle
        let artistCandidates = Self.artistCandidates(Self.sanitizeForSearch(track.artist))
        let primaryArtist = artistCandidates.first ?? ""
        let rawCleanAlbum = Self.sanitizeForSearch(track.collectionTitle).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAlbum: String = {
            if isYouTubeTrack {
                let lower = rawCleanAlbum.lowercased()
                if ["youtube music", "youtube", "canción", "cancion", "song", "video", "vídeo", "álbum", "album", "sencillo", "single"].contains(lower) {
                    return ""
                }
            }
            return rawCleanAlbum
        }()

        guard !exactTitle.isEmpty, !primaryArtist.isEmpty else {
            recordProviderResult(trackID: track.id, provider: provider, state: .notFound, setActive: false)
            return .notFound
        }

        var found: LyricsState? = nil

        switch provider {
        case .lyricsPlus:
            if let lp = await fetchFromLyricsPlus(
                title: searchPrimaryTitle,
                artist: primaryArtist,
                artistCandidates: artistCandidates,
                album: allowDurationConstraint ? cleanAlbum : "",
                duration: allowDurationConstraint ? duration : 0,
                enforceDuration: allowDurationConstraint,
                isKaraokeForInstrumental: isInstrumentalTrack,
                requireLiveMatch: isLiveOrTimingVariant,
                maxDurationDelta: maxDurationDelta
            ) {
                found = lp
            } else if isYouTubeTrack {
                found = await fetchFromLyricsPlus(
                    title: exactTitle,
                    artist: primaryArtist,
                    artistCandidates: artistCandidates,
                    album: "",
                    duration: 0,
                    enforceDuration: false,
                    isKaraokeForInstrumental: false,
                    requireLiveMatch: false,
                    maxDurationDelta: maxDurationDelta
                )
            }

        case .unison:
            found = await fetchFromUnison(
                track: track,
                duration: duration,
                isKaraokeForInstrumental: isInstrumentalTrack
            )

        case .kugou:
            found = await fetchFromKuGou(
                title: searchPrimaryTitle,
                artist: primaryArtist,
                duration: duration,
                isKaraokeForInstrumental: isInstrumentalTrack
            )

        case .qqMusic:
            found = await fetchFromQQMusic(
                title: searchPrimaryTitle,
                artist: primaryArtist,
                duration: duration,
                isKaraokeForInstrumental: isInstrumentalTrack
            )

        case .lyricsOvh:
            found = await fetchFromLyricsOvh(
                title: exactTitle,
                artist: primaryArtist,
                isKaraokeForInstrumental: isInstrumentalTrack
            )

        case .betterLyrics:
            found = await fetchFromBetterLyrics(
                title: searchPrimaryTitle,
                artist: primaryArtist,
                album: allowDurationConstraint ? cleanAlbum : "",
                duration: allowDurationConstraint ? duration : 0,
                isKaraokeForInstrumental: isInstrumentalTrack
            )
            if found == nil {
                found = await fetchFromBetterLyrics(
                    title: exactTitle,
                    artist: primaryArtist,
                    album: "",
                    duration: 0,
                    isKaraokeForInstrumental: false
                )
            }

        case .simpMusic:
            found = await fetchFromSimpMusic(
                track: track,
                title: searchPrimaryTitle,
                artist: primaryArtist,
                duration: duration,
                isKaraokeForInstrumental: isInstrumentalTrack
            )

        case .netease:
            found = await fetchFromNetEase(
                title: searchPrimaryTitle,
                artist: primaryArtist,
                artistCandidates: artistCandidates,
                duration: allowDurationConstraint ? duration : 0,
                isKaraokeForInstrumental: isInstrumentalTrack
            )

        case .biniLyrics:
            if let bini = await fetchFromBiniLyrics(
                title: searchPrimaryTitle,
                artist: primaryArtist,
                artistCandidates: artistCandidates,
                album: allowDurationConstraint ? cleanAlbum : "",
                duration: allowDurationConstraint ? duration : 0,
                enforceDuration: allowDurationConstraint,
                isKaraokeForInstrumental: isInstrumentalTrack,
                requireLiveMatch: isLiveOrTimingVariant,
                maxDurationDelta: maxDurationDelta
            ) {
                found = bini
            } else if isYouTubeTrack {
                found = await fetchFromBiniLyrics(
                    title: exactTitle,
                    artist: primaryArtist,
                    artistCandidates: artistCandidates,
                    album: "",
                    duration: 0,
                    enforceDuration: false,
                    isKaraokeForInstrumental: false,
                    requireLiveMatch: false,
                    maxDurationDelta: maxDurationDelta
                )
            }

        case .lrclib:
            if let exact = await fetchExact(
                artist: primaryArtist,
                title: searchPrimaryTitle,
                album: allowDurationConstraint ? cleanAlbum : "",
                duration: allowDurationConstraint ? duration : 0
            ),
               Self.isStrictMatch(recordTitle: exact.trackName, recordArtist: exact.artistName, cleanTitle: exactTitle, artistCandidates: artistCandidates),
               (!isLiveOrTimingVariant || Self.matchesLiveOrTimingMarker(recordTitle: exact.trackName, targetTitle: track.title)),
               Self.isDurationAcceptable(recordDuration: exact.duration, targetDuration: duration, enforce: allowDurationConstraint, tolerance: maxDurationDelta),
               exact.instrumental != true {
                let s = Self.buildState(from: exact, isKaraokeForInstrumental: isInstrumentalTrack)
                if case .loaded = s { found = s }
            }
            if found == nil {
                let query = isLiveOrTimingVariant ? "\(primaryArtist) \(sanitizedTitle)" : "\(primaryArtist) \(exactTitle)"
                if let best = await searchStrictMatch(
                    query: query,
                    cleanTitle: exactTitle,
                    rawTargetTitle: track.title,
                    expectedAlbum: cleanAlbum,
                    artistCandidates: artistCandidates,
                    targetDuration: allowDurationConstraint ? duration : 0,
                    enforceDuration: allowDurationConstraint,
                    preferVocalForKaraoke: isInstrumentalTrack || (isAlternateTrack && !isLiveOrTimingVariant),
                    requireLiveMatch: isLiveOrTimingVariant,
                    maxDurationDelta: maxDurationDelta
                ) {
                    let s = Self.buildState(from: best, isKaraokeForInstrumental: isInstrumentalTrack)
                    if case .loaded = s { found = s }
                }
            }
        }

        guard !Task.isCancelled else {
            return cache[track.id] ?? .notFound
        }
        if let found, case .loaded = found {
            recordProviderResult(trackID: track.id, provider: provider, state: found, setActive: true)
            cache[track.id] = found
            saveDiskCachedLyrics(found, provider: provider, for: track.id)
            revision &+= 1
            return found
        } else {
            recordProviderResult(trackID: track.id, provider: provider, state: .notFound, setActive: false)
            return .notFound
        }
    }

    /// Clears manual selection and runs the default best-quality provider order again.
    func resetToAutoProvider(for track: PlayableTrack, duration: Double) async -> LyricsState {
        cache.removeValue(forKey: track.id)
        activeProviderByTrack.removeValue(forKey: track.id)
        deleteDiskCachedLyrics(for: track.id)
        let result = await fetchLyrics(for: track, duration: duration)
        revision &+= 1
        return result
    }


    /// Removes leading LRC/API metadata header lines (e.g. "Title - Artist (中文)/Artist (中文)"
    /// or "(中文)" artist tags or "作词:" / "Produced by:" credit lines) and re-indexes IDs from 0.
    static func stripLeadingMetadataLines(_ lines: [LyricLine]) -> [LyricLine] {
        guard !lines.isEmpty else { return lines }

        func containsCJK(_ s: String) -> Bool {
            s.unicodeScalars.contains { scalar in
                let v = scalar.value
                return (0x4E00...0x9FFF).contains(v)
                    || (0x3400...0x4DBF).contains(v)
                    || (0x3040...0x30FF).contains(v)
                    || (0xAC00...0xD7AF).contains(v)
            }
        }

        let creditPrefixes = [
            "作词", "作曲", "编曲", "制作", "混音", "母带", "和声", "录音", "演唱",
            "词：", "曲：", "词:", "曲:", "监制", "统筹", "发行",
            "lyricist:", "composer:", "arranger:", "producer:",
            "written by", "produced by", "composed by", "arranged by",
            "mixed by", "mastered by", "lyrics by", "music by"
        ]

        func containsLatinLetter(_ s: String) -> Bool {
            s.unicodeScalars.contains { scalar in
                let v = scalar.value
                return (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v)
            }
        }

        var idx = 0
        var sawHeader = false
        // Inspect only the leading header block (up to 4 lines) and stop on the very first real lyric line.
        while idx < min(lines.count, 4) {
            let trimmed = lines[idx].text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                idx += 1
                continue
            }
            let lower = trimmed.lowercased()
            let isCredit = creditPrefixes.contains { lower.hasPrefix($0) }
            let hasCJK = containsCJK(trimmed)
            let hasLatin = containsLatinLetter(trimmed)
            // Only treat a CJK line as a metadata header when it combines CJK + Latin title/artist separators
            // (e.g. "Bang Bang (Kat Krazy Remix) - Jessie J (婕茜)/Ariana Grande (爱莉安娜·格兰德)/Nicki Minaj"),
            // or a trailing parenthesized CJK artist tag immediately after such a header (e.g. "(妮琪·米娜)").
            let isCJKArtistHeader = hasCJK && hasLatin && (
                trimmed.contains("/")
                || trimmed.contains(" - ")
                || lower.contains("remix")
                || lower.contains("feat")
            )
            let isContinuationCJKTag = sawHeader && hasCJK && (
                (trimmed.hasPrefix("(") && trimmed.hasSuffix(")"))
                || (trimmed.hasPrefix("（") && trimmed.hasSuffix("）"))
            )
            let isEnglishArtistHeader = (idx == 0) && trimmed.contains(" - ") && trimmed.contains("/")

            if isCredit || isCJKArtistHeader || isContinuationCJKTag || isEnglishArtistHeader {
                sawHeader = true
                idx += 1
            } else {
                break
            }
        }

        let kept = Array(lines.dropFirst(idx))
        guard !kept.isEmpty else { return lines }
        return kept.enumerated().map { newIdx, line in
            LyricLine(
                id: newIdx,
                time: line.time,
                endTime: line.endTime,
                text: line.text,
                words: line.words,
                hasWordTimestamps: line.hasWordTimestamps,
                isBackground: line.isBackground,
                isOppositeAligned: line.isOppositeAligned
            )
        }
    }

    private static func isSyncedState(_ state: LyricsState?) -> Bool {
        guard let state, case .loaded(_, let isSynced, _, _) = state else { return false }
        return isSynced
    }

    /// Rejects collapsed/corrupt synced lyrics where all timestamps are jammed near 0s,
    /// which would otherwise jump straight to the last line and freeze there.
    static func hasValidSyncedTimestamps(_ lines: [LyricLine], expectedDuration: Double = 0) -> Bool {
        let times = lines.compactMap(\.time).filter { $0.isFinite && $0 >= 0 }
        guard times.count >= 2 else { return !times.isEmpty }
        guard let minT = times.min(), let maxT = times.max() else { return false }
        if lines.count >= 5 {
            if maxT - minT < 5.0 { return false }
            if expectedDuration > 30 && maxT < 3.0 { return false }
        }
        return true
    }

    // MARK: - LyricsPlus V2 (Syllable-by-Syllable Apple Music / Musixmatch JSON)

    private func fetchFromLyricsPlus(
        title: String,
        artist: String,
        artistCandidates: [String],
        album: String,
        duration: Double,
        enforceDuration: Bool,
        isKaraokeForInstrumental: Bool,
        requireLiveMatch: Bool = false,
        maxDurationDelta: Double = 8.0
    ) async -> LyricsState? {
        var lineFallback: LyricsState?

        for mirror in Self.lyricsPlusMirrors {
            guard var components = URLComponents(string: "\(mirror)/v2/lyrics/get") else { continue }
            var items: [URLQueryItem] = [
                URLQueryItem(name: "title", value: title),
                URLQueryItem(name: "artist", value: artist),
                URLQueryItem(name: "source", value: "apple,lyricsplus,musixmatch-word,spotify,musixmatch")
            ]
            if !album.isEmpty {
                items.append(URLQueryItem(name: "album", value: album))
            }
            if duration > 10 {
                items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
            }
            components.queryItems = items
            guard let url = components.url else { continue }

            do {
                let (data, response) = try await trackedData(from: url)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { continue }
                let decoded = try JSONDecoder().decode(LyricsPlusResponse.self, from: data)
                guard let rawLines = decoded.lyrics, !rawLines.isEmpty else { continue }

                // Strict metadata validation when the mirror echoes track/artist/duration.
                let metaTitle = decoded.metadata?.title ?? decoded.metadata?.trackName
                let metaArtist = decoded.metadata?.artist ?? decoded.metadata?.artistName
                if metaTitle != nil || metaArtist != nil {
                    guard Self.isStrictMatch(
                        recordTitle: metaTitle ?? title,
                        recordArtist: metaArtist ?? artist,
                        cleanTitle: title,
                        artistCandidates: artistCandidates
                    ) else {
                        continue
                    }
                }
                if requireLiveMatch {
                    guard let metaTitle, Self.matchesLiveOrTimingMarker(recordTitle: metaTitle, targetTitle: title) else {
                        continue
                    }
                }
                let metaDurationSec = decoded.metadata?.duration
                    ?? decoded.metadata?.totalDuration.flatMap { Self.parseTTMLTime($0) }
                if let metaDurationSec, metaDurationSec > 10 {
                    guard Self.isDurationAcceptable(
                        recordDuration: metaDurationSec,
                        targetDuration: duration,
                        enforce: enforceDuration,
                        tolerance: maxDurationDelta
                    ) else {
                        continue
                    }
                } else if enforceDuration && duration > 10 && requireLiveMatch {
                    // Only reject unverifiable mirrors with no duration on explicit live/timing variants.
                    continue
                }

                let state = Self.buildState(from: decoded, isKaraokeForInstrumental: isKaraokeForInstrumental, expectedDuration: duration)
                if case .loaded(let parsedLines, let isSynced, let isELRC, _) = state, isSynced,
                   Self.hasValidSyncedTimestamps(parsedLines, expectedDuration: duration) {
                    if isELRC {
                        return state
                    }
                    if lineFallback == nil {
                        lineFallback = state
                    }
                }
            } catch {
                continue
            }
        }

        return lineFallback
    }

    private static func buildState(from response: LyricsPlusResponse, isKaraokeForInstrumental: Bool, expectedDuration: Double = 0) -> LyricsState {
        guard let rawLines = response.lyrics, !rawLines.isEmpty else { return .notFound }

        let sorted = rawLines.compactMap { line -> LyricsPlusLine? in
            let text = (line.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty || !(line.syllabus ?? line.words ?? []).isEmpty else { return nil }
            guard line.time != nil else { return nil }
            return line
        }.sorted { ($0.time ?? 0) < ($1.time ?? 0) }

        guard !sorted.isEmpty else { return .notFound }

        // Detect mirrors that return timestamps in seconds instead of milliseconds.
        let maxRawTime = sorted.compactMap(\.time).max() ?? 0
        let looksLikeSeconds = sorted.count >= 4 && maxRawTime > 0 && maxRawTime < 1200 && (expectedDuration <= 0 || maxRawTime <= expectedDuration * 1.35)
        let timeScale: Double = looksLikeSeconds ? 1.0 : (1.0 / 1000.0)

        var parsedLines: [LyricLine] = []
        parsedLines.reserveCapacity(sorted.count)

        // Multi-voice alignment (2, 3, 4+ artists):
        // - Group/chorus agents (`v1000`, `all`, `both`, `group`, `chorus`, etc.) always stay left-aligned.
        // - Distinct soloists alternate left/right cleanly (`v1` left, `v2` right, `v3` left, `v4` right)
        //   so 3+ artists never pile up on the right edge.
        let groupTokens: Set<String> = ["v1000", "all", "both", "group", "chorus", "everyone", "ensemble", "choir"]
        var orderedSoloAgents: [String] = []
        for line in sorted {
            let raw = (line.element?.singer ?? line.agent ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !raw.isEmpty, !groupTokens.contains(raw), !orderedSoloAgents.contains(raw) else { continue }
            orderedSoloAgents.append(raw)
        }
        // Keep `v1` anchored as index 0 (left) when present
        if let v1Idx = orderedSoloAgents.firstIndex(of: "v1"), v1Idx != 0 {
            orderedSoloAgents.remove(at: v1Idx)
            orderedSoloAgents.insert("v1", at: 0)
        }
        let soloAgentSide: [String: Bool] = Dictionary(uniqueKeysWithValues: orderedSoloAgents.enumerated().map { idx, agent in
            (agent, idx % 2 == 1)
        })

        for (idx, item) in sorted.enumerated() {
            let lineAgent = (item.element?.singer ?? item.agent ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let isOpposite: Bool
            if !lineAgent.isEmpty, !groupTokens.contains(lineAgent), let side = soloAgentSide[lineAgent] {
                isOpposite = side
            } else {
                isOpposite = false
            }
            let lineStart = max(0, (item.time ?? 0) * timeScale)
            let nextLineStart = (idx + 1 < sorted.count) ? max(lineStart, (sorted[idx + 1].time ?? 0) * timeScale) : (lineStart + 5.5)
            let lineEnd: Double
            if let endRaw = item.endTime, endRaw > (item.time ?? 0) {
                lineEnd = endRaw * timeScale
            } else if let durRaw = item.duration, durRaw > 0 {
                lineEnd = lineStart + durRaw * timeScale
            } else {
                lineEnd = nextLineStart
            }

            let allTokens = item.syllabus ?? item.words ?? []
            let mainTokens = allTokens.filter { $0.isBackground != true }
            let bgTokens = allTokens.filter { $0.isBackground == true }

            let groupedMainWords = groupSyllabusTokensIntoWords(mainTokens, wordIDBase: idx * 1000, timeScale: timeScale)
            let groupedBgWords = groupSyllabusTokensIntoWords(bgTokens, wordIDBase: idx * 1000 + 500, timeScale: timeScale)

            let rawText = (item.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanMainText: String
            if !groupedMainWords.isEmpty {
                cleanMainText = groupedMainWords.map(\.text).joined(separator: " ")
            } else {
                cleanMainText = rawText
            }

            if !cleanMainText.isEmpty {
                if groupedMainWords.isEmpty, groupedBgWords.isEmpty,
                   let split = splitTrailingBackingVocal(cleanMainText) {
                    parsedLines.append(
                        LyricLine(
                            id: parsedLines.count,
                            time: lineStart,
                            endTime: max(lineEnd, lineStart + 0.15),
                            text: split.main,
                            words: [],
                            hasWordTimestamps: false,
                            isBackground: false,
                            isOppositeAligned: isOpposite
                        )
                    )
                    parsedLines.append(
                        LyricLine(
                            id: parsedLines.count,
                            time: lineStart,
                            endTime: max(lineEnd, lineStart + 0.15),
                            text: split.backing,
                            words: [],
                            hasWordTimestamps: false,
                            isBackground: true,
                            isOppositeAligned: isOpposite
                        )
                    )
                } else {
                    let isPureBg = cleanMainText.hasPrefix("(") && cleanMainText.hasSuffix(")") && cleanMainText.count > 2
                    parsedLines.append(
                        LyricLine(
                            id: parsedLines.count,
                            time: lineStart,
                            endTime: max(lineEnd, lineStart + 0.15),
                            text: cleanMainText,
                            words: groupedMainWords,
                            hasWordTimestamps: !groupedMainWords.isEmpty,
                            isBackground: isPureBg,
                            isOppositeAligned: isOpposite
                        )
                    )
                }
            }

            if !groupedBgWords.isEmpty {
                let bgText = groupedBgWords.map(\.text).joined(separator: " ")
                let bgStart = groupedBgWords.first?.time ?? lineStart
                let bgEnd = groupedBgWords.last?.endTime ?? lineEnd
                parsedLines.append(
                    LyricLine(
                        id: parsedLines.count,
                        time: bgStart,
                        endTime: max(bgEnd, bgStart + 0.15),
                        text: bgText,
                        words: groupedBgWords,
                        hasWordTimestamps: true,
                        isBackground: true,
                        isOppositeAligned: isOpposite
                    )
                )
            }
        }

        let cleanedLines = Self.stripLeadingMetadataLines(parsedLines)
        guard !cleanedLines.isEmpty else { return .notFound }
        let hasELRC = cleanedLines.contains { $0.hasWordTimestamps }
        return .loaded(
            lines: cleanedLines,
            isSynced: true,
            isELRC: hasELRC,
            isKaraokeForInstrumental: isKaraokeForInstrumental
        )
    }

    /// Groups contiguous syllable tokens (without trailing/leading whitespace) into whole words
    /// so `LyricsWordFlowLayout` wraps cleanly on word boundaries while preserving exact
    /// syllable-level character sweep timings inside each word.
    private static func groupSyllabusTokensIntoWords(_ tokens: [LyricsPlusToken], wordIDBase: Int, timeScale: Double = 1.0 / 1000.0) -> [LyricWord] {
        var result: [LyricWord] = []
        var currentText = ""
        var currentStart: Double?
        var currentEnd: Double?
        var currentSyllables: [LyricSyllable] = []

        func flush() {
            let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, let start = currentStart {
                result.append(
                    LyricWord(
                        id: wordIDBase + result.count,
                        time: start,
                        text: trimmed,
                        endTime: currentEnd,
                        syllables: currentSyllables
                    )
                )
            }
            currentText = ""
            currentStart = nil
            currentEnd = nil
            currentSyllables = []
        }

        for token in tokens {
            guard let rawText = token.text, !rawText.isEmpty, let startMs = token.time else { continue }
            let tStart = max(0, startMs * timeScale)
            let tEnd: Double
            if let endRaw = token.endTime, endRaw > startMs {
                tEnd = endRaw * timeScale
            } else if let durRaw = token.duration, durRaw > 0 {
                tEnd = tStart + durRaw * timeScale
            } else {
                tEnd = tStart + 0.18
            }

            let hasLeadingSpace = rawText.first?.isWhitespace == true
            let hasTrailingSpace = rawText.last?.isWhitespace == true
            let core = rawText.trimmingCharacters(in: .whitespacesAndNewlines)

            if hasLeadingSpace && !currentText.isEmpty {
                flush()
            }

            if !core.isEmpty {
                if currentStart == nil { currentStart = tStart }
                currentEnd = max(currentEnd ?? tEnd, tEnd)
                let charStart = currentText.count
                currentText += core
                currentSyllables.append(
                    LyricSyllable(
                        id: currentSyllables.count,
                        start: tStart,
                        end: max(tEnd, tStart + 0.04),
                        charStart: charStart,
                        charCount: core.count
                    )
                )
            }

            if hasTrailingSpace {
                flush()
            }
        }
        flush()
        return result
    }

    /// Splits `"Main lyric (backing vocal)"` into main + backing lines so coros render below in smaller type.
    fileprivate static func splitTrailingBackingVocal(_ line: String) -> (main: String, backing: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(")"), let openIdx = trimmed.lastIndex(of: "(") else { return nil }
        let mainPart = trimmed[..<openIdx].trimmingCharacters(in: .whitespacesAndNewlines)
        let backingPart = String(trimmed[openIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !mainPart.isEmpty, backingPart.count > 2 else { return nil }
        return (main: mainPart, backing: backingPart)
    }

    // MARK: - Unison (Crowdsourced Better Lyrics TTML by YouTube Video ID)

    private func fetchFromUnison(
        track: PlayableTrack,
        duration: Double,
        isKaraokeForInstrumental: Bool
    ) async -> LyricsState? {
        guard track.code == "yt",
              let vid = track.id.split(separator: ":").last.map(String.init),
              !vid.isEmpty,
              let url = URL(string: "https://unison.betterlyrics.org/lyrics?v=\(vid)") else {
            return nil
        }
        do {
            let (data, response) = try await trackedData(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let rawText = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !rawText.isEmpty else { return nil }

            let ttml: String
            if rawText.hasPrefix("{"),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let inner = (json["ttml"] as? String) ?? (json["lyrics"] as? String) {
                ttml = inner
            } else {
                ttml = rawText
            }
            if ttml.contains("<tt") || ttml.contains("<p ") {
                let parsed = Self.stripLeadingMetadataLines(TTMLParser.parse(ttml))
                guard !parsed.isEmpty, Self.hasValidSyncedTimestamps(parsed, expectedDuration: duration) else { return nil }
                return .loaded(
                    lines: parsed,
                    isSynced: true,
                    isELRC: parsed.contains { $0.hasWordTimestamps },
                    isKaraokeForInstrumental: isKaraokeForInstrumental
                )
            }
            let lrcParsed = Self.stripLeadingMetadataLines(Self.parseLRC(ttml))
            guard !lrcParsed.isEmpty, Self.hasValidSyncedTimestamps(lrcParsed, expectedDuration: duration) else { return nil }
            return .loaded(
                lines: lrcParsed,
                isSynced: true,
                isELRC: lrcParsed.contains { $0.hasWordTimestamps },
                isKaraokeForInstrumental: isKaraokeForInstrumental
            )
        } catch {
            return nil
        }
    }

    // MARK: - KuGou Music (Synced LRC Base64)

    private func fetchFromKuGou(
        title: String,
        artist: String,
        duration: Double,
        isKaraokeForInstrumental: Bool
    ) async -> LyricsState? {
        let keyword = "\(artist) - \(title)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty,
              var components = URLComponents(string: "https://lyrics.kugou.com/search") else {
            return nil
        }
        var items: [URLQueryItem] = [
            URLQueryItem(name: "ver", value: "1"),
            URLQueryItem(name: "man", value: "yes"),
            URLQueryItem(name: "client", value: "pc"),
            URLQueryItem(name: "keyword", value: keyword)
        ]
        if duration > 10 {
            items.append(URLQueryItem(name: "duration", value: String(Int((duration * 1000.0).rounded()))))
        }
        components.queryItems = items
        guard let searchURL = components.url else { return nil }

        do {
            let (data, resp) = try await trackedData(from: searchURL)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let candidates = root["candidates"] as? [[String: Any]],
                  let first = candidates.first,
                  let id = first["id"] as? String ?? (first["id"] as? Int).map(String.init),
                  let accesskey = first["accesskey"] as? String,
                  var dlComp = URLComponents(string: "https://lyrics.kugou.com/download") else {
                return nil
            }
            dlComp.queryItems = [
                URLQueryItem(name: "ver", value: "1"),
                URLQueryItem(name: "client", value: "pc"),
                URLQueryItem(name: "id", value: id),
                URLQueryItem(name: "accesskey", value: accesskey),
                URLQueryItem(name: "fmt", value: "lrc"),
                URLQueryItem(name: "charset", value: "utf8")
            ]
            guard let dlURL = dlComp.url else { return nil }
            let (dlData, dlResp) = try await trackedData(from: dlURL)
            guard let dlHTTP = dlResp as? HTTPURLResponse, dlHTTP.statusCode == 200,
                  let dlJSON = try? JSONSerialization.jsonObject(with: dlData) as? [String: Any],
                  let b64 = dlJSON["content"] as? String,
                  let rawData = Data(base64Encoded: b64),
                  let lrc = String(data: rawData, encoding: .utf8) else {
                return nil
            }
            let parsed = Self.stripLeadingMetadataLines(Self.parseLRC(lrc))
            guard !parsed.isEmpty, Self.hasValidSyncedTimestamps(parsed, expectedDuration: duration) else { return nil }
            return .loaded(
                lines: parsed,
                isSynced: true,
                isELRC: parsed.contains { $0.hasWordTimestamps },
                isKaraokeForInstrumental: isKaraokeForInstrumental
            )
        } catch {
            return nil
        }
    }

    // MARK: - QQ Music (Synced LRC)

    private func fetchFromQQMusic(
        title: String,
        artist: String,
        duration: Double,
        isKaraokeForInstrumental: Bool
    ) async -> LyricsState? {
        let query = "\(artist) \(title)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty,
              var components = URLComponents(string: "https://c.y.qq.com/soso/fcgi-bin/client_search_cp") else {
            return nil
        }
        components.queryItems = [
            URLQueryItem(name: "p", value: "1"),
            URLQueryItem(name: "n", value: "5"),
            URLQueryItem(name: "w", value: query),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let searchURL = components.url else { return nil }

        do {
            var req = URLRequest(url: searchURL)
            req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            let (data, resp) = try await trackedData(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let dataObj = root["data"] as? [String: Any],
                  let songObj = dataObj["song"] as? [String: Any],
                  let list = songObj["list"] as? [[String: Any]],
                  let songmid = list.first?["songmid"] as? String,
                  var lrcComp = URLComponents(string: "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg") else {
                return nil
            }
            lrcComp.queryItems = [
                URLQueryItem(name: "songmid", value: songmid),
                URLQueryItem(name: "format", value: "json"),
                URLQueryItem(name: "nobase64", value: "1")
            ]
            guard let lrcURL = lrcComp.url else { return nil }
            var lreq = URLRequest(url: lrcURL)
            lreq.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            let (ldata, lresp) = try await trackedData(for: lreq)
            guard let lhttp = lresp as? HTTPURLResponse, lhttp.statusCode == 200,
                  let lroot = try? JSONSerialization.jsonObject(with: ldata) as? [String: Any],
                  let lrc = lroot["lyric"] as? String,
                  !lrc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            let parsed = Self.stripLeadingMetadataLines(Self.parseLRC(lrc))
            guard !parsed.isEmpty, Self.hasValidSyncedTimestamps(parsed, expectedDuration: duration) else { return nil }
            return .loaded(
                lines: parsed,
                isSynced: true,
                isELRC: parsed.contains { $0.hasWordTimestamps },
                isKaraokeForInstrumental: isKaraokeForInstrumental
            )
        } catch {
            return nil
        }
    }

    // MARK: - Lyrics.ovh (Plain Text Fallback)

    private func fetchFromLyricsOvh(
        title: String,
        artist: String,
        isKaraokeForInstrumental: Bool
    ) async -> LyricsState? {
        guard let aEnc = artist.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let tEnc = title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://api.lyrics.ovh/v1/\(aEnc)/\(tEnc)") else {
            return nil
        }
        do {
            let (data, resp) = try await trackedData(from: url)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let plain = root["lyrics"] as? String,
                  !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            let lines = plain
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .enumerated()
                .map { idx, text in
                    LyricLine(id: idx, time: nil, endTime: nil, text: text, words: [], hasWordTimestamps: false)
                }
            guard !lines.isEmpty else { return nil }
            return .loaded(lines: lines, isSynced: false, isELRC: false, isKaraokeForInstrumental: isKaraokeForInstrumental)
        } catch {
            return nil
        }
    }

    // MARK: - BetterLyrics (Apple Music TTML / word & syllable timing)

    private func fetchFromBetterLyrics(
        title: String,
        artist: String,
        album: String,
        duration: Double,
        isKaraokeForInstrumental: Bool
    ) async -> LyricsState? {
        for endpoint in Self.betterLyricsEndpoints {
            guard var components = URLComponents(string: endpoint) else { continue }
            var items: [URLQueryItem] = [
                URLQueryItem(name: "s", value: title),
                URLQueryItem(name: "a", value: artist)
            ]
            if !album.isEmpty {
                items.append(URLQueryItem(name: "al", value: album))
            }
            if duration > 10 {
                items.append(URLQueryItem(name: "d", value: String(Int(duration.rounded()))))
            }
            components.queryItems = items
            guard let url = components.url else { continue }

            do {
                let (data, response) = try await trackedData(from: url)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { continue }
                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let ttml = (json["ttml"] as? String) ?? (json["lyrics"] as? String),
                      !ttml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    continue
                }
                let parsedLines = Self.stripLeadingMetadataLines(TTMLParser.parse(ttml))
                guard !parsedLines.isEmpty,
                      Self.hasValidSyncedTimestamps(parsedLines, expectedDuration: duration) else {
                    continue
                }
                let hasELRC = parsedLines.contains { $0.hasWordTimestamps }
                return .loaded(
                    lines: parsedLines,
                    isSynced: true,
                    isELRC: hasELRC,
                    isKaraokeForInstrumental: isKaraokeForInstrumental
                )
            } catch {
                continue
            }
        }
        return nil
    }

    // MARK: - SimpMusic Lyrics (YouTube Video ID + Text Search)

    private func fetchFromSimpMusic(
        track: PlayableTrack,
        title: String,
        artist: String,
        duration: Double,
        isKaraokeForInstrumental: Bool
    ) async -> LyricsState? {
        guard Self.simpMusicEnabled else { return nil }
        // Prefer direct YouTube video ID lookup when playing a YouTube Music track
        if track.code == "yt",
           let vid = track.id.split(separator: ":").last.map(String.init),
           !vid.isEmpty,
           let url = URL(string: "\(Self.simpMusicBaseURL)/\(vid)") {
            if let state = await parseSimpMusicURL(url, expectedDuration: duration, isKaraokeForInstrumental: isKaraokeForInstrumental) {
                return state
            }
        }

        // Fallback to text search
        let query = "\(artist) \(title)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty,
              var components = URLComponents(string: "\(Self.simpMusicBaseURL)/search") else {
            return nil
        }
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let searchURL = components.url else { return nil }
        return await parseSimpMusicURL(searchURL, expectedDuration: duration, isKaraokeForInstrumental: isKaraokeForInstrumental)
    }

    private func parseSimpMusicURL(
        _ url: URL,
        expectedDuration: Double,
        isKaraokeForInstrumental: Bool
    ) async -> LyricsState? {
        do {
            let (data, response) = try await trackedData(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }

            let items: [[String: Any]]
            if let arr = root["data"] as? [[String: Any]] {
                items = arr
            } else if let obj = root["data"] as? [String: Any] {
                items = [obj]
            } else {
                items = [root]
            }

            for item in items {
                if let synced = item["syncedLyrics"] as? String,
                   !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let parsed = Self.stripLeadingMetadataLines(Self.parseLRC(synced))
                    if !parsed.isEmpty && Self.hasValidSyncedTimestamps(parsed, expectedDuration: expectedDuration) {
                        return .loaded(
                            lines: parsed,
                            isSynced: true,
                            isELRC: parsed.contains { $0.hasWordTimestamps },
                            isKaraokeForInstrumental: isKaraokeForInstrumental
                        )
                    }
                }
                if let plain = item["plainLyrics"] as? String,
                   !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let lines = plain
                        .components(separatedBy: .newlines)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                        .enumerated()
                        .map { idx, text in
                            LyricLine(id: idx, time: nil, endTime: nil, text: text, words: [], hasWordTimestamps: false)
                        }
                    if !lines.isEmpty {
                        return .loaded(lines: lines, isSynced: false, isELRC: false, isKaraokeForInstrumental: isKaraokeForInstrumental)
                    }
                }
            }
            return nil
        } catch {
            return nil
        }
    }

    // MARK: - NetEase Cloud Music (Synced LRC)

    private func fetchFromNetEase(
        title: String,
        artist: String,
        artistCandidates: [String],
        duration: Double,
        isKaraokeForInstrumental: Bool
    ) async -> LyricsState? {
        let query = "\(artist) \(title)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty,
              var components = URLComponents(string: "https://music.163.com/api/search/get") else {
            return nil
        }
        components.queryItems = [
            URLQueryItem(name: "s", value: query),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "limit", value: "6")
        ]
        guard let searchURL = components.url else { return nil }

        do {
            var req = URLRequest(url: searchURL)
            req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
            let (data, resp) = try await trackedData(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let result = root["result"] as? [String: Any],
                  let songs = result["songs"] as? [[String: Any]] else {
                return nil
            }

            var matchedID: Int?
            for song in songs {
                let sTitle = song["name"] as? String
                let artists = song["artists"] as? [[String: Any]] ?? []
                let sArtist = artists.compactMap { $0["name"] as? String }.joined(separator: ", ")
                let durMs = (song["duration"] as? Double) ?? 0
                let durSec = durMs > 1000 ? durMs / 1000.0 : nil
                guard Self.isStrictMatch(recordTitle: sTitle, recordArtist: sArtist, cleanTitle: title, artistCandidates: artistCandidates) else {
                    continue
                }
                if duration > 10, let durSec, abs(durSec - duration) > 12.0 {
                    continue
                }
                if let sid = song["id"] as? Int {
                    matchedID = sid
                    break
                }
            }

            guard let songID = matchedID,
                  let lyricURL = URL(string: "https://music.163.com/api/song/lyric?os=pc&id=\(songID)&lv=-1&kv=-1&tv=-1") else {
                return nil
            }
            var lreq = URLRequest(url: lyricURL)
            lreq.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
            let (ldata, lresp) = try await trackedData(for: lreq)
            guard let lhttp = lresp as? HTTPURLResponse, lhttp.statusCode == 200,
                  let lroot = try? JSONSerialization.jsonObject(with: ldata) as? [String: Any],
                  let lrcObj = lroot["lrc"] as? [String: Any],
                  let lrcText = lrcObj["lyric"] as? String,
                  !lrcText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }

            let parsed = Self.stripLeadingMetadataLines(Self.parseLRC(lrcText))
            guard !parsed.isEmpty, Self.hasValidSyncedTimestamps(parsed, expectedDuration: duration) else {
                return nil
            }
            return .loaded(
                lines: parsed,
                isSynced: true,
                isELRC: parsed.contains { $0.hasWordTimestamps },
                isKaraokeForInstrumental: isKaraokeForInstrumental
            )
        } catch {
            return nil
        }
    }

    // MARK: - BiniLyrics (Apple Music TTML)

    private func fetchFromBiniLyrics(
        title: String,
        artist: String,
        artistCandidates: [String],
        album: String,
        duration: Double,
        enforceDuration: Bool,
        isKaraokeForInstrumental: Bool,
        requireLiveMatch: Bool = false,
        maxDurationDelta: Double = 8.0
    ) async -> LyricsState? {
        guard var components = URLComponents(string: Self.biniLyricsEndpoint) else { return nil }
        var items: [URLQueryItem] = [
            URLQueryItem(name: "track", value: title),
            URLQueryItem(name: "artist", value: artist)
        ]
        if !album.isEmpty {
            items.append(URLQueryItem(name: "album", value: album))
        }
        if duration > 10 {
            items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
        }
        components.queryItems = items
        guard let url = components.url else { return nil }

        do {
            let (data, response) = try await trackedData(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let decoded = try JSONDecoder().decode(BiniLyricsResponse.self, from: data)
            guard let results = decoded.results, !results.isEmpty else { return nil }

            let strictMatches = results.filter { res in
                let resTitle = res.trackName ?? res.title ?? res.name
                let resArtist = res.artistName ?? res.artist
                guard Self.isStrictMatch(
                    recordTitle: resTitle,
                    recordArtist: resArtist,
                    cleanTitle: title,
                    artistCandidates: artistCandidates
                ) else {
                    return false
                }
                let resDurSec: Double?
                if let dMs = res.durationMs, dMs > 1000 {
                    resDurSec = dMs / 1000.0
                } else if let d = res.duration, d > 10 {
                    resDurSec = d > 1000 ? d / 1000.0 : d
                } else {
                    resDurSec = nil
                }
                if requireLiveMatch && !Self.matchesLiveOrTimingMarker(recordTitle: resTitle, targetTitle: title) {
                    return false
                }

                return Self.isDurationAcceptable(
                    recordDuration: resDurSec,
                    targetDuration: duration,
                    enforce: enforceDuration,
                    tolerance: maxDurationDelta
                )
            }

            let sortedMatches = strictMatches.sorted { a, b in
                let aDur: Double = (a.durationMs ?? 0) > 1000 ? ((a.durationMs ?? 0) / 1000.0) : ((a.duration ?? 0) > 1000 ? ((a.duration ?? 0) / 1000.0) : (a.duration ?? 0))
                let bDur: Double = (b.durationMs ?? 0) > 1000 ? ((b.durationMs ?? 0) / 1000.0) : ((b.duration ?? 0) > 1000 ? ((b.duration ?? 0) / 1000.0) : (b.duration ?? 0))
                if duration > 10, aDur > 10, bDur > 10 {
                    return abs(aDur - duration) < abs(bDur - duration)
                }
                return aDur > bDur
            }

            guard let match = sortedMatches.first else { return nil }

            let ttmlXML: String?
            if let inline = match.ttml, !inline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ttmlXML = inline
            } else if let urlStr = match.lyricsUrl, let ttmlURL = URL(string: urlStr) {
                let (ttmlData, ttmlResp) = try await trackedData(from: ttmlURL)
                guard let ttmlHTTP = ttmlResp as? HTTPURLResponse, ttmlHTTP.statusCode == 200 else { return nil }
                ttmlXML = String(data: ttmlData, encoding: .utf8)
            } else {
                ttmlXML = nil
            }

            guard let xml = ttmlXML else { return nil }
            let parsedLines = Self.stripLeadingMetadataLines(TTMLParser.parse(xml))
            guard !parsedLines.isEmpty,
                  Self.hasValidSyncedTimestamps(parsedLines, expectedDuration: duration) else { return nil }
            let hasELRC = parsedLines.contains { $0.hasWordTimestamps }
            return .loaded(
                lines: parsedLines,
                isSynced: true,
                isELRC: hasELRC,
                isKaraokeForInstrumental: isKaraokeForInstrumental
            )
        } catch {
            return nil
        }
    }

    // MARK: - LRCLIB Fallback Networking

    private func fetchExact(
        artist: String,
        title: String,
        album: String,
        duration: Double
    ) async -> LRCLibRecord? {
        guard var components = URLComponents(string: "https://lrclib.net/api/get") else { return nil }
        var items: [URLQueryItem] = [
            URLQueryItem(name: "artist_name", value: artist),
            URLQueryItem(name: "track_name", value: title)
        ]
        if !album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append(URLQueryItem(name: "album_name", value: album))
        }
        if duration > 10 {
            items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
        }
        components.queryItems = items
        guard let url = components.url else { return nil }

        do {
            let (data, response) = try await trackedData(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            return try JSONDecoder().decode(LRCLibRecord.self, from: data)
        } catch {
            return nil
        }
    }

    private func searchStrictMatch(
        query: String,
        cleanTitle: String,
        rawTargetTitle: String,
        expectedAlbum: String,
        artistCandidates: [String],
        targetDuration: Double,
        enforceDuration: Bool,
        preferVocalForKaraoke: Bool,
        requireLiveMatch: Bool = false,
        maxDurationDelta: Double = 8.0
    ) async -> LRCLibRecord? {
        guard var components = URLComponents(string: "https://lrclib.net/api/search") else { return nil }
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components.url else { return nil }

        do {
            let (data, response) = try await trackedData(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            let records = try JSONDecoder().decode([LRCLibRecord].self, from: data)
            let valid = records.filter { rec in
                // Skip instrumental records so instrumentals match real vocal lyrics for karaoke.
                guard rec.instrumental != true else { return false }
                let hasSynced = !(rec.syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                let hasPlain = !(rec.plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                guard hasSynced || hasPlain else { return false }
                guard Self.isStrictMatch(
                    recordTitle: rec.trackName,
                    recordArtist: rec.artistName,
                    cleanTitle: cleanTitle,
                    artistCandidates: artistCandidates
                ) else {
                    return false
                }
                if requireLiveMatch && !Self.matchesLiveOrTimingMarker(recordTitle: rec.trackName, targetTitle: rawTargetTitle) {
                    return false
                }
                return Self.isDurationAcceptable(
                    recordDuration: rec.duration,
                    targetDuration: targetDuration,
                    enforce: enforceDuration,
                    tolerance: maxDurationDelta
                )
            }
            guard !valid.isEmpty else { return nil }

            return valid.max { a, b in
                Self.score(
                    record: a,
                    cleanTitle: cleanTitle,
                    expectedAlbum: expectedAlbum,
                    targetDuration: targetDuration,
                    preferVocalForKaraoke: preferVocalForKaraoke
                ) <
                Self.score(
                    record: b,
                    cleanTitle: cleanTitle,
                    expectedAlbum: expectedAlbum,
                    targetDuration: targetDuration,
                    preferVocalForKaraoke: preferVocalForKaraoke
                )
            }
        } catch {
            return nil
        }
    }

    // MARK: - Strict Matching (Zero False Positives for Unreleased / Demos)

    private static func isDurationAcceptable(
        recordDuration: Double?,
        targetDuration: Double,
        enforce: Bool,
        tolerance: Double = 8.0
    ) -> Bool {
        guard enforce, targetDuration > 10, let recDur = recordDuration, recDur > 10 else {
            return true
        }
        return abs(recDur - targetDuration) <= tolerance
    }

    private static func isStrictMatch(
        recordTitle: String?,
        recordArtist: String?,
        cleanTitle: String,
        artistCandidates: [String]
    ) -> Bool {
        guard let recArtistRaw = recordArtist,
              let recTitleRaw = recordTitle else {
            return false
        }

        let recArtistNorm = normalizeForCompare(sanitizeForSearch(recArtistRaw))
        let recTitleClean = cleanTrackTitle(sanitizeForSearch(recTitleRaw))
        let recTitleNorm = normalizeForCompare(restoreContractions(recTitleClean))
        let targetTitleNorm = normalizeForCompare(restoreContractions(cleanTitle))
        let recTitleCompact = recTitleNorm.replacingOccurrences(of: " ", with: "")
        let targetTitleCompact = targetTitleNorm.replacingOccurrences(of: " ", with: "")

        guard !targetTitleNorm.isEmpty, !recTitleNorm.isEmpty, !recArtistNorm.isEmpty else {
            return false
        }

        // Artist check: must match one of the track's artists strictly.
        let artistMatches = artistCandidates.contains { candidate in
            let candNorm = normalizeForCompare(sanitizeForSearch(candidate))
            guard !candNorm.isEmpty else { return false }
            return recArtistNorm == candNorm
                || recArtistNorm.contains(candNorm)
                || candNorm.contains(recArtistNorm)
        }
        guard artistMatches else { return false }

        // Title check: exact normalized match, compact match ("don t" == "don't"), or high token overlap.
        if recTitleNorm == targetTitleNorm || recTitleCompact == targetTitleCompact {
            return true
        }

        let targetTokens = Set(targetTitleNorm.split(separator: " ").map(String.init))
        let recTokens = Set(recTitleNorm.split(separator: " ").map(String.init))
        guard !targetTokens.isEmpty, !recTokens.isEmpty else { return false }

        let intersection = targetTokens.intersection(recTokens).count
        let union = targetTokens.union(recTokens).count
        let jaccard = Double(intersection) / Double(union)

        if jaccard >= 0.85 {
            return true
        }

        // Avoid short single-word titles matching unrelated longer titles (e.g. "love" vs "love story").
        if targetTokens.count >= 2 && targetTokens.isSubset(of: recTokens) && recTokens.count <= targetTokens.count + 1 {
            return true
        }
        return false
    }

    private static func score(
        record: LRCLibRecord,
        cleanTitle: String,
        expectedAlbum: String,
        targetDuration: Double,
        preferVocalForKaraoke: Bool
    ) -> Double {
        var pts: Double = 0

        if let synced = record.syncedLyrics, !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pts += 120
            if synced.contains("<") && synced.contains(">") {
                // Strongly prefer true Enhanced LRC word-by-word timestamps
                pts += 40
            }
        } else if let plain = record.plainLyrics, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pts += 50
        } else {
            return -1000
        }

        let recTitleCleanNorm = normalizeForCompare(cleanTrackTitle(sanitizeForSearch(record.trackName ?? "")))
        let targetNorm = normalizeForCompare(cleanTitle)
        if recTitleCleanNorm == targetNorm {
            pts += 50
        }

        // Strongly prefer matching album (critical for shared titles like "Intro" across albums!)
        let expAlbumNorm = normalizeForCompare(expectedAlbum)
        let recAlbumNorm = normalizeForCompare(sanitizeForSearch(record.albumName ?? ""))
        if !expAlbumNorm.isEmpty && !recAlbumNorm.isEmpty {
            if recAlbumNorm == expAlbumNorm || recAlbumNorm.contains(expAlbumNorm) || expAlbumNorm.contains(recAlbumNorm) {
                pts += 110
            } else {
                pts -= 35
            }
        }

        if let recRaw = record.trackName?.lowercased(),
           recRaw.contains("instrumental") || recRaw.contains("karaoke") {
            pts -= 90
        }

        if targetDuration > 10, let recDur = record.duration, recDur > 10 {
            let diff = abs(recDur - targetDuration)
            let durWeight = preferVocalForKaraoke ? 20.0 : 45.0
            pts += max(0, durWeight - diff * 2.5)
        }

        return pts
    }

    // MARK: - LRC & ELRC Parsing

    private static func buildState(from record: LRCLibRecord, isKaraokeForInstrumental: Bool) -> LyricsState {
        if let synced = record.syncedLyrics, !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let parsed = Self.stripLeadingMetadataLines(parseLRC(synced))
            if !parsed.isEmpty && Self.hasValidSyncedTimestamps(parsed, expectedDuration: record.duration ?? 0) {
                let hasELRC = parsed.contains { $0.hasWordTimestamps }
                return .loaded(
                    lines: parsed,
                    isSynced: true,
                    isELRC: hasELRC,
                    isKaraokeForInstrumental: isKaraokeForInstrumental
                )
            }
        }

        if let plain = record.plainLyrics, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let rawLines = plain
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            var lines: [LyricLine] = []
            for (idx, line) in rawLines.enumerated() {
                if !line.isEmpty {
                    lines.append(
                        LyricLine(
                            id: idx,
                            time: nil,
                            endTime: nil,
                            text: line,
                            words: [],
                            hasWordTimestamps: false
                        )
                    )
                }
            }
            let cleanedPlain = Self.stripLeadingMetadataLines(lines)
            if !cleanedPlain.isEmpty {
                return .loaded(
                    lines: cleanedPlain,
                    isSynced: false,
                    isELRC: false,
                    isKaraokeForInstrumental: isKaraokeForInstrumental
                )
            }
        }

        if record.instrumental == true {
            return .instrumental
        }
        return .notFound
    }

    /// Parses both standard LRC (`[00:24.35] lyric`) and Enhanced LRC (`[00:24.35]<00:24.35>word <00:24.75>word`).
    static func parseLRC(_ lrc: String) -> [LyricLine] {
        var entries: [(time: Double, rawText: String)] = []

        let lineTagPattern = #"\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\]"#
        let wordTagPattern = #"<(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?>\s*([^<]*)"#

        guard let lineTagRegex = try? NSRegularExpression(pattern: lineTagPattern, options: []),
              let wordTagRegex = try? NSRegularExpression(pattern: wordTagPattern, options: []) else {
            return []
        }

        for rawLine in lrc.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            let matches = lineTagRegex.matches(in: line, options: [], range: fullRange)
            guard !matches.isEmpty else { continue }

            var leadingMatches: [NSTextCheckingResult] = []
            var cursor = 0
            for m in matches {
                if m.range.location == cursor {
                    leadingMatches.append(m)
                    cursor = m.range.location + m.range.length
                } else {
                    break
                }
            }
            guard !leadingMatches.isEmpty else { continue }

            let content = nsLine.substring(from: cursor).trimmingCharacters(in: .whitespaces)
            guard !content.isEmpty else { continue }

            for m in leadingMatches {
                if let ts = parseTimestamp(in: line, match: m) {
                    entries.append((time: ts, rawText: content))
                }
            }
        }

        entries.sort { $0.time < $1.time }

        return entries.enumerated().map { idx, item in
            let nextTime = (idx + 1 < entries.count) ? entries[idx + 1].time : (item.time + 5.5)
            let rawRange = NSRange(item.rawText.startIndex..<item.rawText.endIndex, in: item.rawText)
            let wordMatches = wordTagRegex.matches(in: item.rawText, options: [], range: rawRange)

            if !wordMatches.isEmpty {
                var parsedWords: [LyricWord] = []
                for (wIdx, wm) in wordMatches.enumerated() {
                    guard let wTime = parseTimestamp(in: item.rawText, match: wm),
                          let txtRange = Range(wm.range(at: 4), in: item.rawText) else {
                        continue
                    }
                    let token = String(item.rawText[txtRange]).trimmingCharacters(in: .whitespaces)
                    guard !token.isEmpty else { continue }
                    let subTokens = token.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                    if subTokens.count == 1 {
                        parsedWords.append(LyricWord(id: wIdx * 100, time: wTime, text: subTokens[0]))
                    } else if subTokens.count > 1 {
                        let nextWTime = (wIdx + 1 < wordMatches.count)
                            ? (parseTimestamp(in: item.rawText, match: wordMatches[wIdx + 1]) ?? nextTime)
                            : nextTime
                        let step = max(0.12, (nextWTime - wTime) / Double(subTokens.count))
                        for (sIdx, sub) in subTokens.enumerated() {
                            parsedWords.append(LyricWord(id: wIdx * 100 + sIdx, time: wTime + step * Double(sIdx), text: sub))
                        }
                    }
                }
                if !parsedWords.isEmpty {
                    let cleanText = parsedWords.map(\.text).joined(separator: " ")
                    return LyricLine(
                        id: idx,
                        time: item.time,
                        endTime: nextTime,
                        text: cleanText,
                        words: parsedWords,
                        hasWordTimestamps: true
                    )
                }
            }

            let isPureBg = item.rawText.hasPrefix("(") && item.rawText.hasSuffix(")") && item.rawText.count > 2
            return LyricLine(
                id: idx,
                time: item.time,
                endTime: nextTime,
                text: item.rawText,
                words: [],
                hasWordTimestamps: false,
                isBackground: isPureBg
            )
        }
    }

    private static func parseTimestamp(in source: String, match: NSTextCheckingResult) -> Double? {
        guard let minRange = Range(match.range(at: 1), in: source),
              let secRange = Range(match.range(at: 2), in: source),
              let minutes = Double(source[minRange]),
              let seconds = Double(source[secRange]) else {
            return nil
        }
        var fraction: Double = 0
        if match.range(at: 3).location != NSNotFound,
           let fracRange = Range(match.range(at: 3), in: source) {
            let fracStr = String(source[fracRange])
            if let fracVal = Double(fracStr) {
                fraction = fracVal / pow(10.0, Double(fracStr.count))
            }
        }
        return minutes * 60.0 + seconds + fraction
    }

    /// Parses TTML clock expressions like `01:23.456`, `00:01:23.456`, `83.456s`, or `83456ms`.
    static func parseTTMLTime(_ raw: String) -> Double? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasSuffix("ms"), let ms = Double(s.dropLast(2)) {
            return ms / 1000.0
        }
        if s.hasSuffix("s"), let sec = Double(s.dropLast(1)) {
            return sec
        }
        let parts = s.split(separator: ":").compactMap { Double($0) }
        switch parts.count {
        case 1: return parts[0]
        case 2: return parts[0] * 60.0 + parts[1]
        case 3: return parts[0] * 3600.0 + parts[1] * 60.0 + parts[2]
        default: return nil
        }
    }

    // MARK: - Title, Artist & Unicode Normalization

    /// Cleans invisible/zero-width characters, smart quotes, unusual dashes, and non-breaking spaces.
    static func sanitizeForSearch(_ text: String) -> String {
        var s = text
        let invisibleScalars: [Unicode.Scalar] = [
            "\u{200B}", "\u{200C}", "\u{200D}", "\u{FEFF}", "\u{00AD}", "\u{2060}"
        ]
        s.unicodeScalars.removeAll { invisibleScalars.contains($0) }
        s = s
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "ʼ", with: "'")
            .replacingOccurrences(of: "`", with: "'")
            .replacingOccurrences(of: "´", with: "'")
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "—", with: "-")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "‒", with: "-")
            .replacingOccurrences(of: "…", with: "...")
        return s
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    /// Disables automatic lyrics lookup for Demo / Sessions albums to avoid mismatched lyrics.
    static func isLyricsDisabledAlbum(_ albumTitle: String) -> Bool {
        let normalized = normalizeForCompare(sanitizeForSearch(albumTitle))
        guard !normalized.isEmpty else { return false }
        return normalized == "demo"
            || normalized.hasPrefix("demo ")
            || normalized == "demos"
            || normalized.hasPrefix("demos ")
            || normalized == "session"
            || normalized.hasPrefix("session ")
            || normalized == "sessions"
            || normalized.hasPrefix("sessions ")
    }

    private static func isInstrumentalTitle(_ title: String) -> Bool {
        let lower = title.lowercased()
        return lower.contains("instrumental") || lower.contains("karaoke") || lower.contains("off vocal")
    }

    private static func isLiveOrTimingVariantTitle(_ title: String) -> Bool {
        let lower = title.lowercased()
        let markers = [
            "live", "en vivo", "tour", "acoustic", "acústico", "unplugged",
            "slowed", "sped up", "reverb", "bbc", "vevo", "snl", "tiny desk",
            "apple music live", "spotify singles", "itunes"
        ]
        return markers.contains { lower.contains($0) }
    }

    private static func matchesLiveOrTimingMarker(recordTitle: String?, targetTitle: String) -> Bool {
        guard let recLower = recordTitle?.lowercased(), !recLower.isEmpty else {
            return false
        }
        let targetLower = targetTitle.lowercased()
        let pairs: [String] = [
            "live", "en vivo", "acoustic", "acústico", "unplugged",
            "slowed", "sped up", "reverb", "tour", "bbc", "vevo", "snl", "tiny desk"
        ]
        let required = pairs.filter { targetLower.contains($0) }
        if required.isEmpty { return true }
        return required.contains { recLower.contains($0) }
    }

    private static func isAlternateVersionTitle(_ title: String) -> Bool {
        let lower = title.lowercased()
        let markers = [
            "demo", "session", "acapella", "a capella", "stems",
            "unreleased", "leak", "live", "tour", "acoustic",
            "slowed", "sped up", "reverb", "alt ", "v1", "v2", "v3"
        ]
        return markers.contains { lower.contains($0) }
    }

    static func cleanTrackTitle(_ title: String) -> String {
        var s = sanitizeForSearch(title)

        let tagKeywords = #"(?:feat\.?|ft\.?|with|w\/|prod\.?|instrumental|karaoke|off vocal|demo|sessions?|studio sessions?|studio|a\s?capella|acapella|vocals? only|stems?|unreleased|leaked?|leak|remaster(?:ed)?|radio edit|single version|album version|explicit|clean|live.*|acoustic.*|tour.*|alt(?:ernate)?.*|extended.*|slowed.*|sped up.*|reverb.*|original mix|mix|version \d+|ver\.?\s*\d+|v\d+|snippet|early|rough|final|draft|og)"#

        let patterns = [
            #"\s*\("# + tagKeywords + #"\b[^)]*\)"#,
            #"\s*\["# + tagKeywords + #"\b[^\]]*\]"#,
            #"\s*[-–—]\s*"# + tagKeywords + #".*$"#,
            #"\s+(?:instrumental|karaoke|demo|sessions?|acapella|a\s?capella|unreleased|stems?|v\d+)$"#
        ]

        // Apply twice to catch chained suffixes like "Song (Demo) - Instrumental"
        for _ in 0..<2 {
            for pat in patterns {
                if let regex = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) {
                    let r = NSRange(s.startIndex..<s.endIndex, in: s)
                    s = regex.stringByReplacingMatches(in: s, options: [], range: r, withTemplate: "")
                }
            }
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Clean stray trailing punctuation
        while let last = s.last, "-–—,".contains(last) {
            s.removeLast()
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }

    private static func artistCandidates(_ artist: String) -> [String] {
        let normalized = sanitizeForSearch(artist)
            .replacingOccurrences(of: " feat. ", with: ",", options: .caseInsensitive)
            .replacingOccurrences(of: " ft. ", with: ",", options: .caseInsensitive)
            .replacingOccurrences(of: " w/ ", with: ",", options: .caseInsensitive)
            .replacingOccurrences(of: " & ", with: ",")
            .replacingOccurrences(of: " x ", with: ",", options: .caseInsensitive)
            .replacingOccurrences(of: " with ", with: ",", options: .caseInsensitive)
        return normalized
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Restores broken apostrophes commonly found in filenames (e.g. "I Don t Care" -> "I Don't Care").
    static func restoreContractions(_ text: String) -> String {
        var s = sanitizeForSearch(text)
        let replacements: [(String, String)] = [
            (#"\b(don)\s+t\b"#, "$1't"),
            (#"\b(can)\s+t\b"#, "$1't"),
            (#"\b(won)\s+t\b"#, "$1't"),
            (#"\b(didn)\s+t\b"#, "$1't"),
            (#"\b(doesn)\s+t\b"#, "$1't"),
            (#"\b(isn)\s+t\b"#, "$1't"),
            (#"\b(aren)\s+t\b"#, "$1't"),
            (#"\b(wasn)\s+t\b"#, "$1't"),
            (#"\b(weren)\s+t\b"#, "$1't"),
            (#"\b(wouldn)\s+t\b"#, "$1't"),
            (#"\b(couldn)\s+t\b"#, "$1't"),
            (#"\b(shouldn)\s+t\b"#, "$1't"),
            (#"\b(ain)\s+t\b"#, "$1't"),
            (#"\b(i)\s+m\b"#, "$1'm"),
            (#"\b(i)\s+ll\b"#, "$1'll"),
            (#"\b(i)\s+ve\b"#, "$1've"),
            (#"\b(you)\s+re\b"#, "$1're"),
            (#"\b(you)\s+ll\b"#, "$1'll"),
            (#"\b(we)\s+re\b"#, "$1're"),
            (#"\b(they)\s+re\b"#, "$1're"),
            (#"\b(it)\s+s\b"#, "$1's"),
            (#"\b(that)\s+s\b"#, "$1's"),
            (#"\b(what)\s+s\b"#, "$1's"),
            (#"\b(there)\s+s\b"#, "$1's"),
            (#"\b(she)\s+s\b"#, "$1's"),
            (#"\b(he)\s+s\b"#, "$1's"),
        ]
        for (pattern, template) in replacements {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let r = NSRange(s.startIndex..<s.endIndex, in: s)
                s = regex.stringByReplacingMatches(in: s, options: [], range: r, withTemplate: template)
            }
        }
        return s
    }

    private static func normalizeForCompare(_ text: String) -> String {
        let prepared = text
            .replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: "$", with: "s")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
        let allowed = prepared.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) || scalar == " " {
                return Character(scalar)
            }
            return " "
        }
        return String(allowed)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }
}

// MARK: - Lightweight Apple Music TTML Parser

private final class TTMLParser: NSObject, XMLParserDelegate {
    private struct SpanItem {
        let start: Double
        let end: Double
        let text: String
    }

    private var lines: [LyricLine] = []
    private var primaryAgent: String?
    private var inParagraph = false
    private var pStart: Double?
    private var pEnd: Double?
    private var pAgent: String?
    private var pPlainText = ""
    private var pSpans: [SpanItem] = []
    private var bgPlainText = ""
    private var bgSpans: [SpanItem] = []

    private var spanDepth = 0
    private var bgDepth = 0
    private var activeSpanStart: Double?
    private var activeSpanEnd: Double?
    private var activeSpanText = ""

    static func parse(_ xmlString: String) -> [LyricLine] {
        guard let data = xmlString.data(using: .utf8) else { return [] }
        let delegate = TTMLParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse() else { return [] }
        let sorted = delegate.lines.sorted { ($0.time ?? 0) < ($1.time ?? 0) }
        return sorted.enumerated().map { idx, line in
            LyricLine(
                id: idx,
                time: line.time,
                endTime: line.endTime,
                text: line.text,
                words: line.words,
                hasWordTimestamps: line.hasWordTimestamps,
                isBackground: line.isBackground,
                isOppositeAligned: line.isOppositeAligned
            )
        }
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let tag = elementName.lowercased()
        if tag == "p" {
            inParagraph = true
            pStart = attributeDict["begin"].flatMap(LyricsService.parseTTMLTime)
            pEnd = attributeDict["end"].flatMap(LyricsService.parseTTMLTime)
            let rawAgent = (attributeDict["ttm:agent"] ?? attributeDict["agent"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            pAgent = rawAgent.isEmpty ? nil : rawAgent
            if let a = pAgent {
                if primaryAgent == nil || (a == "v1" && primaryAgent != "v1") {
                    primaryAgent = a
                }
            }
            pPlainText = ""
            pSpans = []
            bgPlainText = ""
            bgSpans = []
            spanDepth = 0
            bgDepth = 0
            return
        }

        guard inParagraph else { return }

        if tag == "span" {
            let role = (attributeDict["ttm:role"] ?? attributeDict["role"] ?? "").lowercased()
            if role == "x-bg" || bgDepth > 0 {
                bgDepth += 1
                if let begin = attributeDict["begin"].flatMap(LyricsService.parseTTMLTime) {
                    spanDepth += 1
                    activeSpanStart = begin
                    activeSpanEnd = attributeDict["end"].flatMap(LyricsService.parseTTMLTime)
                    activeSpanText = ""
                }
                return
            }
            if let begin = attributeDict["begin"].flatMap(LyricsService.parseTTMLTime) {
                spanDepth += 1
                activeSpanStart = begin
                activeSpanEnd = attributeDict["end"].flatMap(LyricsService.parseTTMLTime)
                activeSpanText = ""
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inParagraph else { return }
        if spanDepth > 0 {
            activeSpanText += string
        } else if bgDepth > 0 {
            if string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if !bgSpans.isEmpty, let last = bgSpans.last, !(last.text.last?.isWhitespace ?? false) {
                    bgSpans[bgSpans.count - 1] = SpanItem(start: last.start, end: last.end, text: last.text + " ")
                }
            }
            bgPlainText += string
        } else {
            if string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if !pSpans.isEmpty, let last = pSpans.last, !(last.text.last?.isWhitespace ?? false) {
                    pSpans[pSpans.count - 1] = SpanItem(start: last.start, end: last.end, text: last.text + " ")
                }
            }
            pPlainText += string
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let tag = elementName.lowercased()
        if tag == "span" && inParagraph {
            if spanDepth > 0 {
                spanDepth -= 1
                if let start = activeSpanStart {
                    let end = activeSpanEnd ?? (start + 0.18)
                    let txt = activeSpanText
                    if !txt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if bgDepth > 0 {
                            bgSpans.append(SpanItem(start: start, end: max(end, start + 0.04), text: txt))
                            bgPlainText += txt
                        } else {
                            pSpans.append(SpanItem(start: start, end: max(end, start + 0.04), text: txt))
                            pPlainText += txt
                        }
                    }
                }
                activeSpanStart = nil
                activeSpanEnd = nil
                activeSpanText = ""
            }
            if bgDepth > 0 {
                bgDepth -= 1
            }
            return
        }

        if tag == "p" && inParagraph {
            defer {
                inParagraph = false
                pStart = nil
                pEnd = nil
                pAgent = nil
                pPlainText = ""
                pSpans = []
                bgPlainText = ""
                bgSpans = []
            }
            guard let start = pStart else { return }
            let end = pEnd ?? (pSpans.last?.end ?? (start + 4.0))

            let mainWords = groupSpans(pSpans, wordIDBase: lines.count * 1000)
            let mainText = mainWords.isEmpty
                ? pPlainText.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                : mainWords.map(\.text).joined(separator: " ")

            let isOpposite: Bool
            if let agent = pAgent, let primary = primaryAgent {
                isOpposite = (agent != primary)
            } else {
                isOpposite = false
            }

            if !mainText.isEmpty {
                let isPureBg = mainText.hasPrefix("(") && mainText.hasSuffix(")") && mainText.count > 2
                lines.append(
                    LyricLine(
                        id: lines.count,
                        time: start,
                        endTime: max(end, start + 0.15),
                        text: mainText,
                        words: mainWords,
                        hasWordTimestamps: !mainWords.isEmpty,
                        isBackground: isPureBg,
                        isOppositeAligned: isOpposite
                    )
                )
            }

            let bgWords = groupSpans(bgSpans, wordIDBase: lines.count * 1000 + 500)
            let bgText = bgWords.isEmpty
                ? bgPlainText.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                : bgWords.map(\.text).joined(separator: " ")
            if !bgText.isEmpty {
                let bgStart = bgWords.first?.time ?? start
                let bgEnd = bgWords.last?.endTime ?? end
                lines.append(
                    LyricLine(
                        id: lines.count,
                        time: bgStart,
                        endTime: max(bgEnd, bgStart + 0.15),
                        text: bgText,
                        words: bgWords,
                        hasWordTimestamps: !bgWords.isEmpty,
                        isBackground: true,
                        isOppositeAligned: isOpposite
                    )
                )
            }
        }
    }

    private func groupSpans(_ spans: [SpanItem], wordIDBase: Int) -> [LyricWord] {
        guard !spans.isEmpty else { return [] }
        var groupedWords: [LyricWord] = []
        var currentText = ""
        var currentStart: Double?
        var currentEnd: Double?
        var currentSyllables: [LyricSyllable] = []

        func flush() {
            let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, let wStart = currentStart {
                groupedWords.append(
                    LyricWord(
                        id: wordIDBase + groupedWords.count,
                        time: wStart,
                        text: trimmed,
                        endTime: currentEnd,
                        syllables: currentSyllables
                    )
                )
            }
            currentText = ""
            currentStart = nil
            currentEnd = nil
            currentSyllables = []
        }

        for sp in spans {
            let hasLeadingSpace = sp.text.first?.isWhitespace == true
            let hasTrailingSpace = sp.text.last?.isWhitespace == true
            let core = sp.text.trimmingCharacters(in: .whitespacesAndNewlines)

            if hasLeadingSpace && !currentText.isEmpty {
                flush()
            }
            if !core.isEmpty {
                if currentStart == nil { currentStart = sp.start }
                currentEnd = max(currentEnd ?? sp.end, sp.end)
                let charStart = currentText.count
                currentText += core
                currentSyllables.append(
                    LyricSyllable(
                        id: currentSyllables.count,
                        start: sp.start,
                        end: sp.end,
                        charStart: charStart,
                        charCount: core.count
                    )
                )
            }
            if hasTrailingSpace {
                flush()
            }
        }
        flush()
        return groupedWords
    }
}

/// Manages in-memory caching and formatting for on-device lyric translations (iOS 18+ Translation framework).
@MainActor
final class LyricsTranslationCache {
    static let shared = LyricsTranslationCache()
    private var cache: [String: [Int: String]] = [:]

    private init() {}

    private func key(trackId: String, targetLang: String) -> String {
        "\(trackId)|\(targetLang)"
    }

    func get(trackId: String, targetLang: String) -> [Int: String]? {
        cache[key(trackId: trackId, targetLang: targetLang)]
    }

    func set(_ translations: [Int: String], trackId: String, targetLang: String) {
        cache[key(trackId: trackId, targetLang: targetLang)] = translations
    }

    /// Strips outer parentheses from backing vocals/coros so Apple Translation translates naturally
    /// without breaking or losing punctuation.
    nonisolated static func prepareLineForTranslation(_ text: String) -> (core: String, wrappedInParens: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("(") && trimmed.hasSuffix(")") && trimmed.count > 2 {
            let inner = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty {
                return (inner, true)
            }
        }
        return (trimmed, false)
    }

    /// Restores parentheses around translated backing vocals/coros.
    nonisolated static func finalizeTranslatedLine(_ translated: String, wrappedInParens: Bool) -> String {
        let trimmed = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if wrappedInParens && !(trimmed.hasPrefix("(") && trimmed.hasSuffix(")")) {
            return "(\(trimmed))"
        }
        return trimmed
    }

    /// Returns false when the translated line is effectively identical to the original
    /// (e.g. "Oh, oh", "Yeah", "Bang bang"), preventing redundant duplicate subtitles.
    nonisolated static func shouldDisplayTranslation(original: String, translated: String) -> Bool {
        let cleanOrig = normalizeForComparison(original)
        let cleanTrans = normalizeForComparison(translated)
        guard !cleanTrans.isEmpty else { return false }
        return cleanOrig != cleanTrans
    }

    nonisolated private static func normalizeForComparison(_ s: String) -> String {
        s.lowercased()
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: .current)
            .unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init)
            .joined()
    }
}
