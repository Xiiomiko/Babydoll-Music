import SwiftUI
import UIKit

private enum HomeSectionRoute: Hashable {
    case albums
    case singlesAndEPs
    case collaborations
    case videos
}

struct HomeView: View {
    @EnvironmentObject private var catalog: CatalogService
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var userStore: UserStore
    @ObservedObject private var router = AppNavigationRouter.shared
    @Namespace private var albumZoomNS
    @Environment(\.openURL) private var openURL

    var onOpenSettings: () -> Void

    private var allNodes: [CatalogNode] {
        catalog.albums + catalog.singlesAndEPs + catalog.collaborations
    }

    private var recentAlbums: [CatalogNode] {
        userStore.recentAlbumIDs.compactMap { id in
            allNodes.first(where: { $0.id == id })
        }
    }

    private var favoriteAlbums: [CatalogNode] {
        allNodes.filter { userStore.isFavoriteAlbum($0.id) }
    }

    @State private var suggestedTracks: [PlayableTrack] = []

    private struct DailySeededRNG: RandomNumberGenerator {
        private var state: UInt64
        init(seed: UInt64) { self.state = seed &+ 0x9E3779B97F4A7C15 }
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    private func recomputeSuggestedTracks() {
        let eligible = catalog.allTracks.filter { !userStore.isTrackNotRecommended($0) }
        guard !eligible.isEmpty else {
            suggestedTracks = []
            return
        }
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let daySeed = UInt64((comps.year ?? 2027) * 10000 + (comps.month ?? 1) * 100 + (comps.day ?? 1))
        var rng = DailySeededRNG(seed: daySeed)

        let favAlbumTitles = Set(favoriteAlbums.map { $0.displayTitle.lowercased() })
        let favoritesPool = eligible.filter { userStore.isFavorite($0.id) }.shuffled(using: &rng)
        let otherPool = eligible.filter { !userStore.isFavorite($0.id) }.sorted { a, b in
            let aFavAlb = favAlbumTitles.contains(a.collectionTitle.lowercased())
            let bFavAlb = favAlbumTitles.contains(b.collectionTitle.lowercased())
            if aFavAlb != bFavAlb { return aFavAlb }
            let aPlays = userStore.playCounts[a.id] ?? 0
            let bPlays = userStore.playCounts[b.id] ?? 0
            if aPlays != bPlays { return aPlays < bPlays }
            return a.id < b.id
        }

        // Baraja dentro de los bloques poco escuchados / álbumes favoritos para variedad diaria
        let topOther = Array(otherPool.prefix(max(24, otherPool.count / 2))).shuffled(using: &rng)
        let restOther = Array(otherPool.dropFirst(max(24, otherPool.count / 2))).shuffled(using: &rng)

        var result: [PlayableTrack] = []
        var albumCounts: [String: Int] = [:]
        var usedIDs = Set<String>()

        func tryAdd(_ t: PlayableTrack) -> Bool {
            guard !usedIDs.contains(t.id) else { return false }
            let alb = t.collectionTitle.lowercased()
            guard albumCounts[alb, default: 0] < 2 else { return false }
            result.append(t)
            usedIDs.insert(t.id)
            albumCounts[alb, default: 0] += 1
            return true
        }

        // Máximo 3 favoritas
        var favAdded = 0
        for t in favoritesPool {
            if favAdded >= 3 || result.count >= 12 { break }
            if tryAdd(t) { favAdded += 1 }
        }
        // Resto: poco escuchadas y de álbumes favoritos (máximo 2 por álbum)
        for t in topOther + restOther {
            if result.count >= 12 { break }
            _ = tryAdd(t)
        }
        suggestedTracks = result
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if catalog.isLoading && catalog.albums.isEmpty {
                        VStack(spacing: 12) {
                            ProgressView()
                                .controlSize(.large)
                            Text(userStore.t("Cargando catálogo...", "Loading catalog...", "Carregando catálogo..."))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 90)
                    } else if let error = catalog.errorMessage, catalog.albums.isEmpty {
                        ContentUnavailableView {
                            Label(userStore.t("Sin conexión", "No Connection", "Sem conexão"), systemImage: "wifi.exclamationmark")
                        } description: {
                            Text(error)
                        } actions: {
                            Button(userStore.t("Reintentar", "Retry", "Tentar novamente")) {
                                Task { await catalog.loadCatalog(forceRefresh: true) }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(.top, 60)
                    } else {
                        // 1. Canciones sugeridas (primero siempre en Inicio)
                        if !suggestedTracks.isEmpty {
                            suggestedTracksColumnsSection(
                                title: userStore.t("Canciones sugeridas", "Suggested Songs", "Músicas sugeridas"),
                                tracks: suggestedTracks
                            )
                        }

                        // 3. Mis álbumes favoritos
                        if !favoriteAlbums.isEmpty {
                            albumCompactSection(
                                title: userStore.t("Mis álbumes favoritos", "Favorite Albums", "Meus álbuns favoritos"),
                                items: favoriteAlbums,
                                showFavoriteBadge: true
                            )
                        }

                        // 4. Álbumes (Hero Apple Music)
                        if !catalog.albums.isEmpty {
                            heroSection(
                                title: userStore.t("Álbumes", "Albums", "Álbuns"),
                                route: .albums,
                                items: catalog.albums
                            )
                            .inspectableLayout(id: "home.section.albums", label: "Inicio · Álbumes", screen: "Inicio")
                        }

                        if !catalog.singlesAndEPs.isEmpty {
                            compactSection(
                                title: userStore.t("Sencillos y EPs", "Singles & EPs", "Singles e EPs"),
                                route: .singlesAndEPs,
                                items: catalog.singlesAndEPs
                            )
                            .inspectableLayout(id: "home.section.singles", label: "Inicio · Sencillos y EPs", screen: "Inicio")
                        }

                        if !catalog.collaborations.isEmpty {
                            compactSection(
                                title: userStore.t("Colaboraciones", "Collaborations", "Colaborações"),
                                route: .collaborations,
                                items: catalog.collaborations
                            )
                            .inspectableLayout(id: "home.section.collabs", label: "Inicio · Colaboraciones", screen: "Inicio")
                        }

                        if !catalog.videos.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                NavigationLink(value: HomeSectionRoute.videos) {
                                    sectionHeader(userStore.t("Videos", "Videos", "Vídeos"))
                                }
                                .buttonStyle(.plain)
                                .inspectableLayout(id: "home.section.videos", label: "Inicio · Videos", screen: "Inicio")

                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(spacing: 14) {
                                        ForEach(catalog.videos) { video in
                                            Button {
                                                if let url = video.telegramURL {
                                                    openURL(url)
                                                }
                                            } label: {
                                                VideoCardView(video: video)
                                            }
                                            .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))
                                        }
                                    }
                                    .padding(.horizontal, 18)
                                }
                            }
                        }
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .trackDockScroll()
            .navigationDestination(for: HomeSectionRoute.self) { route in
                switch route {
                case .albums:
                    CollectionGridView(
                        title: userStore.t("Álbumes", "Albums", "Álbuns"),
                        items: catalog.albums
                    )
                case .singlesAndEPs:
                    CollectionGridView(
                        title: userStore.t("Sencillos y EPs", "Singles & EPs", "Singles e EPs"),
                        items: catalog.singlesAndEPs
                    )
                case .collaborations:
                    CollectionGridView(
                        title: userStore.t("Colaboraciones", "Collaborations", "Colaborações"),
                        items: catalog.collaborations
                    )
                case .videos:
                    VideosListView()
                }
            }
            .navigationDestination(item: $router.pendingBabydollAlbum) { node in
                DetailView(node: node)
            }
            .navigationDestination(item: $router.pendingBabydollArtist) { entry in
                BabydollArtistDetailView(entry: entry)
            }
            .barHeader(userStore.t("Inicio", "Home", "Início"), hidesOnScroll: true)
            .onAppear {
                if suggestedTracks.isEmpty { recomputeSuggestedTracks() }
            }
            .onChange(of: catalog.lastUpdated) { _, _ in recomputeSuggestedTracks() }
            .onChange(of: userStore.favoriteIDs) { _, _ in recomputeSuggestedTracks() }
            .onChange(of: userStore.favoriteAlbumIDs) { _, _ in recomputeSuggestedTracks() }
            .onChange(of: userStore.notRecommendedTrackIDs) { _, _ in recomputeSuggestedTracks() }
            .onChange(of: userStore.notRecommendedAlbumIDs) { _, _ in recomputeSuggestedTracks() }
            .onChange(of: userStore.notRecommendedArtistNames) { _, _ in recomputeSuggestedTracks() }
            .toolbar {
                ProfileToolbarItem(
                    image: userStore.profileImage,
                    label: userStore.t("Perfil y ajustes", "Profile and settings", "Perfil e ajustes"),
                    action: onOpenSettings
                )
            }
        }
        .tint(.primary)
    }

    private func sectionHeader(_ title: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(.primary)
            Image(systemName: "chevron.right")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 18)
        .contentShape(Rectangle())
    }

    private func heroSection(title: String, route: HomeSectionRoute, items: [CatalogNode]) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            NavigationLink(value: route) {
                sectionHeader(title)
            }
            .buttonStyle(.plain)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items) { node in
                        let zoomID = "home_hero_\(title)_\(node.id)"
                        NavigationLink {
                            DetailView(node: node)
                                .albumZoomDestination(sourceID: zoomID, in: albumZoomNS)
                        } label: {
                            HeroAlbumCardView(node: node)
                        }
                        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))
                        .albumZoomSource(id: zoomID, in: albumZoomNS)
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private func albumCompactSection(title: String, items: [CatalogNode], showFavoriteBadge: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 18)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 13) {
                    ForEach(items) { node in
                        let zoomID = "home_compact_\(title)_\(node.id)"
                        NavigationLink {
                            DetailView(node: node)
                                .albumZoomDestination(sourceID: zoomID, in: albumZoomNS)
                        } label: {
                            CollectionCardView(node: node)
                        }
                        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.95))
                        .albumZoomSource(id: zoomID, in: albumZoomNS)
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private func suggestedTracksColumnsSection(title: String, tracks: [PlayableTrack]) -> some View {
        let chunks: [[PlayableTrack]] = stride(from: 0, to: tracks.count, by: 3).map {
            Array(tracks[$0..<min($0 + 3, tracks.count)])
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(.horizontal, 18)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(Array(chunks.enumerated()), id: \.offset) { _, group in
                        VStack(spacing: 0) {
                            ForEach(Array(group.enumerated()), id: \.element.id) { idx, track in
                                HStack(spacing: 8) {
                                    Button {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        player.play(track: track, in: tracks)
                                    } label: {
                                        HStack(spacing: 12) {
                                            CachedCoverImage(url: track.thumbURL ?? track.coverURL, cornerRadius: 6)
                                                .frame(width: 52, height: 52)
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                        .strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
                                                )

                                            VStack(alignment: .leading, spacing: 2) {
                                                HStack(spacing: 4) {
                                                    Text(track.title)
                                                        .font(.system(size: 15, weight: .semibold))
                                                        .foregroundStyle(.primary)
                                                        .lineLimit(1)
                                                    if track.isExplicit == true {
                                                        ExplicitBadge(useVibrancy: false)
                                                    }
                                                }
                                                Text(track.artist)
                                                    .font(.system(size: 13))
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }

                                            Spacer(minLength: 6)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.97))

                                    if player.currentTrack?.id == track.id {
                                        AnimatedEQBars(isPlaying: player.isPlaying, tint: .primary.opacity(0.75))
                                            .frame(height: 13)
                                    }

                                    Menu {
                                        Button {
                                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                            player.playNextInQueue(track)
                                        } label: {
                                            Label(userStore.t("Reproducir después", "Play Next", "Tocar em seguida"), systemImage: "text.line.first.and.arrowtriangle.forward")
                                        }
                                        Button {
                                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                            userStore.toggleFavorite(track.id)
                                        } label: {
                                            let fav = userStore.isFavorite(track.id)
                                            Label(
                                                fav ? userStore.t("Quitar de favoritos", "Remove Favorite", "Remover favorito")
                                                    : userStore.t("Agregar a favoritos", "Add to Favorites", "Adicionar aos favoritos"),
                                                systemImage: fav ? "star.slash" : "star"
                                            )
                                        }
                                    } label: {
                                        Image(systemName: "ellipsis")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 28, height: 32)
                                            .contentShape(Rectangle())
                                    }
                                }
                                .padding(.vertical, 8)

                                if idx < group.count - 1 {
                                    Divider()
                                        .padding(.leading, 64)
                                }
                            }
                        }
                        .frame(width: 298)
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private func compactSection(title: String, route: HomeSectionRoute, items: [CatalogNode]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: route) {
                sectionHeader(title)
            }
            .buttonStyle(.plain)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 13) {
                    ForEach(items) { node in
                        let zoomID = "home_shelf_\(title)_\(node.id)"
                        NavigationLink {
                            DetailView(node: node)
                                .albumZoomDestination(sourceID: zoomID, in: albumZoomNS)
                        } label: {
                            CollectionCardView(node: node)
                        }
                        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.95))
                        .albumZoomSource(id: zoomID, in: albumZoomNS)
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }
}


extension View {
    /// Desactivado: iOS 26+ aplica .scrollEdgeEffectStyle(.soft, for: .all) nativamente sin velo gris.
    func topBlurFade(height: CGFloat = 104, opacity: Double = 0.96) -> some View {
        self
    }
}

extension View {
    /// Exact iKoda scroll edge effect (Koda/App/RootView.swift:139): soft progressive blur at BOTH top and bottom (above the dock).
    @ViewBuilder
    func ikodaScrollEdgeEffect() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self
                .scrollEdgeEffectStyle(.soft, for: .all)
                .scrollEdgeEffectHidden(false, for: .all)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
