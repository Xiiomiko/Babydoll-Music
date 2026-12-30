import AVFoundation
import Foundation
import ObjectiveC
import UniformTypeIdentifiers

private var bmLoaderAssociatedKey: UInt8 = 0

/// Streams remote audio progressively to `AVPlayer` on the very first byte while simultaneously
/// saving received byte ranges into `AudioCache.shared.directory`.
/// Tracks a merged list of downloaded intervals so seeking anywhere in the track works reliably
/// and promotes the temp file to the permanent LRU cache only once `[0, totalLength)` is complete.
final class ProgressiveAudioLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private let trackID: String
    private let remoteURL: URL
    private let customHeaders: [String: String]
    private let mimeHint: String?
    private let cacheDirectory: URL

    private let queue = DispatchQueue(label: "bm.progressive.loader", qos: .userInitiated)
    private var session: URLSession!
    private var pendingRequests: [AVAssetResourceLoadingRequest] = []
    private var activeTask: URLSessionDataTask?
    private var activeTaskOffset: Int64 = 0
    private var activeTaskOriginOffset: Int64 = 0
    private var totalLength: Int64 = 0
    private var receivedHeaders = false
    private var supportsByteRanges = true
    private var detectedContentType: String?
    private var failureError: Error?

    // Merged sorted list of downloaded byte intervals [start, end)
    private var ranges: [(start: Int64, end: Int64)] = []
    private var tempFileURL: URL?
    private var fileHandle: FileHandle?
    private var headerBytes = Data()
    private var promoted = false
    private var isCancelled = false

    private static let maxChunkSlice: Int64 = 256 * 1024
    private static let seekRestartThreshold: Int64 = 512 * 1024
    private static let customScheme = "bm-cache"

    init(
        trackID: String,
        remoteURL: URL,
        cacheDirectory: URL,
        headers: [String: String] = [:],
        mimeHint: String? = nil
    ) {
        self.trackID = trackID
        self.remoteURL = remoteURL
        self.cacheDirectory = cacheDirectory
        self.customHeaders = headers
        self.mimeHint = mimeHint
        super.init()

        let ops = OperationQueue()
        ops.underlyingQueue = queue
        ops.maxConcurrentOperationCount = 1

        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 180
        config.httpMaximumConnectionsPerHost = 4

        let proxy = SessionProxy(loader: self)
        self.session = URLSession(configuration: config, delegate: proxy, delegateQueue: ops)
    }

    deinit {
        isCancelled = true
        activeTask?.cancel()
        session?.invalidateAndCancel()
        try? fileHandle?.close()
        if let tempFileURL, !promoted {
            try? FileManager.default.removeItem(at: tempFileURL)
        }
    }

    /// Creates an `AVURLAsset` backed by this loader. The asset retains the loader automatically
    /// because `AVAssetResourceLoader` keeps its delegate weakly.
    func makeAsset(fileExtension: String = "mp3") -> AVURLAsset {
        let safeID = trackID
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: " ", with: "_")
        var comps = URLComponents()
        comps.scheme = Self.customScheme
        comps.host = "audio"
        comps.path = "/\(safeID).\(fileExtension)"
        let proxyURL = comps.url ?? remoteURL
        let asset = AVURLAsset(url: proxyURL, options: [
            AVURLAssetPreferPreciseDurationAndTimingKey: false
        ])
        asset.resourceLoader.setDelegate(self, queue: queue)
        objc_setAssociatedObject(asset, &bmLoaderAssociatedKey, self, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return asset
    }

    // MARK: - AVAssetResourceLoaderDelegate

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        pendingRequests.append(loadingRequest)
        pumpRequests()
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        pendingRequests.removeAll { $0 === loadingRequest }
    }

    // MARK: - Interval Tracking

    private func recordRange(start: Int64, end: Int64) {
        guard end > start else { return }
        ranges.append((start, end))
        ranges.sort { $0.start < $1.start }
        var merged: [(start: Int64, end: Int64)] = []
        for r in ranges {
            if let last = merged.last, r.start <= last.end {
                merged[merged.count - 1].end = max(last.end, r.end)
            } else {
                merged.append(r)
            }
        }
        ranges = merged
    }

    /// Returns how many contiguous downloaded bytes exist starting at `offset`.
    private func availableLength(from offset: Int64) -> Int64 {
        for r in ranges {
            if offset >= r.start && offset < r.end {
                return r.end - offset
            }
            if r.start > offset {
                return 0
            }
        }
        return 0
    }

    private func isFullyDownloaded() -> Bool {
        guard totalLength > 0, let first = ranges.first else { return false }
        return first.start == 0 && first.end >= totalLength
    }

    private func nextMissingOffset(after offset: Int64 = 0) -> Int64? {
        guard totalLength > 0 else { return nil }
        var cursor = offset
        for r in ranges {
            if r.end <= cursor { continue }
            if r.start > cursor { return cursor }
            cursor = r.end
            if cursor >= totalLength { return nil }
        }
        return cursor < totalLength ? cursor : nil
    }

    // MARK: - Request Serving

    private func pumpRequests() {
        pendingRequests.removeAll { fulfill($0) }
        ensureActiveDownloadIfNeeded()
    }

    private func fulfill(_ request: AVAssetResourceLoadingRequest) -> Bool {
        if let error = failureError {
            request.finishLoading(with: error)
            return true
        }

        // Wait until we have actual HTTP headers before answering contentInformationRequest
        guard receivedHeaders else { return false }

        if let info = request.contentInformationRequest {
            if let contentType = resolvedUTI() {
                info.contentType = contentType
            }
            if totalLength > 0 {
                info.contentLength = totalLength
            }
            info.isByteRangeAccessSupported = supportsByteRanges
        }

        guard let dataReq = request.dataRequest else {
            request.finishLoading()
            return true
        }

        guard totalLength > 0 else { return false }

        let requestedEnd: Int64
        if dataReq.requestsAllDataToEndOfResource {
            requestedEnd = totalLength
        } else {
            requestedEnd = min(totalLength, dataReq.requestedOffset + Int64(dataReq.requestedLength))
        }

        if let handle = readHandle() {
            defer { try? handle.close() }
            while dataReq.currentOffset < requestedEnd {
                let avail = availableLength(from: dataReq.currentOffset)
                guard avail > 0 else { break }
                let remainingForReq = requestedEnd - dataReq.currentOffset
                let toRead = Int(min(avail, remainingForReq, Self.maxChunkSlice))
                guard toRead > 0 else { break }
                do {
                    try handle.seek(toOffset: UInt64(dataReq.currentOffset))
                    guard let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else { break }
                    dataReq.respond(with: chunk)
                } catch {
                    break
                }
            }
        }

        if dataReq.currentOffset >= requestedEnd {
            request.finishLoading()
            return true
        }
        return false
    }

    private func ensureActiveDownloadIfNeeded() {
        guard !isCancelled, failureError == nil else { return }

        // Find the earliest missing byte requested by any waiting AVAssetResourceLoadingRequest
        let neededOffset: Int64? = pendingRequests
            .compactMap { $0.dataRequest?.currentOffset }
            .filter { availableLength(from: $0) == 0 }
            .min()

        if let needed = neededOffset {
            if let running = activeTask {
                // If user sought far away from the running stream (or backwards), restart at needed offset
                let behind = needed < activeTaskOffset
                let farAhead = (needed - activeTaskOffset) > Self.seekRestartThreshold
                if behind || farAhead {
                    running.cancel()
                    activeTask = nil
                } else {
                    return
                }
            }
            startDownload(at: needed)
            return
        }

        // No waiting request; if a download is already running, let it finish cleanly
        if activeTask != nil { return }

        // If nobody is waiting and the file still has gaps (e.g., after seeking), fill them quietly
        if receivedHeaders, supportsByteRanges, !promoted, let gap = nextMissingOffset(after: 0) {
            startDownload(at: gap)
        }
    }

    private func startDownload(at offset: Int64) {
        var req = URLRequest(url: remoteURL, timeoutInterval: 25)
        req.networkServiceType = .avStreaming
        req.cachePolicy = .reloadIgnoringLocalCacheData
        for (k, v) in customHeaders {
            req.setValue(v, forHTTPHeaderField: k)
        }
        if offset > 0 || !receivedHeaders {
            req.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        }
        activeTaskOffset = offset
        activeTaskOriginOffset = offset
        let task = session.dataTask(with: req)
        activeTask = task
        task.resume()
    }

    private func prepareTempFileIfNeeded() {
        guard tempFileURL == nil else { return }
        let safeID = trackID
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: " ", with: "_")
        let partURL = cacheDirectory.appendingPathComponent("\(safeID).\(UUID().uuidString).part")
        FileManager.default.createFile(atPath: partURL.path, contents: nil)
        tempFileURL = partURL
        fileHandle = try? FileHandle(forWritingTo: partURL)
    }

    private func readHandle() -> FileHandle? {
        if promoted, let final = existingCachedURL() {
            return try? FileHandle(forReadingFrom: final)
        }
        guard let tempFileURL else { return nil }
        return try? FileHandle(forReadingFrom: tempFileURL)
    }

    private func existingCachedURL() -> URL? {
        let safeID = trackID.replacingOccurrences(of: "/", with: "-")
        for ext in ["m4a", "mp3", "aac", "flac", "wav"] {
            let url = cacheDirectory.appendingPathComponent("\(safeID).\(ext)")
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    private func resolvedUTI() -> String? {
        let mime = (detectedContentType ?? mimeHint ?? "").lowercased()
        if mime.contains("mp4") || mime.contains("m4a") || mime.contains("aac") {
            return AVFileType.m4a.rawValue
        }
        if mime.contains("mpeg") || mime.contains("mp3") {
            return AVFileType.mp3.rawValue
        }
        if mime.contains("wav") {
            return AVFileType.wav.rawValue
        }
        if mime.contains("flac") {
            return UTType("org.xiph.flac")?.identifier ?? "org.xiph.flac"
        }
        if headerBytes.count >= 8 {
            let bytes = [UInt8](headerBytes.prefix(12))
            if bytes.count >= 8, String(bytes: bytes[4..<8], encoding: .ascii) == "ftyp" {
                return AVFileType.m4a.rawValue
            }
            if bytes.count >= 4, String(bytes: bytes[0..<4], encoding: .ascii) == "fLaC" {
                return UTType("org.xiph.flac")?.identifier ?? "org.xiph.flac"
            }
            if bytes.count >= 4, String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF" {
                return AVFileType.wav.rawValue
            }
            if bytes.count >= 2, bytes[0] == 0xFF, (bytes[1] == 0xF1 || bytes[1] == 0xF9) {
                return AVFileType.m4a.rawValue
            }
        }
        return AVFileType.mp3.rawValue
    }

    private func detectExtension() -> String {
        if headerBytes.count >= 8 {
            let bytes = [UInt8](headerBytes.prefix(12))
            if bytes.count >= 8, String(bytes: bytes[4..<8], encoding: .ascii) == "ftyp" { return "m4a" }
            if bytes.count >= 4, String(bytes: bytes[0..<4], encoding: .ascii) == "fLaC" { return "flac" }
            if bytes.count >= 4, String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF" { return "wav" }
            if bytes.count >= 2, bytes[0] == 0xFF, (bytes[1] == 0xF1 || bytes[1] == 0xF9) { return "aac" }
        }
        let mime = (detectedContentType ?? mimeHint ?? "").lowercased()
        if mime.contains("mp4") || mime.contains("m4a") { return "m4a" }
        if mime.contains("aac") { return "aac" }
        if mime.contains("flac") { return "flac" }
        if mime.contains("wav") { return "wav" }
        return "mp3"
    }

    private func promoteTempFileToCacheIfComplete() {
        guard !promoted, isFullyDownloaded(), let tempFileURL else { return }
        try? fileHandle?.synchronize()
        try? fileHandle?.close()
        fileHandle = nil

        let safeID = trackID.replacingOccurrences(of: "/", with: "-")
        let ext = detectExtension()
        let destination = cacheDirectory.appendingPathComponent("\(safeID).\(ext)")
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: tempFileURL, to: destination)
            try? FileManager.default.setAttributes(
                [.modificationDate: Date()],
                ofItemAtPath: destination.path
            )
            self.tempFileURL = nil
            self.promoted = true
        } catch {
            // Keep temp file intact; next playback retries cleanly
        }
    }

    // MARK: - URLSession Events

    fileprivate func handleResponse(
        _ dataTask: URLSessionDataTask,
        _ response: URLResponse,
        completion: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard !isCancelled, activeTask === dataTask else {
            completion(.cancel)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            failureError = URLError(.badServerResponse)
            pumpRequests()
            completion(.cancel)
            return
        }
        guard (200...299).contains(http.statusCode) else {
            failureError = NSError(
                domain: "ProgressiveAudioLoader",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"]
            )
            pumpRequests()
            completion(.cancel)
            return
        }

        if let ct = http.value(forHTTPHeaderField: "Content-Type"), !ct.isEmpty {
            detectedContentType = ct
        }

        if let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = contentRange.lastIndex(of: "/"),
           let parsedTotal = Int64(contentRange[contentRange.index(after: slash)...].trimmingCharacters(in: .whitespacesAndNewlines)),
           parsedTotal > 0 {
            totalLength = parsedTotal
            supportsByteRanges = true
        } else if http.expectedContentLength > 0 {
            if http.statusCode == 206 {
                totalLength = activeTaskOriginOffset + http.expectedContentLength
                supportsByteRanges = true
            } else {
                totalLength = http.expectedContentLength
                activeTaskOffset = 0
                activeTaskOriginOffset = 0
                let acceptRanges = http.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased()
                supportsByteRanges = acceptRanges != "none"
            }
        }

        receivedHeaders = true
        prepareTempFileIfNeeded()
        pumpRequests()
        completion(.allow)
    }

    fileprivate func handleData(_ dataTask: URLSessionDataTask, _ data: Data) {
        guard !data.isEmpty, !isCancelled, activeTask === dataTask else { return }

        var payload = data
        if totalLength > 0 {
            let remaining = totalLength - activeTaskOffset
            guard remaining > 0 else { return }
            if Int64(payload.count) > remaining {
                payload = payload.prefix(Int(remaining))
            }
        }

        if activeTaskOffset == 0 && headerBytes.count < 16 {
            let need = min(16 - headerBytes.count, payload.count)
            headerBytes.append(payload.prefix(need))
        }

        if let handle = fileHandle {
            do {
                try handle.seek(toOffset: UInt64(activeTaskOffset))
                try handle.write(contentsOf: payload)
            } catch {
                // Non-fatal: still answer live requests if disk write hiccups
            }
        }

        let newEnd = activeTaskOffset + Int64(payload.count)
        recordRange(start: activeTaskOffset, end: newEnd)
        activeTaskOffset = newEnd

        pumpRequests()
    }

    fileprivate func handleComplete(_ dataTask: URLSessionTask, error: Error?) {
        guard activeTask === dataTask else { return }
        activeTask = nil
        if let error = error as? URLError, error.code == .cancelled {
            return
        }
        if let error {
            if !pendingRequests.isEmpty {
                failureError = error
            }
        } else {
            promoteTempFileToCacheIfComplete()
        }
        pumpRequests()
    }

    private final class SessionProxy: NSObject, URLSessionDataDelegate {
        weak var loader: ProgressiveAudioLoader?

        init(loader: ProgressiveAudioLoader) {
            self.loader = loader
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            loader?.handleResponse(dataTask, response, completion: completionHandler) ?? completionHandler(.cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            loader?.handleData(dataTask, data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            loader?.handleComplete(task, error: error)
        }
    }
}
