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
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var lastUpdated: Date?

    private let cacheFileURL: URL
    private let etagKey = "bm_catalog_etag"

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        cacheFileURL = caches.appendingPathComponent("catalog_cache.json")
        loadFromDiskCache()
    }

    private func loadFromDiskCache() {
        guard let data = try? Data(contentsOf: cacheFileURL),
              let decoded = try? JSONDecoder().decode(CatalogResponse.self, from: data) else {
            return
        }
        apply(decoded)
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
            apply(decoded)
            lastUpdated = Date()

            let saveURL = cacheFileURL
            Task.detached(priority: .utility) {
                try? data.write(to: saveURL, options: .atomic)
            }
            if let etag = http.value(forHTTPHeaderField: "ETag") {
                UserDefaults.standard.set(etag, forKey: etagKey)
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
