import SwiftUI
import UIKit

enum AnimatedArtworkMode: String, CaseIterable, Identifiable {
    case off
    case availableOnly
    case forceExpanded

    var id: String { rawValue }
}


// MARK: - Hierarchical Shuffle Filter (mirrors bm_shuffle_filter_v1 in index.html)

struct ShuffleFilterState: Codable, Equatable {
    enum CodingKeys: String, CodingKey {
        case enabled
        case disabledNodes
        case enabledNodes
        case disabledTracks
        case enabledTracks
    }

    var enabled: Bool = true
    var disabledNodes: Set<String> = []
    var enabledNodes: Set<String> = []
    var disabledTracks: Set<String> = []
    var enabledTracks: Set<String> = []

    var hasAnyOverride: Bool {
        !disabledNodes.isEmpty || !enabledNodes.isEmpty ||
        !disabledTracks.isEmpty || !enabledTracks.isEmpty
    }

    init(
        enabled: Bool = true,
        disabledNodes: Set<String> = [],
        enabledNodes: Set<String> = [],
        disabledTracks: Set<String> = [],
        enabledTracks: Set<String> = []
    ) {
        self.enabled = enabled
        self.disabledNodes = disabledNodes
        self.enabledNodes = enabledNodes
        self.disabledTracks = disabledTracks
        self.enabledTracks = enabledTracks
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
        disabledNodes = Set((try? c.decode([String].self, forKey: .disabledNodes)) ?? [])
        enabledNodes = Set((try? c.decode([String].self, forKey: .enabledNodes)) ?? [])
        disabledTracks = Set((try? c.decode([String].self, forKey: .disabledTracks)) ?? [])
        enabledTracks = Set((try? c.decode([String].self, forKey: .enabledTracks)) ?? [])
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(Array(disabledNodes), forKey: .disabledNodes)
        try c.encode(Array(enabledNodes), forKey: .enabledNodes)
        try c.encode(Array(disabledTracks), forKey: .disabledTracks)
        try c.encode(Array(enabledTracks), forKey: .enabledTracks)
    }
}

struct ShuffleFilterTrack: Identifiable, Hashable {
    let key: String       // "trk:<code>:<pos>"
    let code: String
    let pos: Int          // 1-based raw index
    let title: String
    let coverURL: URL?
    let nodeKey: String
    let chain: [String]

    var id: String { key }
}

struct ShuffleFilterNode: Identifiable, Hashable {
    enum Kind: String, Hashable {
        case album
        case single
        case collab
        case section
    }

    let key: String
    let kind: Kind
    let title: String
    let year: String?
    let code: String
    let coverURL: URL?
    let parentKey: String?
    let chain: [String]
    let children: [ShuffleFilterNode]
    let tracks: [ShuffleFilterTrack]
    let allTrackKeys: [String]
    let allChildNodeKeys: [String]

    var id: String { key }
    var hasDrill: Bool { !children.isEmpty || !tracks.isEmpty }
}

struct ShuffleFilterNodeStats: Equatable {
    enum Mode: Equatable {
        case all
        case partial
        case none
    }

    let total: Int
    let allowed: Int
    let excluded: Int
    let mode: Mode

    var switchOn: Bool { mode != .none }
}

final class ShuffleFilterTree {
    let signature: String
    let roots: [ShuffleFilterNode]
    let nodeByKey: [String: ShuffleFilterNode]
    let trackMeta: [String: ShuffleFilterTrack] // "<code>:<pos>" -> track
    let orderedNodes: [ShuffleFilterNode]
    let orderedTracks: [ShuffleFilterTrack]

    static let empty = ShuffleFilterTree()

    private init() {
        signature = ""
        roots = []
        nodeByKey = [:]
        trackMeta = [:]
        orderedNodes = []
        orderedTracks = []
    }

