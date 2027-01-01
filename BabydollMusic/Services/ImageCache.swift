import CryptoKit
import ImageIO
import UIKit

final class ImageCache {
    static let shared = ImageCache()

    private let memory = NSCache<NSURL, UIImage>()
    private let diskDirectory: URL
    private let lock = NSLock()
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]
    private let maxDiskCacheBytes: Int64 = 200 * 1024 * 1024 // ~200 MB
    private var writeCountSincePrune = 0

    /// Tamaño máximo en píxeles de pantalla para imágenes de interfaz (evita decodificar 4K en RAM).
    static let defaultDisplayMaxPixelSize: CGFloat = {
        let maxSide = max(UIScreen.main.bounds.width, UIScreen.main.bounds.height)
        let scaled = maxSide * UIScreen.main.scale
        return min(max(scaled, 600), 1440)
    }()

    private init() {
        memory.countLimit = 220
        memory.totalCostLimit = 80 * 1024 * 1024 // 80 MB cap
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        diskDirectory = caches.appendingPathComponent("BabydollCovers", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
        schedulePruneDiskCache()
    }

    private func decodeImage(from data: Data, maxPixelSize: CGFloat?) -> UIImage? {
        guard let maxPixelSize, maxPixelSize > 0 else {
            return UIImage(data: data)
        }
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return UIImage(data: data)
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxPixelSize)
        ]
        if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
            return UIImage(cgImage: cg)
        }
        return UIImage(data: data)
    }

    private func schedulePruneDiskCache() {
        let dir = diskDirectory
        let limit = maxDiskCacheBytes
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            var entries: [(url: URL, size: Int64, modified: Date)] = []
            var total: Int64 = 0
            for url in items {
                guard let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else {
                    continue
                }
                let size = Int64(vals.fileSize ?? 0)
                let modified = vals.contentModificationDate ?? .distantPast
                entries.append((url, size, modified))
                total += size
            }
            guard total > limit else { return }

            entries.sort { $0.modified < $1.modified }
            for entry in entries where total > limit {
                if (try? fm.removeItem(at: entry.url)) != nil {
                    total -= entry.size
                }
            }
        }
    }

    private func diskURL(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return diskDirectory.appendingPathComponent(hex + ".img")
    }

    private func estimateCost(_ image: UIImage) -> Int {
        guard let cg = image.cgImage else { return 0 }
        return cg.bytesPerRow * cg.height
    }

    /// Fast synchronous lookup (memory first, never blocks fast UI scrolls with large waits)
    func image(for url: URL) -> UIImage? {
        if let hit = memory.object(forKey: url as NSURL) {
            return hit
        }
        return nil
    }

    /// Carga y cachea una imagen. Para UI se reduce al tamaño de pantalla vía ImageIO;
    /// pasa `maxPixelSize: nil` para descargas o metadatos que requieren resolución completa.
    func load(url: URL, maxPixelSize: CGFloat? = defaultDisplayMaxPixelSize) async -> UIImage? {
        let shouldCacheInMemory = (maxPixelSize != nil)
        if shouldCacheInMemory, let hit = memory.object(forKey: url as NSURL) {
            return hit
        }

        // Deduplicate concurrent requests for the same URL (solo para copias de UI)
        if shouldCacheInMemory {
            lock.lock()
            if let existing = inFlight[url] {
                lock.unlock()
                return await existing.value
            }
        }

        let path = diskURL(for: url)
        let task = Task<UIImage?, Never>(priority: .userInitiated) { [weak self] in
            // 1. Check disk cache off the main thread
            if let data = try? Data(contentsOf: path),
               let img = self?.decodeImage(from: data, maxPixelSize: maxPixelSize) ?? UIImage(data: data) {
                if shouldCacheInMemory, let self {
                    self.memory.setObject(img, forKey: url as NSURL, cost: self.estimateCost(img))
                }
                // Actualiza fecha de acceso para LRU por fecha de modificación
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: path.path)
                return img
            }
            // Archivos locales (fondo de artista elegido por el usuario): no hay
            // respuesta HTTP, así que se leen directo y no se copian a la caché de disco
            if url.isFileURL {
                guard let data = try? Data(contentsOf: url),
                      let img = self?.decodeImage(from: data, maxPixelSize: maxPixelSize) ?? UIImage(data: data) else { return nil }
                if shouldCacheInMemory, let self {
                    self.memory.setObject(img, forKey: url as NSURL, cost: self.estimateCost(img))
                }
                return img
            }
            // 2. Fetch over network
            do {
                var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 25)
                request.httpShouldHandleCookies = false
                request.setValue("image/jpeg,image/png,image/webp,*/*;q=0.8", forHTTPHeaderField: "Accept")
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      let img = self?.decodeImage(from: data, maxPixelSize: maxPixelSize) ?? UIImage(data: data) else { return nil }
                if shouldCacheInMemory, let self {
                    self.memory.setObject(img, forKey: url as NSURL, cost: self.estimateCost(img))
                }
                try? data.write(to: path, options: .atomic)
                if let self {
                    self.lock.lock()
                    self.writeCountSincePrune += 1
                    let shouldPrune = self.writeCountSincePrune >= 16
                    if shouldPrune { self.writeCountSincePrune = 0 }
                    self.lock.unlock()
                    if shouldPrune {
                        self.schedulePruneDiskCache()
                    }
                }
                return img
            } catch {
                return nil
            }
        }

        if shouldCacheInMemory {
            inFlight[url] = task
            lock.unlock()
        }

        let result = await task.value

        if shouldCacheInMemory {
            lock.lock()
            inFlight.removeValue(forKey: url)
            lock.unlock()
        }
        return result
    }

    func loadFirstAvailable(urls: [URL]) async -> UIImage? {
        var seen = Set<String>()
        for url in urls {
            if seen.insert(url.absoluteString).inserted {
                if let img = await load(url: url) {
                    return img
                }
            }
        }
        return nil
    }

    func clearAll() {
        lock.lock()
        inFlight.values.forEach { $0.cancel() }
        inFlight.removeAll()
        lock.unlock()
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: diskDirectory)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
    }

    func cacheSizeBytes() -> Int64 {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: diskDirectory,
            includingPropertiesForKeys: [.fileSizeKey]
        ) else { return 0 }
        return items.reduce(0) { sum, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return sum + Int64(size)
        }
    }
}
