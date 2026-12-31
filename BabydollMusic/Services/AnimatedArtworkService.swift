import Foundation

/// Resolves Apple Music animated cover HLS (.m3u8) URLs via https://artwork.m8tec.top.
/// - Registers album-level resolved URLs against child `trackID`s in memory so tracks inside
///   generic subsections ("Album", "Demos", "Sessions", etc.) show their video instantly in
///   `NowPlayingView`.
/// - Falls back to searching by `artist + track` for subsection tracks or tracks played directly.
/// - Only persists positive `.m3u8` hits to UserDefaults so transient errors never block a cover.
actor AnimatedArtworkService {
    static let shared = AnimatedArtworkService()

    private let baseURL = "https://artwork.m8tec.top"
    private let cacheKey = "bm_animated_artwork_cache_v6"

    private static let sharedCacheKey = "bm_animated_artwork_cache_v6"
    private static let syncLock = NSLock()
    private static var syncCacheLoaded = false
    private static var syncCache: [String: String] = [:]
    private struct TrackArtworkBinding {
        let url: URL
        let albumNorm: String
    }

    private static var syncTrackIDToURL: [String: TrackArtworkBinding] = [:]
    private static let missTTLSeconds: TimeInterval = 15

    private var cache: [String: String] = [:]
    private var sessionMisses: [String: TimeInterval] = [:]
    private var cachedAmpWebToken: (token: String, expiresAt: Date)? = nil
    private var trackIDToURL: [String: TrackArtworkBinding] = [:]
    private var inFlight: [String: Task<URL?, Never>] = [:]
    private let session: URLSession

    private static let genericSubsectionNames: Set<String> = [
        "album", "álbum", "álbuns", "albums",
        "single", "singles", "ep", "eps",
        "sessions", "demos", "demo",
        "a cappella", "acapella", "acapellas", "a cappellas",
        "instrumental", "instrumentals", "instrumentales",
        "deluxe", "slightly deluxe", "slightly deluxe and also live",
        "bonus", "bonus tracks", "live", "en vivo",
        "remixes", "remix", "editions", "edition", "standard"
    ]

    /// Qualifiers indicating a distinct release/edition with its own artwork
    /// (e.g. "Petal, Bundle", "iTunes Version", "Live") that must NOT inherit
    /// the main album's animated artwork via generic artist+track fallback.
    private static let distinctReleaseQualifiers: [String] = [
        "bundle", "itunes", "exclusive", "collector", "target",
        "japan", "anniversary", "expanded", "slightly deluxe",
        "live", "tour", "unplugged", "acoustic", "bbc", "vevo",
        "snl", "tiny desk", "apple music live", "spotify singles",
        "remix", "remixes", "instrumental", "instrumentals",
        "acapella", "a cappella", "demo", "demos", "session", "sessions",
        "bonus", "commentary", "soundtrack", "sped up", "slowed"
    ]

    private static func normalizeAlbumTitle(_ raw: String) -> String {
        let lower = raw.lowercased()
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let cleaned = lower.replacingOccurrences(
            of: "[^a-z0-9]+",
            with: " ",
            options: .regularExpression
        )
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isDistinctReleaseAlbum(_ album: String) -> Bool {
        let norm = normalizeAlbumTitle(album)
        guard !norm.isEmpty else { return false }
        let padded = " \(norm) "
        return distinctReleaseQualifiers.contains { q in
            padded.contains(" \(q) ")
        }
    }

    private static func returnedJSONMatchesAlbum(_ json: Any, expectedAlbum: String) -> Bool {
        let expNorm = normalizeAlbumTitle(expectedAlbum)
        guard !expNorm.isEmpty else { return true }

        // Extract candidate album/title strings from top-level response or nested result dicts
        var foundTitles: [String] = []
        func collectAlbumNames(_ val: Any, depth: Int) {
            guard depth <= 3 else { return }
            if let dict = val as? [String: Any] {
                for key in ["album", "albumName", "collectionName", "name", "title"] {
                    if let str = dict[key] as? String {
                        let t = str.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !t.isEmpty { foundTitles.append(t) }
                    }
                }
                for key in ["data", "result", "results", "artwork", "attributes"] {
                    if let child = dict[key] {
                        collectAlbumNames(child, depth: depth + 1)
                    }
                }
            } else if let arr = val as? [Any] {
                for item in arr.prefix(5) {
                    collectAlbumNames(item, depth: depth + 1)
                }
            }
        }
        collectAlbumNames(json, depth: 0)

        // If the API returned no album metadata at all, be conservative for distinct editions.
        if foundTitles.isEmpty {
            return !isDistinctReleaseAlbum(expectedAlbum)
        }

        let expTokens = Set(expNorm.split(separator: " ").map(String.init))
        let requiredQualifiers = distinctReleaseQualifiers.filter { q in
            (" \(expNorm) ").contains(" \(q) ")
        }

        for candidate in foundTitles {
            let candNorm = normalizeAlbumTitle(candidate)
            if candNorm.isEmpty { continue }
            if candNorm == expNorm { return true }

            let candPadded = " \(candNorm) "
            let allQualifiersMatch = requiredQualifiers.allSatisfy { q in
                candPadded.contains(" \(q) ")
            }
            if !allQualifiersMatch { continue }

            let candTokens = Set(candNorm.split(separator: " ").map(String.init))
            if !expTokens.isEmpty && !candTokens.isEmpty {
                let overlap = expTokens.intersection(candTokens).count
                let union = expTokens.union(candTokens).count
                if Double(overlap) / Double(union) >= 0.75 {
                    return true
                }
            }
        }
        return false
    }

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 5.0
        config.timeoutIntervalForResource = 10.0
        config.waitsForConnectivity = false
        self.session = URLSession(configuration: config)

        if let saved = UserDefaults.standard.dictionary(forKey: cacheKey) as? [String: String] {
            self.cache = saved.filter { !$0.value.isEmpty && $0.value != "__NONE__" }
        }
    }

    private static func ensureSyncCacheLoadedLocked() {
        guard !syncCacheLoaded else { return }
        syncCacheLoaded = true
        if let saved = UserDefaults.standard.dictionary(forKey: sharedCacheKey) as? [String: String] {
            syncCache = saved.filter { !$0.value.isEmpty && $0.value != "__NONE__" }
        }
    }

    /// Synchronous frame-0 cache lookup so `NowPlayingView` and `YouTubeCollectionView`
    /// render cached animated covers instantly with zero square-cover flash and clear
    /// old animated covers immediately on track change.
    nonisolated static func cachedTallURLSync(
        artist: String,
        album: String,
        track: String? = nil,
        coverHint: String? = nil,
        trackID: String? = nil
    ) -> URL? {
        syncLock.lock()
        defer { syncLock.unlock() }
        ensureSyncCacheLoadedLocked()

        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAlbum = album.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTrack = track?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanHint = coverHint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !cleanArtist.isEmpty, (!cleanAlbum.isEmpty || !cleanTrack.isEmpty) else { return nil }

        let reqAlbumNorm = normalizeAlbumTitle(cleanAlbum)
        let reqIsGeneric = genericSubsectionNames.contains(cleanAlbum.lowercased())
        if let trackID, !trackID.isEmpty, let binding = syncTrackIDToURL[trackID] {
            if reqAlbumNorm.isEmpty || reqIsGeneric || (!binding.albumNorm.isEmpty && binding.albumNorm == reqAlbumNorm) {
                return binding.url
            }
        }

        let key = makeCacheKeyStatic(
            artist: cleanArtist,
            album: cleanAlbum,
            track: cleanTrack,
            coverHint: cleanHint,
            preferSquare: false
        )
        if let cached = syncCache[key], let url = URL(string: cached) {
            return url
        }
        // Fallback check without coverHint when the same track/album was resolved elsewhere
        if !cleanHint.isEmpty {
            let fallbackKey = makeCacheKeyStatic(
                artist: cleanArtist,
                album: cleanAlbum,
                track: cleanTrack,
                coverHint: "",
                preferSquare: false
            )
            if let cached = syncCache[fallbackKey], let url = URL(string: cached) {
                return url
            }
        }
        return nil
    }

    private static func recordSyncCache(key: String, url: URL, trackID: String?, album: String) {
        syncLock.lock()
        defer { syncLock.unlock() }
        ensureSyncCacheLoadedLocked()
        syncCache[key] = url.absoluteString
        if let trackID, !trackID.isEmpty {
            syncTrackIDToURL[trackID] = TrackArtworkBinding(url: url, albumNorm: normalizeAlbumTitle(album))
        }
    }

    private static func recordSyncTracks(_ trackIDs: [String], url: URL, album: String) {
        syncLock.lock()
        defer { syncLock.unlock() }
        ensureSyncCacheLoadedLocked()
        let norm = normalizeAlbumTitle(album)
        for id in trackIDs where !id.isEmpty {
            syncTrackIDToURL[id] = TrackArtworkBinding(url: url, albumNorm: norm)
        }
    }

    private static func clearSyncCache() {
        syncLock.lock()
        defer { syncLock.unlock() }
        syncCache.removeAll()
        syncTrackIDToURL.removeAll()
        syncCacheLoaded = true
    }

    func clearCache() {
        cache.removeAll()
        sessionMisses.removeAll()
        trackIDToURL.removeAll()
        Self.clearSyncCache()
        UserDefaults.standard.removeObject(forKey: cacheKey)
    }

    /// Associates all tracks belonging to a parent album (e.g. "Petal" -> "Album"/"Demos")
    /// with the album's resolved animated `.m3u8` URL so `NowPlayingView` plays it immediately.
    func registerTracks(_ trackIDs: [String], url: URL, album: String = "") {
        let norm = Self.normalizeAlbumTitle(album)
        for id in trackIDs where !id.isEmpty {
            trackIDToURL[id] = TrackArtworkBinding(url: url, albumNorm: norm)
        }
        Self.recordSyncTracks(trackIDs, url: url, album: album)
    }

    func resolveSquareURL(
        artist: String,
        album: String,
        track: String? = nil,
        coverHint: String? = nil,
        trackID: String? = nil
    ) async -> URL? {
        await resolveURL(
            artist: artist,
            album: album,
            track: track,
            coverHint: coverHint,
            trackID: trackID,
            preferSquare: true
        )
    }

    func resolveTallURL(
        artist: String,
        album: String,
        track: String? = nil,
        coverHint: String? = nil,
        trackID: String? = nil
    ) async -> URL? {
        await resolveURL(
            artist: artist,
            album: album,
            track: track,
            coverHint: coverHint,
            trackID: trackID,
            preferSquare: false
        )
    }

    func resolveURL(
        artist: String,
        album: String,
        track: String? = nil,
        coverHint: String? = nil,
        trackID: String? = nil,
        preferSquare: Bool
    ) async -> URL? {
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAlbum = album.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTrack = track?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanHint = coverHint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        guard !cleanArtist.isEmpty, (!cleanAlbum.isEmpty || !cleanTrack.isEmpty) else { return nil }

        let reqAlbumNorm = Self.normalizeAlbumTitle(cleanAlbum)
        let reqIsGeneric = Self.genericSubsectionNames.contains(cleanAlbum.lowercased())
        if !preferSquare, let trackID, !trackID.isEmpty, let binding = trackIDToURL[trackID] {
            if reqAlbumNorm.isEmpty || reqIsGeneric || (!binding.albumNorm.isEmpty && binding.albumNorm == reqAlbumNorm) {
                return binding.url
            }
        }

        let key = makeCacheKey(
            artist: cleanArtist,
            album: cleanAlbum,
            track: cleanTrack,
            coverHint: cleanHint,
            preferSquare: preferSquare
        )
        if let cached = cache[key], let url = URL(string: cached) {
            if !preferSquare, let trackID, !trackID.isEmpty {
                trackIDToURL[trackID] = TrackArtworkBinding(url: url, albumNorm: reqAlbumNorm)
            }
            return url
        }
        if let missedAt = sessionMisses[key] {
            if Date().timeIntervalSince1970 - missedAt < Self.missTTLSeconds {
                return nil
            }
            sessionMisses.removeValue(forKey: key)
        }

        if let existingTask = inFlight[key] {
            return await existingTask.value
        }

        let isGenericAlbum = Self.genericSubsectionNames.contains(cleanAlbum.lowercased())
        let isDistinctEdition = !isGenericAlbum && Self.isDistinctReleaseAlbum(cleanAlbum)

        let task = Task<URL?, Never> { [weak self] in
            guard let self else { return nil }

            // For distinct editions (e.g. "Petal, Bundle", "Live", "iTunes"), ONLY accept
            // an exact album match verified against returned metadata so they never steal
            // the standard album's animated cover.
            if isDistinctEdition {
                if let found = await self.fetchM3U8(
                    queryItems: [
                        URLQueryItem(name: "artist", value: cleanArtist),
                        URLQueryItem(name: "album", value: cleanAlbum)
                    ],
                    preferSquare: preferSquare,
                    verifyAlbumName: cleanAlbum
                ) {
                    return found
                }
                return nil
            }

            // 1. Prioritize searching by artist + track FIRST (handles generic section names like "Album" / "Álbum")
            if !cleanTrack.isEmpty {
                if let found = await self.fetchM3U8(
                    queryItems: [
                        URLQueryItem(name: "artist", value: cleanArtist),
                        URLQueryItem(name: "track", value: cleanTrack)
                    ],
                    preferSquare: preferSquare
                ) {
                    return found
                }
            }

            // 2. If album is a real name (not a generic subsection like "Album" / "Demos"), search artist + album (+ track)
            if !cleanAlbum.isEmpty && !isGenericAlbum {
                if let found = await self.fetchM3U8(
                    queryItems: [
                        URLQueryItem(name: "artist", value: cleanArtist),
                        URLQueryItem(name: "album", value: cleanAlbum)
                    ] + (cleanTrack.isEmpty ? [] : [URLQueryItem(name: "track", value: cleanTrack)]),
                    preferSquare: preferSquare,
                    verifyAlbumName: cleanAlbum
                ) {
                    return found
                }
            }

            if !cleanTrack.isEmpty {
                // 3. Fallback: try album=track (handles singles and track-titled releases)
                if let found = await self.fetchM3U8(
                    queryItems: [
                        URLQueryItem(name: "artist", value: cleanArtist),
                        URLQueryItem(name: "album", value: cleanTrack)
                    ],
                    preferSquare: preferSquare
                ) {
                    return found
                }
            }

            // 4. Retry album without track if step 1 had a track filter that missed
            if !cleanAlbum.isEmpty && !isGenericAlbum && !cleanTrack.isEmpty {
                if let found = await self.fetchM3U8(
                    queryItems: [
                        URLQueryItem(name: "artist", value: cleanArtist),
                        URLQueryItem(name: "album", value: cleanAlbum)
                    ],
                    preferSquare: preferSquare,
                    verifyAlbumName: cleanAlbum
                ) {
                    return found
                }
            }

            // 5. Independent source #2 (no Developer account needed):
            //    amp-api.music.apple.com with Apple's public web player token -> editorialVideo
            let webTermAlbum = isGenericAlbum ? cleanTrack : (cleanAlbum.isEmpty ? cleanTrack : cleanAlbum)
            if !webTermAlbum.isEmpty {
                if let found = await self.fetchM3U8FromAmpAPI(
                    artist: cleanArtist,
                    album: webTermAlbum,
                    preferSquare: preferSquare
                ) {
                    return found
                }
            }

            // 6. Independent source #3 (HTML fallback):
            //    iTunes Search API -> music.apple.com album HTML -> extract direct mvod.itunes.apple.com .m3u8
            if !webTermAlbum.isEmpty {
                if let found = await self.fetchM3U8FromAppleMusicWeb(
                    artist: cleanArtist,
                    album: webTermAlbum,
                    preferSquare: preferSquare
                ) {
                    return found
                }
            }

            return nil
        }

        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil

        if let result {
            cache[key] = result.absoluteString
            sessionMisses.removeValue(forKey: key)
            if !preferSquare, let trackID, !trackID.isEmpty {
                trackIDToURL[trackID] = TrackArtworkBinding(url: result, albumNorm: reqAlbumNorm)
            }
            if !preferSquare {
                Self.recordSyncCache(key: key, url: result, trackID: trackID, album: cleanAlbum)
            }
            persistCache()
        } else if !Task.isCancelled {
            // Short TTL in memory so transient network blips recover automatically without restarting the app
            sessionMisses[key] = Date().timeIntervalSince1970
        }

        return result
    }

    /// Discovers Apple Music's public web-player bearer token from `music.apple.com` (cached 24h).
    private func fetchPublicAmpToken() async -> String? {
        if let cached = cachedAmpWebToken, Date() < cached.expiresAt {
            return cached.token
        }
        guard let homeURL = URL(string: "https://music.apple.com/us/browse") else { return nil }
        var homeReq = URLRequest(url: homeURL, timeoutInterval: 5.0)
        homeReq.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        guard let (homeData, homeResp) = try? await session.data(for: homeReq),
              let hHTTP = homeResp as? HTTPURLResponse, (200...299).contains(hHTTP.statusCode),
              let html = String(data: homeData, encoding: .utf8) else {
            return nil
        }
        guard let jsMatch = Self.firstCaptureMatch(pattern: #"src="(/assets/index[^"]+\.js)""#, in: html),
              let jsURL = URL(string: "https://music.apple.com\(jsMatch)") else {
            return nil
        }
        var jsReq = URLRequest(url: jsURL, timeoutInterval: 6.0)
        jsReq.setValue("https://music.apple.com/", forHTTPHeaderField: "Referer")
        guard let (jsData, jsResp) = try? await session.data(for: jsReq),
              let jHTTP = jsResp as? HTTPURLResponse, (200...299).contains(jHTTP.statusCode),
              let js = String(data: jsData, encoding: .utf8) else {
            return nil
        }
        guard let token = Self.firstCaptureMatch(pattern: #"(eyJh[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)"#, in: js) else {
            return nil
        }
        cachedAmpWebToken = (token, Date().addingTimeInterval(24 * 60 * 60))
        return token
    }

    /// Queries Apple's public web catalog API (`amp-api.music.apple.com`) using the auto-discovered
    /// web-player JWT (no paid Apple Developer account required) for `editorialVideo` HLS streams.
    private func fetchM3U8FromAmpAPI(artist: String, album: String, preferSquare: Bool) async -> URL? {
        guard let token = await fetchPublicAmpToken() else { return nil }
        let term = "\(artist) \(album)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty,
              let encoded = term.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let searchURL = URL(string: "https://itunes.apple.com/search?term=\(encoded)&entity=album&limit=4") else {
            return nil
        }
        guard let (data, resp) = try? await session.data(from: searchURL),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else {
            return nil
        }

        let targetAlbumNorm = Self.normalizeAlbumTitle(album)
        let targetArtistNorm = Self.normalizeAlbumTitle(artist)
        var collectionIDs: [String] = []
        for item in results {
            let colName = Self.normalizeAlbumTitle(item["collectionName"] as? String ?? "")
            let artName = Self.normalizeAlbumTitle(item["artistName"] as? String ?? "")
            guard !artName.isEmpty && (artName.contains(targetArtistNorm) || targetArtistNorm.contains(artName)) else {
                continue
            }
            if !targetAlbumNorm.isEmpty && !colName.isEmpty && colName != targetAlbumNorm {
                let tTok = Set(targetAlbumNorm.split(separator: " "))
                let cTok = Set(colName.split(separator: " "))
                let overlap = tTok.intersection(cTok).count
                let union = max(1, tTok.union(cTok).count)
                if Double(overlap) / Double(union) < 0.65 { continue }
            }
            if let cid = item["collectionId"] as? Int {
                collectionIDs.append(String(cid))
            }
        }

        for cid in collectionIDs.prefix(2) {
            guard let ampURL = URL(string: "https://amp-api.music.apple.com/v1/catalog/us/albums/\(cid)?extend=editorialVideo") else {
                continue
            }
            var req = URLRequest(url: ampURL, timeoutInterval: 5.0)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
            req.setValue("https://music.apple.com/", forHTTPHeaderField: "Referer")
            guard let (ampData, ampResp) = try? await session.data(for: req),
                  let aHTTP = ampResp as? HTTPURLResponse, (200...299).contains(aHTTP.statusCode),
                  let ampJSON = try? JSONSerialization.jsonObject(with: ampData) as? [String: Any],
                  let dataArr = ampJSON["data"] as? [[String: Any]],
                  let attrs = dataArr.first?["attributes"] as? [String: Any],
                  let ev = attrs["editorialVideo"] as? [String: Any] else {
                continue
            }
            let tallStr = (ev["motionDetailTall"] as? [String: Any])?["video"] as? String
                ?? (ev["motionTallVideo3x4"] as? [String: Any])?["video"] as? String
            let squareStr = (ev["motionDetailSquare"] as? [String: Any])?["video"] as? String
                ?? (ev["motionSquareVideo1x1"] as? [String: Any])?["video"] as? String
            let ordered = preferSquare ? [squareStr, tallStr] : [tallStr, squareStr]
            if let found = ordered.compactMap({ $0 }).compactMap({ URL(string: $0) }).first {
                return found
            }
        }
        return nil
    }

    /// Free public fallback that requires NO Apple Developer account:
    /// 1) Looks up the album's `collectionViewUrl` via the public iTunes Search API.
    /// 2) Reads the public `music.apple.com` page HTML and extracts direct Apple HLS `.m3u8` artwork URLs.
    private func fetchM3U8FromAppleMusicWeb(artist: String, album: String, preferSquare: Bool) async -> URL? {
        let term = "\(artist) \(album)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty,
              let encoded = term.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let searchURL = URL(string: "https://itunes.apple.com/search?term=\(encoded)&entity=album&limit=4") else {
            return nil
        }

        do {
            let (data, resp) = try await session.data(from: searchURL)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["results"] as? [[String: Any]] else {
                return nil
            }

            let targetAlbumNorm = Self.normalizeAlbumTitle(album)
            let targetArtistNorm = Self.normalizeAlbumTitle(artist)

            var candidatePageURLs: [URL] = []
            for item in results {
                let colName = Self.normalizeAlbumTitle(item["collectionName"] as? String ?? "")
                let artName = Self.normalizeAlbumTitle(item["artistName"] as? String ?? "")
                guard !artName.isEmpty && (artName.contains(targetArtistNorm) || targetArtistNorm.contains(artName)) else {
                    continue
                }
                if !targetAlbumNorm.isEmpty && !colName.isEmpty && colName != targetAlbumNorm {
                    let tTok = Set(targetAlbumNorm.split(separator: " "))
                    let cTok = Set(colName.split(separator: " "))
                    let overlap = tTok.intersection(cTok).count
                    let union = max(1, tTok.union(cTok).count)
                    if Double(overlap) / Double(union) < 0.65 { continue }
                }
                if let urlStr = item["collectionViewUrl"] as? String,
                   let pageURL = URL(string: urlStr) {
                    candidatePageURLs.append(pageURL)
                }
            }

            for pageURL in candidatePageURLs.prefix(2) {
                var req = URLRequest(url: pageURL, timeoutInterval: 8)
                req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
                req.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
                guard let (htmlData, pageResp) = try? await session.data(for: req),
                      let pageHTTP = pageResp as? HTTPURLResponse, (200...299).contains(pageHTTP.statusCode),
                      let html = String(data: htmlData, encoding: .utf8) else {
                    continue
                }
                let unescaped = html
                    .replacingOccurrences(of: "\\/", with: "/")
                    .replacingOccurrences(of: "\\u0026", with: "&")

                // Extract direct HLS mvod.itunes.apple.com .m3u8 URLs from embedded JSON
                let pattern = "https://mvod\\.itunes\\.apple\\.com/[^\\s\\\"\\'<>]+\\.m3u8"
                if let regex = try? NSRegularExpression(pattern: pattern) {
                    let ns = unescaped as NSString
                    let matches = regex.matches(in: unescaped, range: NSRange(location: 0, length: ns.length))
                    var tallURL: URL?
                    var squareURL: URL?
                    var firstURL: URL?
                    for m in matches {
                        let str = ns.substring(with: m.range)
                        guard let u = URL(string: str) else { continue }
                        if firstURL == nil { firstURL = u }
                        // Inspect small window before the URL for editorialVideo variant label
                        let lookbackStart = max(0, m.range.location - 140)
                        let context = ns.substring(with: NSRange(location: lookbackStart, length: m.range.location - lookbackStart)).lowercased()
                        if context.contains("motiondetailtall") || context.contains("motiontall") {
                            tallURL = u
                        } else if context.contains("motiondetailsquare") || context.contains("motionsquare") {
                            squareURL = u
                        }
                    }
                    if preferSquare, let sq = squareURL ?? tallURL ?? firstURL {
                        return sq
                    } else if let tl = tallURL ?? squareURL ?? firstURL {
                        return tl
                    }
                }
            }
            return nil
        } catch {
            return nil
        }
    }

    private func fetchM3U8(queryItems: [URLQueryItem], preferSquare: Bool, verifyAlbumName: String? = nil) async -> URL? {
        var components = URLComponents(string: "\(baseURL)/api/v1/artwork/search")
        components?.queryItems = queryItems
        guard let url = components?.url else { return nil }

        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("BabydollMusic-iOS", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) else {
                return nil
            }
            if let verifyAlbumName, !verifyAlbumName.isEmpty {
                guard Self.returnedJSONMatchesAlbum(json, expectedAlbum: verifyAlbumName) else {
                    return nil
                }
            }
            return Self.extractBestM3U8URL(from: json, preferSquare: preferSquare)
        } catch {
            return nil
        }
    }

    private func makeCacheKey(
        artist: String,
        album: String,
        track: String,
        coverHint: String,
        preferSquare: Bool
    ) -> String {
        Self.makeCacheKeyStatic(
            artist: artist,
            album: album,
            track: track,
            coverHint: coverHint,
            preferSquare: preferSquare
        )
    }

    nonisolated private static func makeCacheKeyStatic(
        artist: String,
        album: String,
        track: String,
        coverHint: String,
        preferSquare: Bool
    ) -> String {
        let variant = preferSquare ? "sq" : "tall"
        let isGeneric = genericSubsectionNames.contains(album.lowercased())
        if isGeneric && !track.isEmpty {
            return "\(variant)::\(artist.lowercased())::trk::\(track.lowercased())"
        }
        if !coverHint.isEmpty {
            return "\(variant)::cover::\(coverHint)"
        }
        if !track.isEmpty {
            return "\(variant)::\(artist.lowercased())::\(album.lowercased())::\(track.lowercased())"
        }
        return "\(variant)::\(artist.lowercased())::\(album.lowercased())"
    }

    private func persistCache() {
        if cache.count > 400 {
            let overflow = cache.count - 400
            for key in cache.keys.prefix(overflow) {
                cache.removeValue(forKey: key)
            }
        }
        UserDefaults.standard.set(cache, forKey: cacheKey)
    }

    private static func extractBestM3U8URL(from value: Any, preferSquare: Bool) -> URL? {
        var candidates: [(key: String, url: String)] = []
        collectM3U8(from: value, currentKey: "", into: &candidates)

        guard !candidates.isEmpty else { return nil }

        func score(_ item: (key: String, url: String)) -> Int {
            let k = item.key.lowercased()
            let u = item.url.lowercased()
            var s = 0
            let isSquare = k.contains("square") || k.contains("1x1") || u.contains("1x1") || u.contains("square")
            let isTall = k.contains("tall") || k.contains("portrait") || k.contains("3x4") || u.contains("3x4")
            let isVideo = k.contains("video") || k.contains("hls") || k.contains("m3u8") || k.contains("stream")
            if preferSquare {
                if isSquare { s += 100 }
                if isTall { s -= 40 }
            } else {
                if isTall { s += 100 }
                if isSquare { s -= 20 }
            }
            if isVideo { s += 20 }
            if u.hasPrefix("https://") { s += 5 }
            return s
        }

        guard let best = candidates.max(by: { score($0) < score($1) }) else {
            return nil
        }

        return normalizeURLString(best.url)
    }

    private static func collectM3U8(from value: Any, currentKey: String, into out: inout [(key: String, url: String)]) {
        if let dict = value as? [String: Any] {
            for (k, v) in dict {
                let nextKey = currentKey.isEmpty ? k : "\(currentKey).\(k)"
                collectM3U8(from: v, currentKey: nextKey, into: &out)
            }
        } else if let array = value as? [Any] {
            for item in array {
                collectM3U8(from: item, currentKey: currentKey, into: &out)
            }
        } else if let str = value as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().contains(".m3u8") {
                out.append((key: currentKey, url: trimmed))
            }
        }
    }

    private static func normalizeURLString(_ raw: String) -> URL? {
        if raw.hasPrefix("//") {
            return URL(string: "https:\(raw)")
        }
        return URL(string: raw)
    }

    // MARK: - Automatic Apple Music Artist Assets (video .m3u8, banner, logo PNG, profile photo)

    struct ArtistAssets: Sendable {
        let videoURL: URL?
        let bannerURL: URL?
        let logoURL: URL?
        let profileURL: URL?
    }

    private struct CachedArtistAssets: Codable {
        let videoURL: String?
        let bannerURL: String?
        let logoURL: String?
        let profileURL: String?
        let expiresAt: TimeInterval

        var asAssets: ArtistAssets {
            ArtistAssets(
                videoURL: videoURL.flatMap(URL.init(string:)),
                bannerURL: bannerURL.flatMap(URL.init(string:)),
                logoURL: logoURL.flatMap(URL.init(string:)),
                profileURL: profileURL.flatMap(URL.init(string:))
            )
        }
    }

    private static let artistAssetsCacheKey = "bm_artist_assets_cache_v11"
    private let artistAssetsTTL: TimeInterval = 48 * 3600 // 48h auto-refresh
    private static let assetsLock = NSLock()
    nonisolated(unsafe) private static var artistAssetsSyncStore: [String: CachedArtistAssets] = [:]
    nonisolated(unsafe) private static var artistAssetsLoaded = false
    private var artistAssetsInFlight: [String: Task<ArtistAssets?, Never>] = [:]

    private static func loadArtistAssetsSyncIfNeeded() {
        assetsLock.lock()
        defer { assetsLock.unlock() }
        guard !artistAssetsLoaded else { return }
        artistAssetsLoaded = true
        if let data = UserDefaults.standard.data(forKey: artistAssetsCacheKey),
           let decoded = try? JSONDecoder().decode([String: CachedArtistAssets].self, from: data) {
            artistAssetsSyncStore = decoded
        }
    }

    /// Synchronous cache lookup so views render cached logo/avatar/video on frame 0 without flashing old data.
    nonisolated static func cachedArtistAssetsSync(for artist: String) -> ArtistAssets? {
        let key = artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        loadArtistAssetsSyncIfNeeded()
        assetsLock.lock()
        let entry = artistAssetsSyncStore[key]
        assetsLock.unlock()
        return entry?.asAssets
    }

    private func saveArtistAssetsCache(key: String, entry: CachedArtistAssets) {
        Self.loadArtistAssetsSyncIfNeeded()
        Self.assetsLock.lock()
        Self.artistAssetsSyncStore[key] = entry
        if Self.artistAssetsSyncStore.count > 120 {
            let now = Date().timeIntervalSince1970
            Self.artistAssetsSyncStore = Self.artistAssetsSyncStore.filter { $0.value.expiresAt > now }
        }
        let snapshot = Self.artistAssetsSyncStore
        Self.assetsLock.unlock()
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: Self.artistAssetsCacheKey)
        }
    }

    /// Resolves Apple Music artist motion video (.m3u8), editorial banner, PNG logo, and
    /// profile photo from `<script id="serialized-server-data">` with a 48h expiring cache.
    func resolveArtistAssets(artist: String) async -> ArtistAssets? {
        let key = artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        Self.loadArtistAssetsSyncIfNeeded()

        let now = Date().timeIntervalSince1970
        Self.assetsLock.lock()
        let cachedEntry = Self.artistAssetsSyncStore[key]
        Self.assetsLock.unlock()
        if let cachedEntry, cachedEntry.expiresAt > now {
            if let vStr = cachedEntry.videoURL,
               let vURL = URL(string: vStr),
               LockScreenAnimatedArtworkCache.cachedMP4URLSync(for: vURL) == nil {
                Task.detached(priority: .utility) {
                    ArtworkVideoAssetCache.shared.prewarm(url: vURL)
                    _ = await LockScreenAnimatedArtworkCache.shared.localMP4URL(for: vURL)
                }
            }
            return cachedEntry.asAssets
        }

        if let task = artistAssetsInFlight[key] {
            return await task.value
        }

        let task = Task<ArtistAssets?, Never> { [weak self] in
            guard let self else { return nil }
            let fetched = await self.fetchArtistAssetsFromAppleMusic(artist: artist)
            return fetched
        }
        artistAssetsInFlight[key] = task
        let result = await task.value
        artistAssetsInFlight[key] = nil

        if let result {
            let entry = CachedArtistAssets(
                videoURL: result.videoURL?.absoluteString,
                bannerURL: result.bannerURL?.absoluteString,
                logoURL: result.logoURL?.absoluteString,
                profileURL: result.profileURL?.absoluteString,
                expiresAt: now + artistAssetsTTL
            )
            saveArtistAssetsCache(key: key, entry: entry)
            // Pre-warm hero video stream, local MP4 cache, and logo/banner images in background
            // so opening the artist page plays immediately with zero extra photo extraction.
            let videoToWarm = result.videoURL
            let logoToWarm = result.logoURL
            let bannerToWarm = result.bannerURL
            Task.detached(priority: .utility) {
                if let v = videoToWarm {
                    ArtworkVideoAssetCache.shared.prewarm(url: v)
                    _ = await LockScreenAnimatedArtworkCache.shared.localMP4URL(for: v)
                }
                let imgs = [logoToWarm, bannerToWarm].compactMap { $0 }
                if !imgs.isEmpty {
                    _ = await ImageCache.shared.loadFirstAvailable(urls: imgs)
                }
            }
        }
        return result
    }

    private func fetchArtistAssetsFromAppleMusic(artist: String) async -> ArtistAssets? {
        guard let encoded = artist.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let searchURL = URL(string: "https://itunes.apple.com/search?term=\(encoded)&entity=musicArtist&limit=3") else {
            return nil
        }
        do {
            let (data, resp) = try await session.data(from: searchURL)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["results"] as? [[String: Any]] else {
                return nil
            }
            let normalizeName: (String) -> String = { s in
                s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                    .replacingOccurrences(of: "&", with: " and ")
                    .replacingOccurrences(of: "+", with: " and ")
                    .replacingOccurrences(of: "[^a-zA-Z0-9]+", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let targetName = normalizeName(artist)
            guard let best = results.first(where: {
                normalizeName(($0["artistName"] as? String) ?? "") == targetName
            }),
                  let linkStr = best["artistLinkUrl"] as? String,
                  let pageURL = URL(string: linkStr) else {
                return nil
            }

            var req = URLRequest(url: pageURL, timeoutInterval: 10)
            req.setValue(
                "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
                forHTTPHeaderField: "User-Agent"
            )
            req.setValue("es-US,es;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
            let (htmlData, htmlResp) = try await session.data(for: req)
            guard let htmlHTTP = htmlResp as? HTTPURLResponse, (200...299).contains(htmlHTTP.statusCode),
                  let html = String(data: htmlData, encoding: .utf8) else {
                return nil
            }

            var videoURL: URL? = nil
            var bannerURL: URL? = nil
            var logoURL: URL? = nil
            var profileURL: URL? = nil

            // 1. Parse <script id="serialized-server-data"> JSON if present
            let scriptJSON = Self.extractSerializedServerDataJSON(from: html)
            if let scriptJSON {
                var m3u8Candidates: [(key: String, url: String)] = []
                Self.collectM3U8(from: scriptJSON, currentKey: "", into: &m3u8Candidates)
                let excludedVideoContexts = [
                    "album", "single", "song", "lockup", "shelf", "latestrelease",
                    "playlist", "movie", "film", "documentary", "musicvideo", "trailer",
                    "episode", "show", "podcast", "radio", "station", "concert", "interview"
                ]
                let cleanArtistVideos = m3u8Candidates.filter { cand in
                    let lk = cand.key.lowercased()
                    let lu = cand.url.lowercased()
                    if excludedVideoContexts.contains(where: { lk.contains($0) }) { return false }
                    if lu.contains("musicvideo") || lu.contains("trailer") { return false }
                    return true
                }
                let preferredMotion = cleanArtistVideos.first {
                    let lk = $0.key.lowercased()
                    return lk.contains("header") || lk.contains("superhero") || lk.contains("centeredfullscreen") || lk.contains("artistheader")
                } ?? cleanArtistVideos.first {
                    let lk = $0.key.lowercased()
                    return lk.contains("artist") && (lk.contains("motion") || lk.contains("video") || lk.contains("hero") || lk.contains("tall") || lk.contains("editorial"))
                } ?? cleanArtistVideos.first {
                    let lk = $0.key.lowercased()
                    return lk.contains("motiondetail") || lk.contains("editorialvideo") || lk.contains("hero")
                } ?? cleanArtistVideos.first
                if let m3u8 = preferredMotion {
                    videoURL = Self.normalizeURLString(m3u8.url)
                }

                var imageHits: [(key: String, url: String)] = []
                Self.collectMZStaticTemplates(from: scriptJSON, currentKey: "", into: &imageHits)

                // Strictly match ONLY the artist's own header wordmark PNG (never movie/video/doc/album logos).
                // Artists without a custom Apple Music PNG logo (e.g. Billie Eilish) fall back to clean text.
                let isValidArtistLogo: (String, String) -> Bool = { k, u in
                    let lk = k.lowercased()
                    let lu = u.lowercased()
                    let excludedContexts = [
                        "movie", "film", "documentary", "musicvideo", "video", "trailer",
                        "episode", "show", "podcast", "radio", "station", "playlist",
                        "album", "single", "concert", "interview", "poster", "card",
                        "lockup", "blurry", "thumbnail", "cover", "banner", "background",
                        "superhero", "avatar", "profile"
                    ]
                    if excludedContexts.contains(where: { lk.contains($0) }) {
                        return false
                    }
                    // Reject opaque JPEGs — Apple Music artist wordmarks are transparent PNGs / {f} templates
                    if lu.hasSuffix(".jpg") || lu.hasSuffix(".jpeg") {
                        return false
                    }
                    let lastPart = lk.split(separator: ".").last.map(String.init) ?? lk
                    let keyLooksLikeArtistLogo = lk.contains("artistlogo")
                        || lk.contains("titlelogo")
                        || lk.contains("wordmark")
                        || (lk.contains("header") && (lastPart.contains("logo") || lastPart.contains("wordmark")))
                    let urlLooksLikeArtistLogo = lu.contains("/artistlogo") || lu.contains("wordmark")
                    return keyLooksLikeArtistLogo || urlLooksLikeArtistLogo
                }
                if let logoHit = imageHits.first(where: { isValidArtistLogo($0.key, $0.url) }) {
                    logoURL = Self.formatMZStaticURL(logoHit.url, width: 2400, height: 800, ext: "png", crop: "bb")
                }
                // Prefer dedicated Apple Music editorial banner art (distinct from the circular avatar).
                let isLogoURL: (String, String) -> Bool = { k, u in
                    let lk = k.lowercased(); let lu = u.lowercased()
                    return lk.contains("logo") || lk.contains("wordmark") || lu.contains("logo")
                }
                if let bannerHit = imageHits.first(where: {
                    let lk = $0.key.lowercased()
                    let isBannerKey = lk.contains("centeredfullscreenbackground")
                        || lk.contains("storeflowcase")
                        || lk.contains("editorialartwork")
                        || lk.contains("fullscreen")
                        || lk.contains("superhero")
                        || lk.contains("banner")
                        || lk.contains("hero")
                    return isBannerKey && !isLogoURL($0.key, $0.url) && !lk.contains("avatar") && !lk.contains("profile") && !lk.contains("similar") && !lk.contains("related") && !lk.contains("alsolike") && !lk.contains("suggested")
                }) {
                    bannerURL = Self.formatMZStaticURL(bannerHit.url, width: 2400, height: 1350, ext: "jpg", crop: "cc")
                }
                // Strictly pick ONLY the artist's real Apple Music profile/avatar photo —
                // never motion video posters, dandelion/still frames, album covers, or banners.
                // If none matches, leave nil so YouTube Music's real artist portrait stays intact.
                let excludedProfileContexts = [
                    "video", "motion", "flowcase", "poster", "preview", "still",
                    "album", "single", "song", "playlist", "lockup", "shelf",
                    "movie", "film", "documentary", "trailer", "episode", "show",
                    "podcast", "radio", "station", "concert", "interview",
                    "similar", "related", "alsolike", "fansalso", "suggested",
                    "centeredfullscreenbackground", "editorialartwork", "superhero",
                    "fullscreen", "banner", "background", "hero", "logo", "wordmark"
                ]
                let isCleanProfileHit: (String, String) -> Bool = { k, u in
                    let lk = k.lowercased()
                    let lu = u.lowercased()
                    if excludedProfileContexts.contains(where: { lk.contains($0) }) { return false }
                    if isLogoURL(k, u) { return false }
                    if lu.contains("motion") || lu.contains("video") || lu.contains("poster") { return false }
                    return true
                }
                if let avatarHit = imageHits.first(where: {
                    let lk = $0.key.lowercased()
                    return (lk.contains("avatar") || lk.contains("profile")) && isCleanProfileHit($0.key, $0.url)
                }) {
                    profileURL = Self.formatMZStaticURL(avatarHit.url, width: 2000, height: 2000, ext: "jpg", crop: "cc")
                } else if let headerArtHit = imageHits.first(where: {
                    let lk = $0.key.lowercased()
                    return lk.contains("header") && lk.contains("artwork") && isCleanProfileHit($0.key, $0.url)
                }) {
                    profileURL = Self.formatMZStaticURL(headerArtHit.url, width: 2000, height: 2000, ext: "jpg", crop: "cc")
                }
            }

            // 2. Regex fallbacks directly over unescaped HTML (mirrors verified Safari scripts)
            let unescapedHTML = html.replacingOccurrences(of: "\\/", with: "/")

            if logoURL == nil {
                let logoPattern = #"https?://[^"'\s\\<>]*mzstatic\.com/image/thumb/[^"'\s\\<>]*(?:ArtistLogo|wordmark)[^"'\s\\<>]*"#
                if let match = Self.firstRegexMatch(pattern: logoPattern, in: unescapedHTML) {
                    let lm = match.lowercased()
                    if !lm.contains("video") && !lm.contains("movie") && !lm.contains("trailer") {
                        logoURL = Self.formatMZStaticURL(match, width: 2400, height: 800, ext: "png", crop: "bb")
                    }
                }
            }

            // Priority #1 fallback for profile photo (ONLY if scriptJSON didn't already resolve THIS artist's photo):
            // Check <meta property="og:image"> FIRST because Apple guarantees og:image belongs to THIS artist
            // (never a "Similar Artists" card like Lorde appearing earlier in raw HTML).
            if profileURL == nil {
                let ogPattern = #"<meta[^>]+property=["']og:image["'][^>]+content=["']([^"']+)["']"#
                let ogPatternRev = #"<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:image["']"#
                let ogURL = Self.firstCaptureMatch(pattern: ogPattern, in: unescapedHTML)
                    ?? Self.firstCaptureMatch(pattern: ogPatternRev, in: unescapedHTML)
                if let ogURL, ogURL.contains("mzstatic.com/image/thumb/") {
                    let identityPattern = #"https?://[^"'\s\\<>]*mzstatic\.com/image/thumb/AMCArtistImages\d*/[^"'\s\\<>]*ami-identity-[^"'\s\\<>/]+"#
                    if let idMatch = Self.firstRegexMatch(pattern: identityPattern, in: ogURL),
                       let cleanURL = URL(string: idMatch + "/2000x2000cc.jpg") {
                        profileURL = cleanURL
                    } else if let cleanURL = Self.formatMZStaticURL(ogURL, width: 2000, height: 2000, ext: "jpg", crop: "cc") {
                        profileURL = cleanURL
                    }
                }
            }
            if profileURL == nil {
                let identityPattern = #"https?://[^"'\s\\<>]*mzstatic\.com/image/thumb/AMCArtistImages\d*/[^"'\s\\<>]*ami-identity-[^"'\s\\<>/]+"#
                let genericArtistPattern = #"https?://[^"'\s\\<>]*mzstatic\.com/image/thumb/AMCArtistImages\d*/[^"'\s\\<>]+"#
                if let match = Self.firstRegexMatch(pattern: identityPattern, in: unescapedHTML),
                   let cleanURL = URL(string: match + "/2000x2000cc.jpg") {
                    profileURL = cleanURL
                } else if let match = Self.firstRegexMatch(pattern: genericArtistPattern, in: unescapedHTML),
                          let cleanURL = Self.formatMZStaticURL(match, width: 2000, height: 2000, ext: "jpg", crop: "cc") {
                    profileURL = cleanURL
                }
            }

            if profileURL == nil {
                // Fallback: non-logo, non-share-card mzstatic image normalized to 2000x2000cc.jpg
                let fallbackPattern = #"https?://[^"'\s\\<>]*mzstatic\.com/image/thumb/[^"'\s\\<>]*\.(?:png|jpg|jpeg|webp)"#
                if let regex = try? NSRegularExpression(pattern: fallbackPattern, options: [.caseInsensitive]) {
                    let nsRange = NSRange(unescapedHTML.startIndex..., in: unescapedHTML)
                    var seen = Set<String>()
                    for match in regex.matches(in: unescapedHTML, range: nsRange) {
                        guard let range = Range(match.range, in: unescapedHTML) else { continue }
                        let raw = String(unescapedHTML[range])
                        guard seen.insert(raw).inserted else { continue }
                        let lower = raw.lowercased()
                        if lower.contains("logo") || lower.contains("wordmark") || lower.contains("artistlogo")
                            || lower.contains("video") || lower.contains("motion") || lower.contains("poster")
                            || lower.contains("favicon") || lower.contains("apple-touch-icon") || lower.contains("badge")
                            || lower.contains("1200x630") || lower.contains("sc.fp") {
                            continue
                        }
                        profileURL = Self.formatMZStaticURL(raw, width: 2000, height: 2000, ext: "jpg", crop: "cc")
                        break
                    }
                }
            }

            // Fallback banner photo (for artists without motion video): derive strictly from THIS artist's verified profileURL
            if bannerURL == nil, let verifiedProfile = profileURL?.absoluteString {
                if let wideURL = Self.formatMZStaticURL(verifiedProfile, width: 2400, height: 1350, ext: "jpg", crop: "cc") {
                    bannerURL = wideURL
                }
            }

            // Always run .m3u8 HTML fallback when JSON parsing missed the hero video
            if videoURL == nil {
                let m3u8Pattern = #"https?://[^"'\s\\<>]+\.m3u8"#
                if let regex = try? NSRegularExpression(pattern: m3u8Pattern, options: [.caseInsensitive]) {
                    let nsRange = NSRange(unescapedHTML.startIndex..., in: unescapedHTML)
                    var seen = Set<String>()
                    var m3u8Hits: [String] = []
                    for match in regex.matches(in: unescapedHTML, range: nsRange) {
                        guard let range = Range(match.range, in: unescapedHTML) else { continue }
                        let raw = String(unescapedHTML[range])
                        let lower = raw.lowercased()
                        if lower.contains("musicvideo") || lower.contains("trailer") { continue }
                        if seen.insert(raw).inserted {
                            m3u8Hits.append(raw)
                        }
                    }
                    let preferred = m3u8Hits.first(where: { $0.lowercased().contains("hlsmusic") }) ?? m3u8Hits.first
                    if let preferred {
                        videoURL = Self.normalizeURLString(preferred)
                    }
                }
            }

            if videoURL == nil && bannerURL == nil && logoURL == nil && profileURL == nil {
                return nil
            }
            return ArtistAssets(videoURL: videoURL, bannerURL: bannerURL, logoURL: logoURL, profileURL: profileURL)
        } catch {
            return nil
        }
    }

    private static func extractSerializedServerDataJSON(from html: String) -> Any? {
        let pattern = #"<script[^>]*id="serialized-server-data"[^>]*>(.*?)</script>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: html) else {
            return nil
        }
        let raw = String(html[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = raw.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private static func collectMZStaticTemplates(from value: Any, currentKey: String, into out: inout [(key: String, url: String)]) {
        if let dict = value as? [String: Any] {
            for (k, v) in dict {
                let nextKey = currentKey.isEmpty ? k : "\(currentKey).\(k)"
                if let str = v as? String, str.contains("mzstatic.com/image/thumb/") {
                    out.append((nextKey, str))
                } else {
                    collectMZStaticTemplates(from: v, currentKey: nextKey, into: &out)
                }
            }
        } else if let arr = value as? [Any] {
            for item in arr.prefix(80) {
                collectMZStaticTemplates(from: item, currentKey: currentKey, into: &out)
            }
        }
    }

    private static func formatMZStaticURL(_ raw: String, width: Int, height: Int, ext: String, crop: String = "cc") -> URL? {
        var s = raw.replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "{w}", with: "\(width)")
            .replacingOccurrences(of: "{h}", with: "\(height)")
            .replacingOccurrences(of: "{f}", with: ext)
            .replacingOccurrences(of: "{c}", with: crop)
        // Replace ANY trailing dimensions/crop/format suffix (bb, cc, sr, webp, jpg, png, etc.)
        if let regex = try? NSRegularExpression(pattern: #"/(?:\d+x\d+|\{w\}x\{h\})[^/]*$"#, options: [.caseInsensitive]) {
            let range = NSRange(s.startIndex..., in: s)
            s = regex.stringByReplacingMatches(in: s, range: range, withTemplate: "/\(width)x\(height)\(crop).\(ext)")
        } else if s.lowercased().hasSuffix(".png") || s.lowercased().hasSuffix(".jpg") || s.lowercased().hasSuffix(".jpeg") || s.lowercased().hasSuffix(".webp") {
            if s.contains("/image/thumb/") {
                s += "/\(width)x\(height)\(crop).\(ext)"
            }
        }
        return URL(string: s)
    }

    private static func firstRegexMatch(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else {
            return nil
        }
        return String(text[range])
    }

    private static func firstCaptureMatch(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }

    // MARK: - Artist Bio Metadata (From / Born / Genre) via iTunes + MusicBrainz

    struct ArtistInfoMetadata: Codable, Sendable {
        let origin: String?
        let born: String?
        let genre: String?
    }

    private struct CachedArtistInfo: Codable {
        let origin: String?
        let born: String?
        let genre: String?
        let expiresAt: TimeInterval

        var asMetadata: ArtistInfoMetadata {
            ArtistInfoMetadata(origin: origin, born: born, genre: genre)
        }
    }

    private static let artistInfoCacheKey = "bm_artist_info_meta_v1"

    /// Fetches real artist metadata (origin, birth/formation date, genre) using:
    /// 1) iTunes Search API (exact match) for Apple Music `primaryGenreName`
    /// 2) MusicBrainz public JSON API (exact match, no key needed) for `origin` & `born`
    func fetchArtistInfoMetadata(artist: String) async -> ArtistInfoMetadata? {
        let trimmed = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalizeName: (String) -> String = { s in
            s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let key = normalizeName(trimmed)
        let now = Date().timeIntervalSince1970

        if let data = UserDefaults.standard.data(forKey: Self.artistInfoCacheKey),
           let dict = try? JSONDecoder().decode([String: CachedArtistInfo].self, from: data),
           let cached = dict[key], cached.expiresAt > now {
            return cached.asMetadata
        }

        async let itunesGenreTask = Self.fetchITunesGenre(artist: trimmed, targetKey: key, normalize: normalizeName, session: session)
        async let mbTask = Self.fetchMusicBrainzOriginBorn(artist: trimmed, targetKey: key, normalize: normalizeName, session: session)

        let genre = await itunesGenreTask
        let (origin, born) = await mbTask

        guard origin != nil || born != nil || genre != nil else { return nil }
        let entry = CachedArtistInfo(
            origin: origin,
            born: born,
            genre: genre,
            expiresAt: now + 7 * 24 * 3600
        )

        var store: [String: CachedArtistInfo] = [:]
        if let data = UserDefaults.standard.data(forKey: Self.artistInfoCacheKey),
           let decoded = try? JSONDecoder().decode([String: CachedArtistInfo].self, from: data) {
            store = decoded
        }
        store[key] = entry
        if let encoded = try? JSONEncoder().encode(store) {
            UserDefaults.standard.set(encoded, forKey: Self.artistInfoCacheKey)
        }
        return entry.asMetadata
    }

    private static func fetchITunesGenre(
        artist: String,
        targetKey: String,
        normalize: (String) -> String,
        session: URLSession
    ) async -> String? {
        guard let encoded = artist.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://itunes.apple.com/search?term=\(encoded)&entity=musicArtist&limit=5") else {
            return nil
        }
        do {
            let (data, resp) = try await session.data(from: url)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["results"] as? [[String: Any]] else {
                return nil
            }
            guard let best = results.first(where: { normalize(($0["artistName"] as? String) ?? "") == targetKey }),
                  let genre = (best["primaryGenreName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !genre.isEmpty else {
                return nil
            }
            return genre
        } catch {
            return nil
        }
    }

    private static func fetchMusicBrainzOriginBorn(
        artist: String,
        targetKey: String,
        normalize: (String) -> String,
        session: URLSession
    ) async -> (String?, String?) {
        let queryRaw = "artist:\"\(artist)\""
        guard let encoded = queryRaw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://musicbrainz.org/ws/2/artist/?query=\(encoded)&fmt=json&limit=5") else {
            return (nil, nil)
        }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("BabydollMusic-iOS/1.0 (https://github.com/BabydollMusic)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let artists = json["artists"] as? [[String: Any]] else {
                return (nil, nil)
            }
            guard let match = artists.first(where: { normalize(($0["name"] as? String) ?? "") == targetKey }) else {
                return (nil, nil)
            }

            let beginAreaName = (match["begin-area"] as? [String: Any])?["name"] as? String
            let areaName = (match["area"] as? [String: Any])?["name"] as? String
            let origin: String?
            if let b = beginAreaName?.trimmingCharacters(in: .whitespacesAndNewlines), !b.isEmpty,
               let a = areaName?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty,
               b.caseInsensitiveCompare(a) != .orderedSame {
                origin = "\(b), \(a)"
            } else if let b = beginAreaName?.trimmingCharacters(in: .whitespacesAndNewlines), !b.isEmpty {
                origin = b
            } else if let a = areaName?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty {
                origin = a
            } else {
                origin = nil
            }

            let rawBegin = ((match["life-span"] as? [String: Any])?["begin"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let born = rawBegin.flatMap { Self.formatMusicBrainzDate($0) }
            return (origin, born)
        } catch {
            return (nil, nil)
        }
    }

    private static func formatMusicBrainzDate(_ raw: String) -> String? {
        guard !raw.isEmpty else { return nil }
        let parts = raw.split(separator: "-")
        let out = DateFormatter()
        out.locale = Locale.current
        if parts.count == 3 {
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.dateFormat = "yyyy-MM-dd"
            if let date = parser.date(from: raw) {
                out.dateFormat = "d MMMM yyyy"
                return out.string(from: date)
            }
        } else if parts.count == 2 {
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.dateFormat = "yyyy-MM"
            if let date = parser.date(from: raw) {
                out.dateFormat = "MMMM yyyy"
                return out.string(from: date)
            }
        }
        return raw
    }

    // MARK: - Editorial Album Metadata & Description (Apple Music / iTunes Search, no API key)

    struct AlbumEditorialMetadata: Codable {
        let description: String?
        let genre: String?
        let releaseYear: String?
        let artistName: String?
        let isExplicit: Bool?
        let copyright: String?
        let releaseDateFull: String?
    }

    private struct CachedAlbumMetadata: Codable {
        let metadata: AlbumEditorialMetadata
        let expiresAt: TimeInterval
    }

    private static let albumMetaCacheKey = "bm_album_meta_cache_v4"

    /// Fetches real Apple Music album metadata (`primaryGenreName`, 4-digit `releaseYear`)
    /// and editorial description in the app's active language (`es`, `en`, or `pt`).
    func fetchAlbumMetadata(artist: String, album: String, languageCode: String) async -> AlbumEditorialMetadata? {
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAlbum = album.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanAlbum.isEmpty else { return nil }

        let langPrefix: String
        switch languageCode.lowercased() {
        case "es": langPrefix = "es"
        case "pt": langPrefix = "pt"
        default:   langPrefix = "en"
        }

        let normalizeName: (String) -> String = { s in
            s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let cacheKey = "\(langPrefix)|\(normalizeName(cleanArtist))|\(normalizeName(cleanAlbum))"
        let now = Date().timeIntervalSince1970

        if let data = UserDefaults.standard.data(forKey: Self.albumMetaCacheKey),
           let dict = try? JSONDecoder().decode([String: CachedAlbumMetadata].self, from: data),
           let cached = dict[cacheKey], cached.expiresAt > now {
            return cached.metadata
        }

        let countryCode = langPrefix == "es" ? "es" : (langPrefix == "pt" ? "br" : "us")
        let itunesLang = langPrefix == "es" ? "es_es" : (langPrefix == "pt" ? "pt_br" : "en_us")
        let searchTerm = cleanArtist.isEmpty ? cleanAlbum : "\(cleanArtist) \(cleanAlbum)"
        guard let encoded = searchTerm.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let searchURL = URL(string: "https://itunes.apple.com/search?term=\(encoded)&entity=album&limit=6&country=\(countryCode)&lang=\(itunesLang)") else {
            return nil
        }

        do {
            let (data, resp) = try await session.data(from: searchURL)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["results"] as? [[String: Any]] else {
                return nil
            }

            let targetAlbum = normalizeName(cleanAlbum)
            let targetArtist = normalizeName(cleanArtist)
            let matched = results.first { item in
                let cName = normalizeName((item["collectionName"] as? String) ?? "")
                let aName = normalizeName((item["artistName"] as? String) ?? "")
                let albumMatches = (cName == targetAlbum) || cName.hasPrefix(targetAlbum) || targetAlbum.hasPrefix(cName)
                let artistMatches = targetArtist.isEmpty || aName == targetArtist || aName.contains(targetArtist) || targetArtist.contains(aName)
                return albumMatches && artistMatches
            }

            guard let matched else { return nil }

            let rawGenre = (matched["primaryGenreName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let genre = (rawGenre?.isEmpty == false) ? rawGenre : nil

            let releaseDateStr = (matched["releaseDate"] as? String) ?? ""
            let releaseYear: String? = releaseDateStr.count >= 4 ? String(releaseDateStr.prefix(4)) : nil

            var editorialText: String? = nil
            if let linkStr = matched["collectionViewUrl"] as? String,
               let pageURL = URL(string: linkStr) {
                var req = URLRequest(url: pageURL, timeoutInterval: 10)
                req.setValue(
                    "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
                    forHTTPHeaderField: "User-Agent"
                )
                let acceptLang = langPrefix == "es"
                    ? "es-ES,es;q=0.9,en;q=0.6"
                    : (langPrefix == "pt" ? "pt-BR,pt;q=0.9,en;q=0.6" : "en-US,en;q=0.9")
                req.setValue(acceptLang, forHTTPHeaderField: "Accept-Language")

                if let (htmlData, htmlResp) = try? await session.data(for: req),
                   let htmlHTTP = htmlResp as? HTTPURLResponse, (200...299).contains(htmlHTTP.statusCode),
                   let html = String(data: htmlData, encoding: .utf8),
                   let scriptJSON = Self.extractSerializedServerDataJSON(from: html) {
                    var rawNotes: String?
                    Self.findEditorialNotes(in: scriptJSON, result: &rawNotes)
                    if let rawNotes {
                        let cleaned = Self.stripHTML(rawNotes).trimmingCharacters(in: .whitespacesAndNewlines)
                        if cleaned.count >= 25 {
                            editorialText = cleaned
                        }
                    }
                }
            }

            let rawMatchedArtist = (matched["artistName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let artistNameCredit = (rawMatchedArtist?.isEmpty == false) ? rawMatchedArtist : nil
            let explicitness = (matched["collectionExplicitness"] as? String)?.lowercased()
            let isExplicit: Bool? = explicitness == "explicit" ? true : nil
            let rawCopyright = (matched["copyright"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let copyright = (rawCopyright?.isEmpty == false) ? rawCopyright : nil
            let releaseDateFull: String? = releaseDateStr.count >= 10 ? String(releaseDateStr.prefix(10)) : nil
            let meta = AlbumEditorialMetadata(
                description: editorialText,
                genre: genre,
                releaseYear: releaseYear,
                artistName: artistNameCredit,
                isExplicit: isExplicit,
                copyright: copyright,
                releaseDateFull: releaseDateFull
            )

            var store: [String: CachedAlbumMetadata] = [:]
            if let existing = UserDefaults.standard.data(forKey: Self.albumMetaCacheKey),
               let decoded = try? JSONDecoder().decode([String: CachedAlbumMetadata].self, from: existing) {
                store = decoded
            }
            store[cacheKey] = CachedAlbumMetadata(metadata: meta, expiresAt: now + 7 * 24 * 3600)
            if let encodedStore = try? JSONEncoder().encode(store) {
                UserDefaults.standard.set(encodedStore, forKey: Self.albumMetaCacheKey)
            }
            return meta
        } catch {
            return nil
        }
    }

    func fetchAlbumDescription(artist: String, album: String, languageCode: String) async -> String? {
        await fetchAlbumMetadata(artist: artist, album: album, languageCode: languageCode)?.description
    }

    private static func findEditorialNotes(in obj: Any, result: inout String?) {
        if result != nil { return }
        if let dict = obj as? [String: Any] {
            if let notes = dict["editorialNotes"] as? [String: Any] {
                if let std = notes["standard"] as? String, !std.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    result = std
                    return
                }
                if let short = notes["short"] as? String, !short.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    result = short
                    return
                }
            }
            if let text = dict["modalPresentationDescriptor"] as? [String: Any],
               let msg = text["paragraphText"] as? String,
               msg.count > 60 {
                result = msg
                return
            }
            for val in dict.values {
                findEditorialNotes(in: val, result: &result)
                if result != nil { return }
            }
        } else if let arr = obj as? [Any] {
            for item in arr {
                findEditorialNotes(in: item, result: &result)
                if result != nil { return }
            }
        }
    }

    private static func stripHTML(_ html: String) -> String {
        var text = html
            .replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "</p>\\s*<p[^>]*>", with: "\n\n", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities: [(String, String)] = [
            ("&amp;", "&"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&nbsp;", " "),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&rsquo;", "’"),
            ("&lsquo;", "‘"),
            ("&rdquo;", "”"),
            ("&ldquo;", "“"),
            ("&mdash;", "—"),
            ("&ndash;", "–")
        ]
        for (entity, replacement) in entities {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        return text
    }
}