    init(albums: [CatalogNode], singlesAndEPs: [CatalogNode], collaborations: [CatalogNode], signature: String) {
        self.signature = signature
        var builtRoots: [ShuffleFilterNode] = []
        var nodeMap: [String: ShuffleFilterNode] = [:]
        var trackMap: [String: ShuffleFilterTrack] = [:]
        var allNodes: [ShuffleFilterNode] = []
        var allTracks: [ShuffleFilterTrack] = []

        func buildSection(_ sec: CatalogNode, parentKey: String, chain: [String], fallbackCover: URL?) -> ShuffleFilterNode {
            let secCode = sec.code ?? ""
            let sKey = "sec:" + (!secCode.isEmpty ? secCode : "\(parentKey)/\(sec.name ?? "sec")")
            let myChain = chain + [sKey]
            let cover = sec.thumbCoverURL ?? sec.bestCoverURL ?? fallbackCover

            var directTracks: [ShuffleFilterTrack] = []
            var allTrackKeys: [String] = []
            if !secCode.isEmpty, let rawTracks = sec.tracks {
                for (idx, song) in rawTracks.enumerated() {
                    let pos = idx + 1
                    let tKey = "trk:\(secCode):\(pos)"
                    let tObj = ShuffleFilterTrack(
                        key: tKey,
                        code: secCode,
                        pos: pos,
                        title: song.title.isEmpty ? "Pista \(pos)" : song.title,
                        coverURL: cover,
                        nodeKey: sKey,
                        chain: myChain
                    )
                    directTracks.append(tObj)
                    allTrackKeys.append(tKey)
                    trackMap["\(secCode):\(pos)"] = tObj
                    allTracks.append(tObj)
                }
            }

            var childNodes: [ShuffleFilterNode] = []
            var allChildNodeKeys: [String] = []
            for sub in (sec.sections ?? []) {
                let subNode = buildSection(sub, parentKey: sKey, chain: myChain, fallbackCover: cover)
                childNodes.append(subNode)
                allChildNodeKeys.append(subNode.key)
                allChildNodeKeys.append(contentsOf: subNode.allChildNodeKeys)
                allTrackKeys.append(contentsOf: subNode.allTrackKeys)
            }

            let node = ShuffleFilterNode(
                key: sKey,
                kind: .section,
                title: sec.name ?? sec.era ?? "Sección",
                year: sec.year,
                code: secCode,
                coverURL: cover,
                parentKey: parentKey,
                chain: myChain,
                children: childNodes,
                tracks: directTracks,
                allTrackKeys: allTrackKeys,
                allChildNodeKeys: allChildNodeKeys
            )
            nodeMap[sKey] = node
            allNodes.append(node)
            return node
        }

        func buildRoot(_ item: CatalogNode, kind: ShuffleFilterNode.Kind) -> ShuffleFilterNode {
            let code = item.code ?? ""
            let rKey: String
            switch kind {
            case .single:
                rKey = !code.isEmpty ? "sng:\(code)" : "alb:\(item.name ?? item.era ?? item.id)"
            case .collab:
                rKey = "col:\(!code.isEmpty ? code : (item.era ?? item.name ?? item.id))"
            case .album, .section:
                rKey = "alb:\(item.name ?? (!code.isEmpty ? code : item.id))"
            }
            let cover = item.thumbCoverURL ?? item.bestCoverURL
            let chain = [rKey]

            var childNodes: [ShuffleFilterNode] = []
            var allChildNodeKeys: [String] = []
            var allTrackKeys: [String] = []

            for sec in (item.sections ?? []) {
                let sNode = buildSection(sec, parentKey: rKey, chain: chain, fallbackCover: cover)
                childNodes.append(sNode)
                allChildNodeKeys.append(sNode.key)
                allChildNodeKeys.append(contentsOf: sNode.allChildNodeKeys)
                allTrackKeys.append(contentsOf: sNode.allTrackKeys)
            }

            var directTracks: [ShuffleFilterTrack] = []
            if !code.isEmpty, let rawTracks = item.tracks {
                for (idx, song) in rawTracks.enumerated() {
                    let pos = idx + 1
                    let tKey = "trk:\(code):\(pos)"
                    let tObj = ShuffleFilterTrack(
                        key: tKey,
                        code: code,
                        pos: pos,
                        title: song.title.isEmpty ? "Pista \(pos)" : song.title,
                        coverURL: cover,
                        nodeKey: rKey,
                        chain: chain
                    )
                    directTracks.append(tObj)
                    allTrackKeys.append(tKey)
                    trackMap["\(code):\(pos)"] = tObj
                    allTracks.append(tObj)
                }
            }

            let title: String
            if kind == .collab {
                title = item.era ?? item.name ?? "Colaboración"
            } else {
                title = item.name ?? item.era ?? "Álbum"
            }

            let node = ShuffleFilterNode(
                key: rKey,
                kind: kind,
                title: title,
                year: item.year,
                code: code,
                coverURL: cover,
                parentKey: nil,
                chain: chain,
                children: childNodes,
                tracks: directTracks,
                allTrackKeys: allTrackKeys,
                allChildNodeKeys: allChildNodeKeys
            )
            nodeMap[rKey] = node
            allNodes.append(node)
            return node
        }

        for alb in albums {
            builtRoots.append(buildRoot(alb, kind: .album))
        }
        for sng in singlesAndEPs {
            builtRoots.append(buildRoot(sng, kind: .single))
        }
        for col in collaborations {
            builtRoots.append(buildRoot(col, kind: .collab))
        }

        self.roots = builtRoots
        self.nodeByKey = nodeMap
        self.trackMeta = trackMap
        self.orderedNodes = allNodes
        self.orderedTracks = allTracks
    }

