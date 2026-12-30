import CryptoKit
import UIKit

final class ImageCache {
    static let shared = ImageCache()

    private let memory = NSCache<NSURL, UIImage>()
    private let diskDirectory: URL
    private let lock = NSLock()
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]

    private init() {
        memory.countLimit = 220
        memory.totalCostLimit = 80 * 1024 * 1024 // 80 MB cap
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        diskDirectory = caches.appendingPathComponent("BabydollCovers", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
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

    func load(url: URL) async -> UIImage? {
        if let hit = memory.object(forKey: url as NSURL) {
            return hit
        }

        // Deduplicate concurrent requests for the same URL
        lock.lock()
        if let existing = inFlight[url] {
            lock.unlock()
            return await existing.value
        }

        let path = diskURL(for: url)
        let task = Task<UIImage?, Never>(priority: .userInitiated) { [weak self] in
            // 1. Check disk cache off the main thread
            if let data = try? Data(contentsOf: path), let img = UIImage(data: data) {
                if let self {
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
                      let img = UIImage(data: data) else { return nil }
                if let self {
                    self.memory.setObject(img, forKey: url as NSURL, cost: self.estimateCost(img))
                }
                try? data.write(to: path, options: .atomic)
                return img
            } catch {
                return nil
            }
        }
        inFlight[url] = task
        lock.unlock()

        let result = await task.value
        lock.lock()
        inFlight.removeValue(forKey: url)
        lock.unlock()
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
