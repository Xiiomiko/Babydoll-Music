import Foundation
import SwiftUI

@MainActor
final class CatalogService: ObservableObject {
    @Published private(set) var albums: [CatalogNode] = []
    @Published private(set) var singlesAndEPs: [CatalogNode] = []
    @Published private(set) var collaborations: [CatalogNode] = []
    @Published private(set) var videos: [VideoNode] = []
    @Published private(set) var allTracks: [PlayableTrack] = []
    @Published private(set) var tracksByID: [String: PlayableTrack] = [:]

    private struct SearchIndexEntry {
        let track: PlayableTrack
        let titleNorm: String
        let artistNorm: String
        let albumNorm: String
        let allWords: [String]
    }
    private var searchIndexByID: [String: SearchIndexEntry] = [:]
    private var searchIndexList: [SearchIndexEntry] = []

    static func normalizeSearchText(_ raw: String) -> String {
        let folded = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let scalars = folded.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) {
                return Character(scalar)
            }
            return " "
        }
        return String(scalars)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private static func isWithinOneEdit(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let ca = Array(a), cb = Array(b)
        let la = ca.count, lb = cb.count
        if abs(la - lb) > 1 { return false }
        var i = 0, j = 0, edits = 0
        while i < la && j < lb {
            if ca[i] == cb[j] {
                i += 1; j += 1
            } else {
                edits += 1
                if edits > 1 { return false }
                if la > lb { i += 1 }
                else if lb > la { j += 1 }
                else { i += 1; j += 1 }
            }
        }
        if i < la || j < lb { edits += 1 }
        return edits <= 1
    }

    func searchTracks(
        query: String,
        candidates: [PlayableTrack]? = nil,
        isFavorite: (String) -> Bool,
        playCount: (String) -> Int,
        limit: Int = 80
    ) -> [PlayableTrack] {
        let normQuery = Self.normalizeSearchText(query)
        guard !normQuery.isEmpty else { return [] }
        let queryWords = normQuery.split(separator: " ").map(String.init)
        guard !queryWords.isEmpty else { return [] }

        let entries: [SearchIndexEntry]
        if let candidates {
            entries = candidates.compactMap { t in
                if let cached = searchIndexByID[t.id] { return cached }
                let tn = Self.normalizeSearchText(t.title)
                let an = Self.normalizeSearchText(t.artist)
                let aln = Self.normalizeSearchText(t.collectionTitle)
                let words = (tn + " " + an + " " + aln).split(separator: " ").map(String.init)
                return SearchIndexEntry(track: t, titleNorm: tn, artistNorm: an, albumNorm: aln, allWords: words)
            }
        } else {
            entries = searchIndexList
        }

        func rank(for entry: SearchIndexEntry) -> Int {
            if entry.titleNorm == normQuery { return 0 }
            if entry.titleNorm.hasPrefix(normQuery) { return 1 }
            if entry.titleNorm.contains(normQuery) { return 2 }
            if queryWords.allSatisfy({ entry.titleNorm.contains($0) }) { return 2 }
            if queryWords.contains(where: { entry.artistNorm.contains($0) }) { return 3 }
            if queryWords.contains(where: { entry.albumNorm.contains($0) }) { return 4 }
            return 5
        }

        func sortAndLimit(_ matches: [(entry: SearchIndexEntry, rank: Int)]) -> [PlayableTrack] {
            let sorted = matches.sorted { lhs, rhs in
                if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
                let lf = isFavorite(lhs.entry.track.id)
                let rf = isFavorite(rhs.entry.track.id)
                if lf != rf { return lf }
                let lc = playCount(lhs.entry.track.id)
                let rc = playCount(rhs.entry.track.id)
                if lc != rc { return lc > rc }
                return lhs.entry.titleNorm < rhs.entry.titleNorm
            }
            return Array(sorted.prefix(limit).map { $0.entry.track })
        }

        var exactMatches: [(SearchIndexEntry, Int)] = []
        for entry in entries {
            let allMatch = queryWords.allSatisfy { w in
                entry.titleNorm.contains(w) || entry.artistNorm.contains(w) || entry.albumNorm.contains(w)
            }
            if allMatch {
                exactMatches.append((entry, rank(for: entry)))
            }
        }
        if !exactMatches.isEmpty {
            return sortAndLimit(exactMatches)
        }

        // Tolerancia de 1 error tipográfico para palabras de 5 o más caracteres
        var fuzzyMatches: [(SearchIndexEntry, Int)] = []
        for entry in entries {
            let allFuzzy = queryWords.allSatisfy { w in
                if entry.titleNorm.contains(w) || entry.artistNorm.contains(w) || entry.albumNorm.contains(w) {
                    return true
                }
                guard w.count >= 5 else { return false }
                return entry.allWords.contains { candidateWord in
                    abs(candidateWord.count - w.count) <= 1 && Self.isWithinOneEdit(w, candidateWord)
                }
            }
            if allFuzzy {
                fuzzyMatches.append((entry, rank(for: entry)))
            }
        }
        return sortAndLimit(fuzzyMatches)
    }
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var lastUpdated: Date?

    private let cacheFileURL: URL
    private let etagKey = "bm_catalog_etag"
    /// Evita que una lectura de disco retrasada pise una respuesta más nueva de la red.
    private var hasNetworkCatalog = false

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        cacheFileURL = caches.appendingPathComponent("catalog_cache.json")
        loadFromDiskCacheInBackground()
    }

    private func loadFromDiskCacheInBackground() {
        let url = cacheFileURL
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let data = try? Data(contentsOf: url),
                  let decoded = try? JSONDecoder().decode(CatalogResponse.self, from: data) else {
                return
            }
            await MainActor.run {
                guard let self, !self.hasNetworkCatalog else { return }
                self.apply(decoded)
            }
        }
    }

    func loadCatalog(forceRefresh: Bool = false) async {
        if isLoading { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        var request = URLRequest(url: AppConfig.catalogURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !forceRefresh,
           !allTracks.isEmpty,
           let savedETag = UserDefaults.standard.string(forKey: etagKey),
           !savedETag.isEmpty {
            request.setValue(savedETag, forHTTPHeaderField: "If-None-Match")
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                errorMessage = "Respuesta inválida del servidor."
                return
            }

            if http.statusCode == 304 && !allTracks.isEmpty {
                lastUpdated = Date()
                return
            }

            guard (200...299).contains(http.statusCode) else {
                if allTracks.isEmpty {
                    errorMessage = "No se pudo cargar el catálogo (\(http.statusCode))."
                }
                return
            }

            // Decode JSON off the main actor so scrolling stays fluid during refresh
            let decoded = try await Task.detached(priority: .userInitiated) {
                try JSONDecoder().decode(CatalogResponse.self, from: data)
            }.value
            hasNetworkCatalog = true
            apply(decoded)
            lastUpdated = Date()

            let saveURL = cacheFileURL
            let etag = http.value(forHTTPHeaderField: "ETag")
            let etagStorageKey = etagKey
            Task.detached(priority: .utility) {
                do {
                    try data.write(to: saveURL, options: .atomic)
                    if let etag, !etag.isEmpty {
                        UserDefaults.standard.set(etag, forKey: etagStorageKey)
                    }
                } catch {
                    // No guardar el ETag si falló la escritura para evitar respuestas 304 con caché vieja
                }
            }
        } catch {
            if allTracks.isEmpty {
                errorMessage = "Sin conexión al catálogo. Reintenta en unos segundos."
            }
        }
    }

    private func apply(_ response: CatalogResponse) {
        let rawAlbums = response.albums ?? []
        let rawCollabs = response.collaborations ?? []

        albums = rawAlbums.filter { !$0.isSingleOrEP }
        collaborations = rawCollabs.filter { !$0.isSingleOrEP }
        singlesAndEPs = rawAlbums.filter { $0.isSingleOrEP } + rawCollabs.filter { $0.isSingleOrEP }
        videos = response.videos ?? []

        var collected: [PlayableTrack] = []
        var byID: [String: PlayableTrack] = [:]

        for node in rawAlbums {
            for t in node.allTracksRecursive() where byID[t.id] == nil {
                byID[t.id] = t
                collected.append(t)
            }
        }
        for node in rawCollabs {
            for t in node.allTracksRecursive() where byID[t.id] == nil {
                byID[t.id] = t
                collected.append(t)
            }
        }

        allTracks = collected
        tracksByID = byID
        var idxList: [SearchIndexEntry] = []
        var idxMap: [String: SearchIndexEntry] = [:]
        idxList.reserveCapacity(collected.count)
        for t in collected {
            let tn = Self.normalizeSearchText(t.title)
            let an = Self.normalizeSearchText(t.artist)
            let aln = Self.normalizeSearchText(t.collectionTitle)
            let words = (tn + " " + an + " " + aln).split(separator: " ").map(String.init)
            let entry = SearchIndexEntry(track: t, titleNorm: tn, artistNorm: an, albumNorm: aln, allWords: words)
            idxList.append(entry)
            idxMap[t.id] = entry
        }
        searchIndexList = idxList
        searchIndexByID = idxMap
    }

    func allCollections() -> [CatalogNode] {
        albums + singlesAndEPs + collaborations
    }

    func clearCache() {
        try? FileManager.default.removeItem(at: cacheFileURL)
        UserDefaults.standard.removeObject(forKey: etagKey)
    }

    func diskCacheBytes() -> Int64 {
        let size = (try? cacheFileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return Int64(size)
    }
}