    static func computeSignature(albums: [CatalogNode], singlesAndEPs: [CatalogNode], collaborations: [CatalogNode]) -> String {
        var nSec = 0
        var nTrk = 0
        func count(_ n: CatalogNode) {
            nTrk += n.tracks?.count ?? 0
            for s in (n.sections ?? []) {
                nSec += 1
                count(s)
            }
        }
        albums.forEach(count)
        singlesAndEPs.forEach(count)
        collaborations.forEach(count)
        return "\(albums.count):\(singlesAndEPs.count):\(collaborations.count):\(nSec):\(nTrk)"
    }
}

@MainActor
final class UserStore: ObservableObject {
    @Published var profileName: String {
        didSet { defaults.set(profileName, forKey: Keys.profileName) }
    }
    @Published var profileImage: UIImage?
    @Published var theme: AppTheme {
        didSet { defaults.set(theme.rawValue, forKey: Keys.theme) }
    }
    @Published var language: AppLanguage {
        didSet { defaults.set(language.rawValue, forKey: Keys.language) }
    }
    @Published var favoriteIDs: Set<String> {
        didSet { defaults.set(Array(favoriteIDs), forKey: Keys.favorites) }
    }
    @Published var favoriteAlbumIDs: Set<String> {
        didSet { defaults.set(Array(favoriteAlbumIDs), forKey: Keys.favoriteAlbums) }
    }
    @Published var notRecommendedTrackIDs: Set<String> {
        didSet { defaults.set(Array(notRecommendedTrackIDs), forKey: Keys.notRecommendedTracks) }
    }
    @Published var notRecommendedAlbumIDs: Set<String> {
        didSet { defaults.set(Array(notRecommendedAlbumIDs), forKey: Keys.notRecommendedAlbums) }
    }
    @Published var notRecommendedArtistNames: Set<String> {
        didSet { defaults.set(Array(notRecommendedArtistNames), forKey: Keys.notRecommendedArtists) }
    }
    @Published private(set) var recentAlbumIDs: [String] {
        didSet { defaults.set(recentAlbumIDs, forKey: Keys.recentAlbums) }
    }
    @Published var playlists: [UserPlaylist] {
        didSet { savePlaylists() }
    }

    // Hierarchical shuffle filter (matches bm_shuffle_filter_v1 in index.html)
    @Published var shuffleFilter: ShuffleFilterState {
        didSet { saveShuffleFilter() }
    }
    @Published private(set) var shuffleTree: ShuffleFilterTree = .empty

    // Playback preferences
    @Published var autoplayEnabled: Bool {
        didSet { defaults.set(autoplayEnabled, forKey: Keys.autoplay) }
    }
    @Published var crossfadeEnabled: Bool {
        didSet { defaults.set(crossfadeEnabled, forKey: Keys.cfEnabled) }
    }
    @Published var crossfadeDuration: Double {
        didSet { defaults.set(crossfadeDuration, forKey: Keys.cfDuration) }
    }
    @Published var animatedArtworkMode: AnimatedArtworkMode {
        didSet { defaults.set(animatedArtworkMode.rawValue, forKey: Keys.animatedArtworkMode) }
    }

    // Listening stats (for Recap / Estadísticas de escucha)
    @Published private(set) var playCounts: [String: Int] {
        didSet { defaults.set(playCounts, forKey: Keys.playCounts) }
    }

    var totalPlays: Int {
        playCounts.values.reduce(0, +)
    }

    var hasShuffleFilterOverrides: Bool {
        shuffleFilter.hasAnyOverride
    }

