import Foundation

/// Caché LRU persistente en disco (hasta 250 MB) para reproducción instantánea sin re-descargar.
/// Protege siempre la canción actual y las adyacentes en la cola.
@MainActor
final class AudioCache {
    static let shared = AudioCache()

    nonisolated let directory: URL
    private let maxBytes: Int64 = 250 * 1024 * 1024 // 250 MB
    private var downloads: [String: Task<URL?, Never>] = [:]
    private let extensions = ["mp3", "m4a", "aac", "flac", "wav"]

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.allowsExpensiveNetworkAccess = true
        return URLSession(configuration: config)
    }()

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = caches.appendingPathComponent("audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func baseName(_ id: String) -> String {
        id.replacingOccurrences(of: "/", with: "-")
    }

    func localURL(for id: String) -> URL? {
        for ext in extensions {
            let url = directory.appendingPathComponent("\(baseName(id)).\(ext)")
            if FileManager.default.fileExists(atPath: url.path) {
                // Marca uso reciente para la política LRU
                try? FileManager.default.setAttributes(
                    [.modificationDate: Date()],
                    ofItemAtPath: url.path
                )
                return url
            }
        }
        return nil
    }

    /// Devuelve el archivo local, descargándolo si hace falta. No descarga dos veces lo mismo.
    func fetch(id: String, url: URL, highPriority: Bool = false) async -> URL? {
        if let local = localURL(for: id) { return local }
        if let running = downloads[id] { return await running.value }
        let dlSession = self.session
        let task = Task<URL?, Never> { [weak self] in
            var request = URLRequest(url: url, timeoutInterval: 45)
            // En descargas de baja prioridad (precarga), respetar Modo de datos reducidos
            request.allowsConstrainedNetworkAccess = highPriority
            request.networkServiceType = .avStreaming
            guard let downloaded = try? await dlSession.download(for: request),
                  let http = downloaded.1 as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  !Task.isCancelled,
                  let self else { return nil }
            return self.store(temp: downloaded.0, id: id)
        }
        downloads[id] = task
        let result = await task.value
        if downloads[id] == task { downloads[id] = nil }
        return result
    }

    /// Guarda el archivo con la extensión correcta para que iOS lo abra a la primera.
    private func store(temp: URL, id: String) -> URL? {
        var head: [UInt8] = []
        if let handle = try? FileHandle(forReadingFrom: temp) {
            head = [UInt8]((try? handle.read(upToCount: 12)) ?? Data())
            try? handle.close()
        }
        guard head.count == 12 else { return nil }
        let ext: String
        if String(bytes: head[4..<8], encoding: .ascii) == "ftyp" {
            ext = "m4a"
        } else if String(bytes: head[0..<4], encoding: .ascii) == "fLaC" {
            ext = "flac"
        } else if String(bytes: head[0..<4], encoding: .ascii) == "RIFF" {
            ext = "wav"
        } else if head[0] == 0xFF && (head[1] == 0xF1 || head[1] == 0xF9) {
            ext = "aac"
        } else {
            ext = "mp3"
        }
        let destination = directory.appendingPathComponent("\(baseName(id)).\(ext)")
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: temp, to: destination)
            try? FileManager.default.setAttributes(
                [.modificationDate: Date()],
                ofItemAtPath: destination.path
            )
            return destination
        } catch {
            return nil
        }
    }

    func remove(_ id: String) {
        if let url = localURL(for: id) { try? FileManager.default.removeItem(at: url) }
    }

    /// Mantiene los archivos en caché hasta el límite LRU de 250 MB, protegiendo la ventana activa.
    /// No cancela la descarga de la canción actual ni de las próximas.
    func trim(keeping protectedIDs: Set<String>) {
        let protectedNames = Set(protectedIDs.map { baseName($0) })
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []

        var totalBytes: Int64 = 0
        var evictable: [(url: URL, size: Int64, date: Date)] = []

        for file in files {
            let vals = try? file.resourceValues(forKeys: Set(keys))
            let size = Int64(vals?.fileSize ?? 0)
            let date = vals?.contentModificationDate ?? .distantPast
            totalBytes += size
            let name = file.deletingPathExtension().lastPathComponent
            if !protectedNames.contains(name) {
                evictable.append((file, size, date))
            }
        }

        guard totalBytes > maxBytes else { return }
        evictable.sort { $0.date < $1.date } // más antiguos primero

        for entry in evictable {
            guard totalBytes > maxBytes else { break }
            try? fm.removeItem(at: entry.url)
            totalBytes -= entry.size
        }
    }

    func clearAll() {
        for (_, task) in downloads {
            task.cancel()
        }
        downloads.removeAll()
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files {
            try? FileManager.default.removeItem(at: file)
        }
    }

    nonisolated func sizeBytes() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(Int64(0)) { total, file in
            total + Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }
}