    var totalExcludedShuffleCount: Int {
        guard !shuffleTree.trackMeta.isEmpty else { return 0 }
        var excluded = 0
        for meta in shuffleTree.trackMeta.values {
            if !evalShuffleChain(meta.chain, trackKey: meta.key, ignoreMaster: true) {
                excluded += 1
            }
        }
        return excluded
    }

    private let defaults = UserDefaults.standard
    private let photoURL: URL

    private enum Keys {
        static let profileName = "bm_profile_name"
        static let theme = "bm_theme"
        static let language = "bm_language"
        static let favorites = "bm_favorites"
        static let favoriteAlbums = "bm_favorite_albums"
        static let notRecommendedTracks = "bm_not_recommended_tracks"
        static let notRecommendedAlbums = "bm_not_recommended_albums"
        static let notRecommendedArtists = "bm_not_recommended_artists"
        static let recentAlbums = "bm_recent_albums"
        static let playlists = "bm_playlists"
        static let exclInst = "bm_excl_inst"
        static let exclAcap = "bm_excl_acap"
        static let exclDemo = "bm_excl_demo"
        static let exclLive = "bm_excl_live"
        static let exclRemix = "bm_excl_remix"
        static let shuffleFilterV1 = "bm_shuffle_filter_v1"
        static let autoplay = "bm_autoplay"
        static let cfEnabled = "bm_cf_enabled"
        static let cfDuration = "bm_cf_duration"
        static let animatedArtwork = "bm_animated_artwork"
        static let animatedArtworkMode = "bm_animated_artwork_mode"
        static let playCounts = "bm_play_counts"
    }

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        photoURL = docs.appendingPathComponent("profile_avatar.jpg")

        profileName = defaults.string(forKey: Keys.profileName) ?? "Babydoll"
        theme = AppTheme(rawValue: defaults.string(forKey: Keys.theme) ?? "") ?? .system
        let savedLang = defaults.string(forKey: Keys.language)
        if let savedLang, let manual = AppLanguage(rawValue: savedLang) {
            language = manual
        } else {
            language = Self.detectSystemLanguage()
        }
        favoriteIDs = Set(defaults.stringArray(forKey: Keys.favorites) ?? [])
        favoriteAlbumIDs = Set(defaults.stringArray(forKey: Keys.favoriteAlbums) ?? [])
        notRecommendedTrackIDs = Set(defaults.stringArray(forKey: Keys.notRecommendedTracks) ?? [])
        notRecommendedAlbumIDs = Set(defaults.stringArray(forKey: Keys.notRecommendedAlbums) ?? [])
        notRecommendedArtistNames = Set(defaults.stringArray(forKey: Keys.notRecommendedArtists) ?? [])
        recentAlbumIDs = defaults.stringArray(forKey: Keys.recentAlbums) ?? []

        if let sfData = defaults.data(forKey: Keys.shuffleFilterV1),
           let decoded = try? JSONDecoder().decode(ShuffleFilterState.self, from: sfData) {
            shuffleFilter = decoded
        } else {
            shuffleFilter = ShuffleFilterState()
        }

        if defaults.object(forKey: Keys.autoplay) == nil {
            autoplayEnabled = true
        } else {
            autoplayEnabled = defaults.bool(forKey: Keys.autoplay)
        }
        crossfadeEnabled = defaults.bool(forKey: Keys.cfEnabled)
        let savedCF = defaults.double(forKey: Keys.cfDuration)
        crossfadeDuration = (savedCF >= 1 && savedCF <= 12) ? savedCF : 6.0
        if let rawMode = defaults.string(forKey: Keys.animatedArtworkMode),
           let mode = AnimatedArtworkMode(rawValue: rawMode) {
            animatedArtworkMode = mode
        } else if defaults.object(forKey: Keys.animatedArtwork) != nil {
            animatedArtworkMode = defaults.bool(forKey: Keys.animatedArtwork) ? .availableOnly : .off
        } else {
            animatedArtworkMode = .availableOnly
        }

        if let rawCounts = defaults.dictionary(forKey: Keys.playCounts) as? [String: Int] {
            playCounts = rawCounts
        } else {
            playCounts = [:]
        }

        if let data = defaults.data(forKey: Keys.playlists),
           let decoded = try? JSONDecoder().decode([UserPlaylist].self, from: data) {
            playlists = decoded
        } else {
            playlists = []
        }

        if let imgData = try? Data(contentsOf: photoURL), let img = UIImage(data: imgData) {
            profileImage = img
        }
    }

    func recordPlay(for trackID: String) {
        playCounts[trackID, default: 0] += 1
    }

    func resetListeningStats() {
        playCounts = [:]
    }

    // MARK: - Not Recommended ("Sugerir menos" / "No recomendar")

    var totalNotRecommendedCount: Int {
        notRecommendedTrackIDs.count + notRecommendedAlbumIDs.count + notRecommendedArtistNames.count
    }

    func isTrackIDNotRecommended(_ id: String) -> Bool {
        notRecommendedTrackIDs.contains(id)
    }

    func isAlbumNotRecommended(_ albumID: String) -> Bool {
        guard !albumID.isEmpty else { return false }
        return notRecommendedAlbumIDs.contains(albumID)
    }

    func isArtistNotRecommended(_ artistName: String) -> Bool {
        let key = artistName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return false }
        return notRecommendedArtistNames.contains(key)
    }

    func isTrackNotRecommended(_ track: PlayableTrack) -> Bool {
        if notRecommendedTrackIDs.contains(track.id) { return true }
        if !track.collectionTitle.isEmpty && notRecommendedAlbumIDs.contains(track.collectionTitle) { return true }
        if isArtistNotRecommended(track.artist) { return true }
        return false
    }

    func toggleNotRecommendedTrack(_ track: PlayableTrack) {
        if notRecommendedTrackIDs.contains(track.id) {
            notRecommendedTrackIDs.remove(track.id)
            playlistToast = t("Volverá a recomendarse", "Will recommend again", "Voltará a ser recomendado")
        } else {
            notRecommendedTrackIDs.insert(track.id)
            playlistToast = t("No se recomendará más", "Won't recommend again", "Não será mais recomendado")
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    func toggleNotRecommendedAlbum(_ albumID: String) {
        guard !albumID.isEmpty else { return }
        if notRecommendedAlbumIDs.contains(albumID) {
            notRecommendedAlbumIDs.remove(albumID)
            playlistToast = t("Álbum restaurado en recomendaciones", "Album restored to recommendations", "Álbum restaurado nas recomendações")
        } else {
            notRecommendedAlbumIDs.insert(albumID)
            playlistToast = t("Álbum ocultado de recomendaciones", "Album hidden from recommendations", "Álbum ocultado das recomendações")
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    func toggleNotRecommendedArtist(_ artistName: String) {
        let key = artistName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return }
        if notRecommendedArtistNames.contains(key) {
            notRecommendedArtistNames.remove(key)
            playlistToast = t("Artista restaurado en recomendaciones", "Artist restored to recommendations", "Artista restaurado nas recomendações")
        } else {
            notRecommendedArtistNames.insert(key)
            playlistToast = t("Artista ocultado de recomendaciones", "Artist hidden from recommendations", "Artista ocultado das recomendações")
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    func clearAllNotRecommended() {
        notRecommendedTrackIDs.removeAll()
        notRecommendedAlbumIDs.removeAll()
        notRecommendedArtistNames.removeAll()
        playlistToast = t("Recomendaciones restablecidas", "Recommendations reset", "Recomendações redefinidas")
    }

    func resetShuffleFilters() {
        shuffleFilter = ShuffleFilterState(enabled: true)
    }

    private func saveShuffleFilter() {
        if let data = try? JSONEncoder().encode(shuffleFilter) {
            defaults.set(data, forKey: Keys.shuffleFilterV1)
        }
    }

    func refreshShuffleTree(from catalog: CatalogService) {
        let sig = ShuffleFilterTree.computeSignature(
            albums: catalog.albums,
            singlesAndEPs: catalog.singlesAndEPs,
            collaborations: catalog.collaborations
        )
        if shuffleTree.signature == sig && !shuffleTree.roots.isEmpty {
            return
        }
        shuffleTree = ShuffleFilterTree(
            albums: catalog.albums,
            singlesAndEPs: catalog.singlesAndEPs,
            collaborations: catalog.collaborations,
            signature: sig
        )
    }

    func evalShuffleChain(_ chain: [String], trackKey: String?, ignoreMaster: Bool) -> Bool {
        if !ignoreMaster && !shuffleFilter.enabled { return true }
        if let trackKey {
            if shuffleFilter.enabledTracks.contains(trackKey) { return true }
            if shuffleFilter.disabledTracks.contains(trackKey) { return false }
        }
        for key in chain.reversed() {
            if shuffleFilter.enabledNodes.contains(key) { return true }
            if shuffleFilter.disabledNodes.contains(key) { return false }
        }
        return true
    }

    func isTrackAllowedInRandom(code: String, pos: Int) -> Bool {
        guard shuffleFilter.enabled, !code.isEmpty, pos >= 1 else { return true }
        let id = "\(code):\(pos)"
        if let meta = shuffleTree.trackMeta[id] {
            return evalShuffleChain(meta.chain, trackKey: meta.key, ignoreMaster: false)
        }
        let tKey = "trk:\(id)"
        if shuffleFilter.enabledTracks.contains(tKey) { return true }
        if shuffleFilter.disabledTracks.contains(tKey) { return false }
        return true
    }

    func statsForShuffleNode(_ node: ShuffleFilterNode) -> ShuffleFilterNodeStats {
        let total = node.allTrackKeys.count
        if total == 0 {
            let on = evalShuffleChain(node.chain, trackKey: nil, ignoreMaster: true)
            return ShuffleFilterNodeStats(
                total: 0,
                allowed: 0,
                excluded: 0,
                mode: on ? .all : .none
            )
        }
        var allowed = 0
        for tk in node.allTrackKeys {
            let id = String(tk.dropFirst(4)) // strip "trk:"
            if let meta = shuffleTree.trackMeta[id] {
                if evalShuffleChain(meta.chain, trackKey: tk, ignoreMaster: true) {
                    allowed += 1
                }
            } else {
                allowed += 1
            }
        }
        let excluded = total - allowed
        let mode: ShuffleFilterNodeStats.Mode
        if excluded == 0 {
            mode = .all
        } else if allowed == 0 {
            mode = .none
        } else {
            mode = .partial
        }
        return ShuffleFilterNodeStats(total: total, allowed: allowed, excluded: excluded, mode: mode)
    }

    func toggleShuffleNode(_ nodeKey: String) {
        guard let node = shuffleTree.nodeByKey[nodeKey] else { return }
        let stats = statsForShuffleNode(node)
        let parentChain = Array(node.chain.dropLast())
        let parentOn = parentChain.isEmpty ? true : evalShuffleChain(parentChain, trackKey: nil, ignoreMaster: true)
        let turnOn = !stats.switchOn

        var next = shuffleFilter
        // Clear all descendant node & track overrides so the toggle behaves cleanly
        for k in node.allChildNodeKeys {
            next.disabledNodes.remove(k)
            next.enabledNodes.remove(k)
        }
        for tk in node.allTrackKeys {
            next.disabledTracks.remove(tk)
            next.enabledTracks.remove(tk)
        }

        if turnOn {
            next.disabledNodes.remove(nodeKey)
            if !parentOn {
                next.enabledNodes.insert(nodeKey)
            } else {
                next.enabledNodes.remove(nodeKey)
            }
        } else {
            next.enabledNodes.remove(nodeKey)
            if parentOn {
                next.disabledNodes.insert(nodeKey)
            } else {
                next.disabledNodes.remove(nodeKey)
            }
        }
        shuffleFilter = next
    }

    func toggleShuffleTrack(code: String, pos: Int) {
        let id = "\(code):\(pos)"
        guard let meta = shuffleTree.trackMeta[id] else { return }
        let parentOn = evalShuffleChain(meta.chain, trackKey: nil, ignoreMaster: true)
        let curOn = evalShuffleChain(meta.chain, trackKey: meta.key, ignoreMaster: true)
        let turnOn = !curOn

        var next = shuffleFilter
        if turnOn {
            next.disabledTracks.remove(meta.key)
            if !parentOn {
                next.enabledTracks.insert(meta.key)
            } else {
                next.enabledTracks.remove(meta.key)
            }
        } else {
            next.enabledTracks.remove(meta.key)
            if parentOn {
                next.disabledTracks.insert(meta.key)
            } else {
                next.disabledTracks.remove(meta.key)
            }
        }
        shuffleFilter = next
    }

    func setProfilePhoto(_ image: UIImage?) {
        profileImage = image
        guard let image else {
            try? FileManager.default.removeItem(at: photoURL)
            return
        }
        if let jpeg = image.jpegData(compressionQuality: 0.85) {
            try? jpeg.write(to: photoURL, options: .atomic)
        }
    }

    func isFavorite(_ trackID: String) -> Bool {
        favoriteIDs.contains(trackID)
    }

    func toggleFavorite(_ trackID: String) {
        if favoriteIDs.contains(trackID) {
            favoriteIDs.remove(trackID)
        } else {
            favoriteIDs.insert(trackID)
        }
    }

    func isFavoriteAlbum(_ albumID: String) -> Bool {
        favoriteAlbumIDs.contains(albumID)
    }

    func toggleFavoriteAlbum(_ albumID: String) {
        if favoriteAlbumIDs.contains(albumID) {
            favoriteAlbumIDs.remove(albumID)
        } else {
            favoriteAlbumIDs.insert(albumID)
        }
    }

    func recordRecentAlbum(_ albumID: String) {
        guard !albumID.isEmpty else { return }
        recentAlbumIDs.removeAll { $0 == albumID }
        recentAlbumIDs.insert(albumID, at: 0)
        if recentAlbumIDs.count > 16 {
            recentAlbumIDs = Array(recentAlbumIDs.prefix(16))
        }
    }

    func removeRecentAlbum(_ albumID: String) {
        recentAlbumIDs.removeAll { $0 == albumID }
    }

    @Published var folders: [PlaylistFolder] = PlaylistFolder.load() {
        didSet { PlaylistFolder.save(folders) }
    }
    @Published var playlistToast: String?

    func updatePlaylist(_ id: UUID, _ change: (inout UserPlaylist) -> Void) {
        guard let idx = playlists.firstIndex(where: { $0.id == id }) else { return }
        change(&playlists[idx])
    }

    func createFolder(_ name: String, in parentID: UUID?) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        folders.append(PlaylistFolder(name: trimmed, parentID: parentID))
    }

    /// Borra solo la carpeta: lo que tenía dentro sube un nivel.
    func deleteFolder(_ folder: PlaylistFolder) {
        for i in playlists.indices where playlists[i].folderID == folder.id {
            playlists[i].folderID = folder.parentID
        }
        for i in folders.indices where folders[i].parentID == folder.id {
            folders[i].parentID = folder.parentID
        }
        folders.removeAll { $0.id == folder.id }
    }

    func createPlaylist(name: String, initialTrackID: String? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let ids = initialTrackID.map { [$0] } ?? []
        playlists.insert(UserPlaylist(name: trimmed, trackIDs: ids), at: 0)
    }

    func renamePlaylist(id: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[idx].name = trimmed
    }

    func deletePlaylist(id: UUID) {
        PlaylistCoverStore.delete(playlists.first { $0.id == id }?.coverFile)
        playlists.removeAll { $0.id == id }
    }

    func addTrack(_ trackID: String, to playlistID: UUID) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        if !playlists[idx].trackIDs.contains(trackID) {
            playlists[idx].trackIDs.append(trackID)
            playlists[idx].updatedAt = Date()
        }
    }

    func removeTrack(_ trackID: String, from playlistID: UUID) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[idx].trackIDs.removeAll { $0 == trackID }
        playlists[idx].updatedAt = Date()
    }

    private func savePlaylists() {
        if let data = try? JSONEncoder().encode(playlists) {
            defaults.set(data, forKey: Keys.playlists)
        }
    }

    func filterForShuffle(_ tracks: [PlayableTrack]) -> [PlayableTrack] {
        guard shuffleFilter.enabled else { return tracks }
        let filtered = tracks.filter { track in
            isTrackAllowedInRandom(code: track.code, pos: track.rawPos)
        }
        return filtered.isEmpty ? tracks : filtered
    }

    static func detectSystemLanguage() -> AppLanguage {
        let preferred = (Locale.preferredLanguages.first ?? "en").lowercased()
        if preferred.hasPrefix("es") { return .es }
        if preferred.hasPrefix("pt") { return .pt }
        return .en
    }

    func resetLanguageToSystem() {
        language = Self.detectSystemLanguage()
        defaults.removeObject(forKey: Keys.language)
    }

    func t(_ es: String, _ en: String, _ pt: String? = nil) -> String {
        switch language {
        case .es: return es
        case .en: return en
        case .pt: return pt ?? en
        }
    }
}
