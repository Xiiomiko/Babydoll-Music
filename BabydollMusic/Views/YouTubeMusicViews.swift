import AVFoundation
import SwiftUI
import UIKit

// MARK: - Native iOS 18+ Album Zoom Transition Helpers

extension View {
    @ViewBuilder
    func albumZoomSource(
        id: some Hashable,
        in namespace: Namespace.ID,
        cornerRadius: CGFloat? = nil
    ) -> some View {
        if #available(iOS 18.0, *) {
            if let cornerRadius {
                self.matchedTransitionSource(id: id, in: namespace) { source in
                    source
                        .background(.clear)
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                }
            } else {
                self.matchedTransitionSource(id: id, in: namespace)
            }
        } else {
            self
        }
    }

    @ViewBuilder
    func albumZoomDestination(sourceID: some Hashable, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            self.navigationTransition(.zoom(sourceID: sourceID, in: namespace))
        } else {
            self
        }
    }
}

// MARK: - Apple Music-style Latest Release Action Button (+ / ↓ / progress / ✓)

private struct LatestReleaseActionButton: View {
    let downloadKey: String
    let isInLibrary: Bool
    let isDownloaded: () -> Bool
    let onAddToLibrary: () -> Void
    let onStartDownload: () -> Void
    let onRemoveDownloadOnly: () -> Void
    let onRemoveFromLibrary: () -> Void

    @EnvironmentObject private var userStore: UserStore
    @ObservedObject private var downloader = YouTubeDirectDownloader.shared
    @State private var showRemoveDialog = false

    private var downloadProgress: Double? {
        downloader.progress(for: downloadKey)
    }

    var body: some View {
        let downloadedNow = isDownloaded()
        return Button {
            if downloadProgress != nil {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                downloader.cancelDownload(for: downloadKey)
            } else if !isInLibrary {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onAddToLibrary()
            } else if !downloadedNow {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onStartDownload()
            } else {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showRemoveDialog = true
            }
        } label: {
            ZStack {
                if let progress = downloadProgress {
                    Circle()
                        .stroke(Color.white.opacity(0.24), lineWidth: 2.5)
                    Circle()
                        .trim(from: 0, to: max(0.06, min(1, progress)))
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.2), value: progress)
                    Image(systemName: "stop.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                } else {
                    Circle()
                        .fill(Color.white.opacity(0.18))
                    if !isInLibrary {
                        Image(systemName: "plus")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white.opacity(0.95))
                    } else if !downloadedNow {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(.white.opacity(0.95))
                    } else {
                        Image(systemName: "checkmark")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(.white.opacity(0.95))
                    }
                }
            }
            .frame(width: 32, height: 32)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .confirmationDialog(
            userStore.t(
                "¿Quieres eliminar este álbum de las descargas o de tu biblioteca? Si lo eliminas de la biblioteca, también se borrarán sus canciones de tus favoritas.",
                "Do you want to remove this album from downloads or from your library? Removing it from your library will also remove its songs from your favorites.",
                "Deseja remover este álbum dos downloads ou da sua biblioteca? Removê-lo da biblioteca também removerá suas músicas dos favoritos."
            ),
            isPresented: $showRemoveDialog,
            titleVisibility: .visible
        ) {
            Button(userStore.t("Sólo eliminar la descarga", "Remove Download Only", "Remover apenas o download")) {
                onRemoveDownloadOnly()
            }
            Button(userStore.t("Eliminar de la biblioteca", "Delete from Library", "Excluir da biblioteca"), role: .destructive) {
                onRemoveFromLibrary()
            }
            Button(userStore.t("Cancelar", "Cancel", "Cancelar"), role: .cancel) {}
        }
    }
}

// MARK: - YouTube Music Home View (exact Babydoll HomeView layout & design)

struct YouTubeHomeView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var userStore: UserStore
    @ObservedObject private var yt = YouTubeMusicService.shared
    @ObservedObject private var router = AppNavigationRouter.shared
    @Namespace private var albumZoomNS
    @State private var displayedRecentTracks: [PlayableTrack] = []

    var onOpenSettings: () -> Void
    var onOpenSearch: () -> Void

    /// Always provides suggested artists right at the top using API recommendations, followed artists, or history.
    private var displaySuggestedArtists: [YouTubeArtistRef] {
        var seen = Set<String>()
        var list: [YouTubeArtistRef] = []

        func append(_ artist: YouTubeArtistRef) {
            let key = artist.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty,
                  key != "youtube music",
                  key != "canción",
                  key != "cancion",
                  key != "song",
                  key != "video",
                  seen.insert(key).inserted else { return }
            list.append(artist)
        }

        for a in yt.suggestedArtists { append(a) }
        for a in yt.followedArtists { append(a) }
        let hasPersonalHistory = !yt.suggestedArtists.isEmpty || !yt.followedArtists.isEmpty || !yt.recentTracks.isEmpty || !yt.favoriteAlbums.isEmpty
        let artistSourceTracks = hasPersonalHistory ? yt.recentTracks : (yt.recentTracks + yt.homeShelves.flatMap({ $0.tracks }))
        for track in artistSourceTracks {
            append(
                YouTubeArtistRef(
                    id: "rec_art_\(track.artist.lowercased())",
                    name: track.artist,
                    browseId: yt.cachedArtistBrowseId(for: track),
                    avatarURL: track.coverURL ?? track.thumbURL
                )
            )
            if list.count >= 16 { break }
        }
        return list
    }

    private var displaySuggestedTracks: [PlayableTrack] {
        if !yt.suggestedTracks.isEmpty {
            return yt.suggestedTracks
        }
        var seen = Set<String>()
        var list: [PlayableTrack] = []
        let source = !yt.recentTracks.isEmpty ? yt.recentTracks : yt.homeShelves.flatMap({ $0.tracks })
        for track in source {
            if seen.insert(track.id).inserted {
                list.append(track)
            }
            if list.count >= 12 { break }
        }
        return list
    }

    private var displayRecentAlbums: [YouTubeCollectionItem] {
        yt.recentAlbums
    }

    private var displaySuggestedAlbums: [YouTubeCollectionItem] {
        let recentIDs = Set(yt.recentAlbums.map(\.browseId))
        return yt.suggestedAlbums.filter { !recentIDs.contains($0.browseId) }
    }

    private var hasAnyContent: Bool {
        !displaySuggestedArtists.isEmpty ||
        !displayRecentAlbums.isEmpty ||
        !yt.favoriteAlbums.isEmpty ||
        !displaySuggestedTracks.isEmpty ||
        !yt.recentTracks.isEmpty ||
        !yt.homeShelves.isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 26) {
                    if yt.isLoadingHome && !hasAnyContent {
                        VStack(spacing: 12) {
                            ProgressView()
                                .controlSize(.large)
                            Text(userStore.t("Cargando recomendaciones...", "Loading recommendations...", "Carregando recomendações..."))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 90)
                    } else if let error = yt.homeError, !hasAnyContent {
                        ContentUnavailableView {
                            Label(userStore.t("Sin conexión", "No Connection", "Sem conexão"), systemImage: "wifi.exclamationmark")
                        } description: {
                            Text(error)
                        } actions: {
                            Button(userStore.t("Reintentar", "Retry", "Tentar novamente")) {
                                Task { await yt.fetchHomeShelves(forceRefresh: true) }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(.top, 60)
                    } else {
                        // 1. Canciones sugeridas (primero siempre en Inicio)
                        if !displaySuggestedTracks.isEmpty {
                            suggestedTracksColumnsSection(
                                title: userStore.t("Canciones sugeridas", "Suggested Songs", "Músicas sugeridas"),
                                tracks: displaySuggestedTracks
                            )
                        }

                        // 2. Escuchado recientemente (snapshot estable estilo Apple Music)
                        let visibleRecent = displayedRecentTracks.isEmpty ? yt.recentTracks : displayedRecentTracks
                        if !visibleRecent.isEmpty {
                            compactSection(
                                title: userStore.t("Escuchado recientemente", "Recently Played", "Ouvido recentemente"),
                                tracks: visibleRecent
                            )
                        }

                        // 2. Álbumes recomendados (Hero visual Apple Music)
                        if !displaySuggestedAlbums.isEmpty {
                            albumHeroSection(
                                title: userStore.t("Álbumes recomendados", "Recommended Albums", "Álbuns recomendados"),
                                items: displaySuggestedAlbums
                            )
                        }

                        // 3. Mis álbumes favoritos
                        if !yt.favoriteAlbums.isEmpty {
                            albumCompactSection(
                                title: userStore.t("Mis álbumes favoritos", "Favorite Albums", "Meus álbuns favoritos"),
                                items: yt.favoriteAlbums,
                                showFavoriteBadge: false
                            )
                        }

                        // 5. Estantes anónimos regionales de YouTube Music solo si el usuario aún no tiene historial propio
                        let hasPersonalData = !yt.recentTracks.isEmpty || !yt.followedArtists.isEmpty || !yt.favoriteAlbums.isEmpty || !yt.suggestedTracks.isEmpty
                        if !hasPersonalData {
                            ForEach(yt.homeShelves.filter { !$0.tracks.isEmpty }) { shelf in
                                compactSection(title: shelf.title, tracks: shelf.tracks)
                            }
                        }

                        // 6. Artistas sugeridos al final de la pantalla de inicio
                        if !displaySuggestedArtists.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                sectionHeader(userStore.t("Artistas sugeridos", "Suggested Artists", "Artistas sugeridos"), showChevron: false)
                                artistHorizontalShelf(displaySuggestedArtists)
                            }
                        }
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 30)
            }
            .trackDockScroll()
            .onAppear {
                displayedRecentTracks = yt.recentTracks
                Task {
                    await yt.fetchHomeShelves()
                }
            }
            .onChange(of: yt.recentTracks.isEmpty) { _, isEmpty in
                if !isEmpty && displayedRecentTracks.isEmpty {
                    displayedRecentTracks = yt.recentTracks
                }
            }
            .task {
                await yt.fetchHomeShelves()
            }
            .navigationDestination(item: $router.pendingYTArtist) { ref in
                YouTubeArtistView(
                    artistName: ref.name,
                    browseId: ref.browseId,
                    fallbackAvatarURL: ref.avatarURL
                )
            }
            .navigationDestination(item: $router.pendingYTAlbum) { album in
                YouTubeCollectionView(
                    title: album.title,
                    artist: album.artist,
                    subtitle: album.subtitle,
                    browseId: album.browseId,
                    coverURL: album.coverURL
                )
                .id(album.browseId)
            }
            .barHeader(userStore.t("Inicio", "Home", "Início"), hidesOnScroll: true)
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

    private func sectionHeader(_ title: String, showChevron: Bool = true) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            if showChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 18)
        .contentShape(Rectangle())
    }

    private func albumHeroSection(title: String, items: [YouTubeCollectionItem]) -> some View {
        let visibleItems = items.filter { !userStore.isAlbumNotRecommended($0.browseId) }
        return Group {
        if !visibleItems.isEmpty {
        VStack(alignment: .leading, spacing: 13) {
            sectionHeader(title, showChevron: false)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(visibleItems) { item in
                        let zoomID = "yt_hero_\(title)_\(item.browseId)"
                        NavigationLink {
                            YouTubeCollectionView(
                                title: item.title,
                                artist: item.artist ?? "",
                                subtitle: item.subtitle,
                                browseId: item.browseId,
                                coverURL: item.coverURL
                            )
                            .albumZoomDestination(sourceID: zoomID, in: albumZoomNS)
                        } label: {
                            heroAlbumCard(item: item, width: 236)
                        }
                        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))
                        .albumZoomSource(id: zoomID, in: albumZoomNS)
                        .contextMenu {
                            let isHidden = userStore.isAlbumNotRecommended(item.browseId)
                            Button {
                                userStore.toggleNotRecommendedAlbum(item.browseId)
                            } label: {
                                Label(
                                    isHidden
                                        ? userStore.t("Volver a recomendar", "Recommend Again", "Recomendar novamente")
                                        : userStore.t("No recomendar este álbum", "Suggest Less Like This Album", "Sugerir menos este álbum"),
                                    systemImage: isHidden ? "hand.thumbsdown.fill" : "hand.thumbsdown"
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
            }
        }
        }
        }
    }

    private func albumCompactSection(title: String, items: [YouTubeCollectionItem], showFavoriteBadge: Bool) -> some View {
        let visibleItems = items.filter { showFavoriteBadge || !userStore.isAlbumNotRecommended($0.browseId) }
        return Group {
        if !visibleItems.isEmpty {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(title, showChevron: false)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 13) {
                    ForEach(visibleItems) { item in
                        let zoomID = "yt_compact_\(title)_\(item.browseId)"
                        NavigationLink {
                            YouTubeCollectionView(
                                title: item.title,
                                artist: item.artist ?? "",
                                subtitle: item.subtitle,
                                browseId: item.browseId,
                                coverURL: item.coverURL
                            )
                            .albumZoomDestination(sourceID: zoomID, in: albumZoomNS)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                CachedCoverImage(url: item.coverURL, cornerRadius: 8)
                                    .frame(width: 158, height: 158)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .circular)
                                            .strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
                                    )
                                    .shadow(color: .black.opacity(0.22), radius: 8, x: 0, y: 4)

                                VStack(alignment: .leading, spacing: 1.5) {
                                    Text(item.title)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .lineLimit(1)
                                        .foregroundStyle(.primary)

                                    let sub = [item.artist, item.subtitle]
                                        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                                        .filter { !$0.isEmpty }
                                        .first ?? ""
                                    if !sub.isEmpty {
                                        Text(sub)
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .frame(width: 158, alignment: .leading)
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
    }

    private func heroAlbumCard(item: YouTubeCollectionItem, width: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            CachedCoverImage(url: item.coverURL, cornerRadius: 10)
                .frame(width: width, height: width)

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .black.opacity(0.26), location: 0.45),
                    .init(color: .black.opacity(0.84), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: width * 0.50)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .circular))

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 15.5, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                let sub = [item.artist, item.subtitle]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " • ")
                if !sub.isEmpty {
                    Text(sub)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.76))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 13)
        }
        .frame(width: width, height: width)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .circular))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .circular)
                .strokeBorder(.white.opacity(0.09), lineWidth: 0.6)
        )
        .shadow(color: .black.opacity(0.30), radius: 12, x: 0, y: 7)
    }

    private func suggestedTracksColumnsSection(title: String, tracks: [PlayableTrack]) -> some View {
        let chunks: [[PlayableTrack]] = stride(from: 0, to: tracks.count, by: 3).map {
            Array(tracks[$0..<min($0 + 3, tracks.count)])
        }
        return VStack(alignment: .leading, spacing: 10) {
            NavigationLink {
                YouTubeShelfListView(title: title, tracks: tracks)
            } label: {
                sectionHeader(title)
            }
            .buttonStyle(.plain)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(Array(chunks.enumerated()), id: \.offset) { _, group in
                        VStack(spacing: 0) {
                            ForEach(Array(group.enumerated()), id: \.element.id) { idx, track in
                                HStack(spacing: 8) {
                                    Button {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        yt.recordRecentTrack(track)
                                        player.play(track: track, in: tracks)
                                    } label: {
                                        HStack(spacing: 12) {
                                            CachedCoverImage(url: track.thumbURL ?? track.coverURL, cornerRadius: 6)
                                                .frame(width: 52, height: 52)
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 6, style: .circular)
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
                                        trackContextMenu(track: track)
                                    } label: {
                                        Image(systemName: "ellipsis")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 28, height: 32)
                                            .contentShape(Rectangle())
                                    }
                                }
                                .padding(.vertical, 8)
                                .contextMenu {
                                    trackContextMenu(track: track)
                                }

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

    private func compactSection(title: String, tracks: [PlayableTrack]) -> some View {
        let visibleTracks = tracks.filter { !userStore.isTrackNotRecommended($0) }
        return Group {
        if !visibleTracks.isEmpty {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink {
                YouTubeShelfListView(title: title, tracks: visibleTracks)
            } label: {
                sectionHeader(title)
            }
            .buttonStyle(.plain)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 13) {
                    ForEach(visibleTracks) { track in
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            yt.recordRecentTrack(track)
                            player.play(track: track, in: tracks)
                        } label: {
                            compactCard(track: track, width: 158)
                        }
                        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.95))
                        .contextMenu {
                            trackContextMenu(track: track)
                        }
                    }
                }
                .padding(.horizontal, 18)
            }
        }
        }
        }
    }

    /// Matches CollectionCardView geometry & visual treatment from Babydoll's original HomeView
    private func compactCard(track: PlayableTrack, width: CGFloat) -> some View {
        let cardWidth: CGFloat = track.isMusicVideo ? (width * 16.0 / 9.0).rounded() : width
        return VStack(alignment: .leading, spacing: 6) {
            CachedCoverImage(url: track.thumbURL ?? track.coverURL, cornerRadius: 6)
                .frame(width: cardWidth, height: width)
                .clipped()
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .circular)
                        .strokeBorder(.white.opacity(0.07), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.22), radius: 8, x: 0, y: 4)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 4) {
                    Text(track.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(.primary)
                    if track.isExplicit == true {
                        ExplicitBadge(useVibrancy: false)
                    }
                }

                Text(track.artist)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(width: cardWidth, alignment: .leading)
    }

    @ViewBuilder
    private func trackContextMenu(track: PlayableTrack) -> some View {
        let isHidden = userStore.isTrackIDNotRecommended(track.id)
        Button {
            userStore.toggleNotRecommendedTrack(track)
        } label: {
            Label(
                isHidden
                    ? userStore.t("Volver a recomendar", "Recommend Again", "Recomendar novamente")
                    : (track.isMusicVideo
                        ? userStore.t("No recomendar este video", "Suggest Less Like This Video", "Sugerir menos este vídeo")
                        : userStore.t("No recomendar esta canción", "Suggest Less Like This", "Sugerir menos esta música")),
                systemImage: isHidden ? "hand.thumbsdown.fill" : "hand.thumbsdown"
            )
        }
        Button {
            router.pendingYTArtist = YouTubeArtistRef(
                id: "ctx_art_\(track.artist.lowercased())",
                name: track.artist,
                browseId: yt.cachedArtistBrowseId(for: track),
                avatarURL: track.coverURL
            )
        } label: {
            Label(userStore.t("Ver artista", "View Artist", "Ver artista"), systemImage: "person.circle")
        }
        Button {
            player.playNextInQueue(track)
        } label: {
            Label(userStore.t("Reproducir siguiente", "Play Next", "Reproduzir a seguir"), systemImage: "text.insert")
        }
        Button {
            player.appendToQueue(track)
        } label: {
            Label(userStore.t("Agregar a la cola", "Add to Queue", "Adicionar à fila"), systemImage: "text.append")
        }
        if track.code == "yt" {
            Button {
                YouTubeDirectDownloader.shared.downloadAndShare(track: track)
            } label: {
                Label(
                    track.isMusicVideo
                        ? userStore.t("Descargar video", "Download Video", "Baixar vídeo")
                        : userStore.t("Descargar", "Download", "Baixar"),
                    systemImage: "arrow.down.circle"
                )
            }
        }
        if let shareURL = track.shareableURL {
            ShareLink(item: shareURL, message: Text("\(track.title) — \(track.artist)")) {
                Label(userStore.t("Compartir", "Share", "Compartilhar"), systemImage: "square.and.arrow.up")
            }
        }
    }
}

private struct YouTubeShelfListView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var yt = YouTubeMusicService.shared

    let title: String
    let tracks: [PlayableTrack]

    @State private var selectedArtist: YouTubeArtistRef?

    private var uniqueTracks: [PlayableTrack] {
        var seen = Set<String>()
        return tracks.filter { seen.insert($0.id).inserted }
    }

    var body: some View {
        let items = uniqueTracks
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 0) {
                ForEach(items) { track in
                    YouTubeTrackRow(
                        track: track,
                        isCurrent: player.currentTrack?.id == track.id,
                        useNeutralFavoriteStar: true,
                        onOpenArtist: { artist in
                            selectedArtist = artist
                        }
                    ) {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        yt.recordRecentTrack(track)
                        player.play(track: track, in: items, source: title)
                    }
                    Divider()
                        .overlay(Color.white.opacity(0.14))
                        .blendMode(.plusLighter)
                        .padding(.leading, 80)
                        .padding(.trailing, 18)
                }
            }
            .padding(.vertical, 12)
        }
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
        .navigationDestination(item: $selectedArtist) { artist in
            YouTubeArtistView(
                artistName: artist.name,
                browseId: artist.browseId,
                fallbackAvatarURL: artist.avatarURL
            )
        }
        .environment(\.colorScheme, .dark)
        .trackDockScroll()
    }
}

/// Solid background sampled directly from the bottom 25% pixel band of the artist's photo
/// (or custom Ariana Grande video frame when active), so the hero fades seamlessly into the
/// exact same color behind Top Canciones, Álbumes, and Sencillos y EPs — matching Apple Music 1-to-1.
/// Displays an artist's circular avatar, showing `fallbackURL` immediately and seamlessly
/// upgrading to the high-res Apple Music `profileURL` (1000x1000, cached 48h).
private enum ArtistAvatarCropper {
    private static let cache = NSCache<NSURL, UIImage>()

    static func cachedCropped(for url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    /// Removes baked solid-white or transparent padding around Apple Music artist circular PNGs
    /// (e.g. `mzstatic.com` social preview cards where a circle sits inside a white frame).
    private static let rectCache = NSCache<NSString, UIImage>()

    static func cachedCroppedRect(for url: URL) -> UIImage? {
        rectCache.object(forKey: (url.absoluteString + "#rect") as NSString)
    }

    static func cropIfPadded(_ image: UIImage, cacheKey: URL, inscribedSquare: Bool = false) -> UIImage {
        if inscribedSquare {
            let key = (cacheKey.absoluteString + "#rect") as NSString
            if let existing = rectCache.object(forKey: key) {
                return existing
            }
            let result = detectAndCropPadding(from: image, inscribedSquare: true) ?? image
            rectCache.setObject(result, forKey: key)
            return result
        }
        if let existing = cache.object(forKey: cacheKey as NSURL) {
            return existing
        }
        let result = detectAndCropPadding(from: image, inscribedSquare: false) ?? image
        cache.setObject(result, forKey: cacheKey as NSURL)
        return result
    }

    private static func detectAndCropPadding(from image: UIImage, inscribedSquare: Bool) -> UIImage? {
        guard let cg = image.cgImage else { return nil }
        let origW = cg.width
        let origH = cg.height
        guard origW >= 64, origH >= 64 else { return nil }

        let sampleSize = 128
        let bytesPerRow = sampleSize * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * sampleSize)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: &pixels,
                  width: sampleSize,
                  height: sampleSize,
                  bitsPerComponent: 8,
                  bytesPerRow: bytesPerRow,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))

        func isPadding(_ x: Int, _ y: Int) -> Bool {
            let idx = (y * sampleSize + x) * 4
            let r = pixels[idx]
            let g = pixels[idx + 1]
            let b = pixels[idx + 2]
            let a = pixels[idx + 3]
            if a < 25 { return true }
            return r >= 235 && g >= 235 && b >= 235
        }

        // Only crop when all 4 corners are solid white or transparent (padded social card).
        let corners = [(2, 2), (sampleSize - 3, 2), (2, sampleSize - 3), (sampleSize - 3, sampleSize - 3)]
        guard corners.allSatisfy({ isPadding($0.0, $0.1) }) else { return nil }

        var minX = sampleSize
        var minY = sampleSize
        var maxX = -1
        var maxY = -1
        for y in 0..<sampleSize {
            for x in 0..<sampleSize {
                if !isPadding(x, y) {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX > minX, maxY > minY else { return nil }

        let contentW = maxX - minX + 1
        let contentH = maxY - minY + 1
        // Confirm there is real outer padding (at least 6% on one side) and content isn't tiny noise.
        let hasPadding = minX >= 7 || minY >= 7 || (sampleSize - 1 - maxX) >= 7 || (sampleSize - 1 - maxY) >= 7
        guard hasPadding, contentW >= 24, contentH >= 24 else { return nil }

        // For circular avatars: trim 2.5% inward to remove the anti-aliased white halo.
        // For rectangular headers (ArtistInfoSheet): use the inscribed square (~15% per side)
        // so zero white corners remain around the circular Apple Music PNG.
        let factor = inscribedSquare ? 0.15 : 0.025
        let insetX = Double(contentW) * factor
        let insetY = Double(contentH) * factor
        let sx = Double(origW) / Double(sampleSize)
        let sy = Double(origH) / Double(sampleSize)

        let cropRect = CGRect(
            x: (Double(minX) + insetX) * sx,
            y: (Double(minY) + insetY) * sy,
            width: max(1, (Double(contentW) - insetX * 2) * sx),
            height: max(1, (Double(contentH) - insetY * 2) * sy)
        ).integral.intersection(CGRect(x: 0, y: 0, width: origW, height: origH))

        guard let cropped = cg.cropping(to: cropRect) else { return nil }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
    }
}

struct ArtistAvatarImage: View {
    let artistName: String
    let fallbackURL: URL?
    let cornerRadius: CGFloat

    @State private var resolvedURL: URL?
    @State private var croppedImage: UIImage?
    @State private var didFinishAppleLookup = false

    private var activeURL: URL? {
        if let apple = resolvedURL ?? AnimatedArtworkService.cachedArtistAssetsSync(for: artistName)?.profileURL {
            return apple
        }
        return didFinishAppleLookup ? fallbackURL : nil
    }

    var body: some View {
        Group {
            if let display = croppedImage ?? activeURL.flatMap({ ArtistAvatarCropper.cachedCropped(for: $0) }) {
                Image(uiImage: display)
                    .resizable()
                    .scaledToFill()
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            } else {
                CachedCoverImage(
                    url: activeURL,
                    cornerRadius: cornerRadius,
                    placeholderIcon: "person.fill"
                )
            }
        }
        .task(id: "\(artistName.lowercased())|\(fallbackURL?.absoluteString ?? "")") {
            guard !artistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                didFinishAppleLookup = true
                return
            }
            if let cached = AnimatedArtworkService.cachedArtistAssetsSync(for: artistName)?.profileURL {
                resolvedURL = cached
                didFinishAppleLookup = true
            }
            if let assets = await AnimatedArtworkService.shared.resolveArtistAssets(artist: artistName),
               let profile = assets.profileURL {
                resolvedURL = profile
            }
            didFinishAppleLookup = true
        }
        .task(id: activeURL?.absoluteString ?? "") {
            guard let url = activeURL else {
                croppedImage = nil
                return
            }
            if let hit = ArtistAvatarCropper.cachedCropped(for: url) {
                croppedImage = hit
                return
            }
            if let img = await ImageCache.shared.loadFirstAvailable(urls: [url]) {
                let processed = await Task.detached(priority: .utility) {
                    ArtistAvatarCropper.cropIfPadded(img, cacheKey: url)
                }.value
                croppedImage = processed
            }
        }
    }
}

struct ArtistSolidBottomBackground: View {
    let imageURL: URL?
    var videoURL: URL? = nil

    @State private var bgColor: Color = Color(white: 0.08)

    var body: some View {
        bgColor
            .ignoresSafeArea()
            .task(id: "\(videoURL?.absoluteString ?? "")|\(imageURL?.absoluteString ?? "")") {
                if let videoURL {
                    let frame: UIImage?
                    if let cached = await Self.extractVideoFrame(from: videoURL) {
                        frame = cached
                    } else {
                        frame = nil
                    }
                    if let frame, let sampled = ArtistInfoSheet.sampleBottomColor(from: frame) {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            bgColor = sampled
                        }
                        return
                    }
                }
                guard let imageURL else { return }
                let img: UIImage?
                if let cached = ImageCache.shared.image(for: imageURL) {
                    img = cached
                } else {
                    img = await ImageCache.shared.load(url: imageURL)
                }
                if let img, let sampled = ArtistInfoSheet.sampleBottomColor(from: img) {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        bgColor = sampled
                    }
                }
            }
    }

    fileprivate static func extractVideoFrame(from url: URL) async -> UIImage? {
        return await Task.detached(priority: .utility) {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 160, height: 160)
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 1.0, preferredTimescale: 600)
            for t in [CMTime(seconds: 0.8, preferredTimescale: 600), CMTime(seconds: 0.2, preferredTimescale: 600), .zero] {
                if let cg = try? generator.copyCGImage(at: t, actualTime: nil) {
                    return UIImage(cgImage: cg)
                }
            }
            return nil
        }.value
    }
}

/// Inline scrolling Apple Music artist hero — exact same proven mechanism as DetailView.swift:
/// lives INSIDE the ScrollView so UIKit natively scrolls it up off-screen at 120fps (no stuck
/// PreferenceKey image behind Top Canciones / Álbumes!) and dissolves seamlessly into DynamicAmbientBackground.
private struct ArtistHeroScrollUpKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

struct InlineArtistHeroArtwork: View {
    let imageURL: URL?
    var animatedVideoURL: URL? = nil
    var height: CGFloat = 500

    @State private var isVideoReady = false

    var body: some View {
        GeometryReader { geo in
            let minY = geo.frame(in: .global).minY
            let pullDown = max(0, minY)
            let scrollUp = max(0, -minY)
            let stretchHeight = height + pullDown
            // True Apple Music separated-layer depth:
            // - On pull-down: hero stretches elastically from the top edge while title & buttons drop naturally.
            // - On scroll-up: hero moves slower than the foreground (~0.42x speed) and softly fades into the solid background.
            let parallaxOffsetY = pullDown > 0 ? -pullDown : (scrollUp * 0.42)
            // Apple Music-style scroll behavior:
            // - Keep the actual hero image/video visible under the top bar while smoothly blurring it
            //   instead of fading into a solid gray/tinted block.
            // - Soft fade only starts once scrolled deep past the hero so there is no harsh cut line.
            let blurStart: CGFloat = 45
            let blurRange: CGFloat = 170
            let blurT = min(1.0, max(0.0, (scrollUp - blurStart) / blurRange))
            let smoothBlurT = blurT * blurT * (3.0 - 2.0 * blurT)
            let scrollBlurRadius: CGFloat = smoothBlurT * 24.0

            let fadeStart: CGFloat = 220
            let fadeRange: CGFloat = 190
            let rawT = min(1.0, max(0.0, (scrollUp - fadeStart) / fadeRange))
            let fadeOpacity = 1.0 - (rawT * rawT * (3.0 - 2.0 * rawT))

            let reflectionH: CGFloat = 240

            ZStack(alignment: .top) {
                // When a custom artist video is active, hide the old profile photo completely so it never flashes through
                if animatedVideoURL == nil {
                    if let imageURL {
                        // Exact same upside-down mirrored reflection + variableBlur + smoothMask as video artists
                        DirectMirroredStaticArtwork(url: imageURL, reflectionHeight: reflectionH)
                            .frame(width: geo.size.width, height: stretchHeight, alignment: .top)
                            .blur(radius: scrollBlurRadius)
                            .opacity(fadeOpacity)
                            .transition(.opacity)
                    } else {
                        Color.black.opacity(0.25)
                            .frame(width: geo.size.width, height: stretchHeight)
                            .opacity(fadeOpacity)
                    }
                } else if let animatedVideoURL {
                    let videoTotalH = stretchHeight + CGFloat(SplitHeroTuning.shared.reflectionHeight)
                    let videoMaskStart = (stretchHeight * 0.96) / max(1, videoTotalH)
                    // Show static cover only until the video renders its first frame so it never flashes blank
                    // AND never bleeds through the video's bottom fade mask as a ghost/double image.
                    if let imageURL {
                        DirectMirroredStaticArtwork(url: imageURL, reflectionHeight: reflectionH)
                            .id("static_\(imageURL.absoluteString)")
                            .frame(width: geo.size.width, height: stretchHeight, alignment: .top)
                            .opacity(isVideoReady ? 0.0 : fadeOpacity)
                    }
                    // Apply fadeOpacity ONLY to the video layer underneath so the CABackdropLayer
                    // inside UniformBlurView never sits inside an ancestor with alpha < 1.0
                    // (which dropped the blur midway through the scroll right as fade began).
                    DirectAnimatedArtworkVideo(
                        url: animatedVideoURL,
                        reflectionHeight: reflectionH,
                        onVideoReady: {
                            withAnimation(.easeOut(duration: 0.25)) {
                                isVideoReady = true
                            }
                        }
                    )
                    .id("video_\(animatedVideoURL.absoluteString)")
                    .frame(width: geo.size.width, height: stretchHeight, alignment: .top)
                    .opacity(fadeOpacity)

                    UniformBlurView(maxBlurRadius: 24.0, progress: smoothBlurT)
                        .frame(width: geo.size.width, height: videoTotalH, alignment: .top)
                        .mask(
                            Gradient.smoothMask(
                                opaqueUntil: videoMaskStart,
                                clearAt: 1.0,
                                curve: .easeInOut,
                                steps: 48
                            )
                        )
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: stretchHeight, alignment: .top)
            .offset(y: parallaxOffsetY)
            .preference(key: ArtistHeroScrollUpKey.self, value: scrollUp)
        }
        .frame(height: height)
        .onChange(of: animatedVideoURL) { _, _ in
            isVideoReady = false
        }
        .animation(.easeInOut(duration: 0.25), value: imageURL)
        .allowsHitTesting(false)
    }
}

// MARK: - Apple Music-Style Artist Page (YouTube Music)

struct YouTubeArtistView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var userStore: UserStore
    @ObservedObject private var yt = YouTubeMusicService.shared
    @ObservedObject private var cal = NowPlayingCalibrator.shared

    let artistName: String
    var browseId: String? = nil
    var fallbackAvatarURL: URL? = nil
    var isSheet: Bool = false

    @Environment(\.dismiss) private var dismiss
    @Namespace private var albumZoomNS
    @State private var page: YouTubeArtistPage?
    @State private var fallbackArtistVideos: [PlayableTrack] = []
    @State private var isLoading: Bool
    @State private var loadError: String?

    init(
        artistName: String,
        browseId: String? = nil,
        fallbackAvatarURL: URL? = nil,
        isSheet: Bool = false
    ) {
        self.artistName = artistName
        self.browseId = browseId
        self.fallbackAvatarURL = fallbackAvatarURL
        self.isSheet = isSheet
        let cached = YouTubeMusicService.shared.cachedArtistPage(name: artistName, browseId: browseId)
        _page = State(initialValue: cached)
        _isLoading = State(initialValue: cached == nil)
    }
    @State private var showBioSheet = false
    @State private var artistLogoURL: URL? = nil
    @State private var appleBannerURL: URL? = nil
    @ObservedObject private var heroVideoStore = ArtistHeroVideoStore.shared
    @State private var animatedHeroURL: URL? = nil
    @State private var showHeroUploadSheet = false
    @State private var showHeroPhotoUploadSheet = false
    @State private var showLogoUploadSheet = false
    @State private var isTopEdgeActive: Bool = false
    @State private var logoAccentColor: Color? = nil

    private var resolvedName: String {
        page?.name ?? artistName
    }

    private var isFollowing: Bool {
        yt.isFollowingArtist(name: resolvedName, browseId: page?.browseId ?? browseId)
    }

    var body: some View {
        ZStack(alignment: .top) {
            // La foto elegida manda sobre el video automático de Apple Music
            let hasCustomPhoto = heroVideoStore.customHeroImageURL(for: resolvedName) != nil
            let activeHeroVideoURL: URL? = hasCustomPhoto ? nil : heroVideoStore.customHeroURL(for: resolvedName) ?? (userStore.animatedArtworkMode != .off ? animatedHeroURL : nil)

            let heroBannerURL = heroVideoStore.customHeroImageURL(for: resolvedName) ?? appleBannerURL ?? AnimatedArtworkService.cachedArtistAssetsSync(for: resolvedName)?.bannerURL ?? page?.bannerURL ?? fallbackAvatarURL
            ArtistSolidBottomBackground(
                imageURL: heroBannerURL,
                videoURL: activeHeroVideoURL
            )
            .id("yt_artist_bg_\(resolvedName)_\(activeHeroVideoURL?.absoluteString ?? heroBannerURL?.absoluteString ?? "")")
            .ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    ZStack(alignment: .bottom) {
                        InlineArtistHeroArtwork(
                            imageURL: heroBannerURL,
                            animatedVideoURL: activeHeroVideoURL,
                            height: 500
                        )
                        .id("yt_artist_hero_\(resolvedName)_\(activeHeroVideoURL?.absoluteString ?? heroBannerURL?.absoluteString ?? "")")

                        heroTitleAndButtons
                            .padding(.bottom, 12)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, isSheet ? 0 : -110)
                    .padding(.bottom, -6)
                    .ignoresSafeArea(edges: .top)

                if let latest = page?.latestRelease {
                    latestReleaseCard(latest)
                        .padding(.horizontal, 18)
                }

                if isLoading && page == nil {
                    HStack {
                        Spacer()
                        ProgressView()
                            .controlSize(.large)
                            .padding(.vertical, 48)
                        Spacer()
                    }
                } else if let error = loadError, page == nil {
                    ContentUnavailableView {
                        Label(artistName, systemImage: "person.crop.circle")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Reintentar") {
                            Task { await loadArtist() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                    }
                    .padding(.top, 20)
                } else if let page {
                    let visibleTopSongs = page.topSongs.filter { !userStore.isTrackNotRecommended($0) }
                    if !visibleTopSongs.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            NavigationLink {
                                YouTubeArtistAllTracksView(
                                    title: userStore.t("Top Canciones", "Top Songs", "Principais músicas"),
                                    tracks: visibleTopSongs,
                                    artistName: resolvedName
                                )
                            } label: {
                                artistSectionHeader(userStore.t("Top Canciones", "Top Songs", "Principais músicas"))
                            }
                            .buttonStyle(.plain)

                            LazyVStack(spacing: 0) {
                                let displayedTopSongs = Array(visibleTopSongs.prefix(10))
                                ForEach(Array(displayedTopSongs.enumerated()), id: \.element.id) { index, track in
                                    YouTubeTrackRow(
                                        track: track,
                                        isCurrent: player.currentTrack?.id == track.id,
                                        useNeutralFavoriteStar: true
                                    ) {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        yt.recordRecentTrack(track)
                                        player.play(track: track, in: page.topSongs, artistOnly: resolvedName)
                                    }
                                    if index < displayedTopSongs.count - 1 {
                                        Rectangle()
                                            .fill(Color.white.opacity(0.14))
                                            .frame(height: 0.75)
                                            .padding(.leading, 92)
                                            .padding(.trailing, 18)
                                    }
                                }
                            }
                        }
                    }

                    let visibleAlbums = page.albums.filter { !userStore.isAlbumNotRecommended($0.browseId) }
                    if !visibleAlbums.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            NavigationLink {
                                YouTubeArtistCollectionGridView(
                                    title: userStore.t("Álbumes", "Albums", "Álbuns"),
                                    artistName: page.name,
                                    items: visibleAlbums
                                )
                            } label: {
                                artistSectionHeader(userStore.t("Álbumes", "Albums", "Álbuns"))
                            }
                            .buttonStyle(.plain)

                            collectionShelf(visibleAlbums, artistName: page.name, sectionID: "albums")
                        }
                    }

                    let visibleSingles = page.singlesAndEPs.filter { !userStore.isAlbumNotRecommended($0.browseId) }
                    if !visibleSingles.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            NavigationLink {
                                YouTubeArtistCollectionGridView(
                                    title: userStore.t("Sencillos y EPs", "Singles & EPs", "Singles e EPs"),
                                    artistName: page.name,
                                    items: visibleSingles
                                )
                            } label: {
                                artistSectionHeader(userStore.t("Sencillos y EPs", "Singles & EPs", "Singles e EPs"))
                            }
                            .buttonStyle(.plain)

                            collectionShelf(visibleSingles, artistName: page.name, sectionID: "singles")
                        }
                    }

                    let artistVideosList: [PlayableTrack] = {
                        var seen = Set<String>()
                        return (page.videos + fallbackArtistVideos)
                            .filter { seen.insert($0.id).inserted }
                            .filter { !userStore.isTrackNotRecommended($0) }
                    }()
                    if !artistVideosList.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            NavigationLink {
                                YouTubeArtistVideosGridView(
                                    title: userStore.t("Videos musicales", "Music Videos", "Videoclipes"),
                                    artistName: page.name,
                                    artistBrowseId: page.browseId,
                                    videos: artistVideosList
                                )
                            } label: {
                                artistSectionHeader(userStore.t("Videos musicales", "Music Videos", "Videoclipes"))
                            }
                            .buttonStyle(.plain)

                            videosShelf(artistVideosList)
                        }
                    }

                    if !page.similarArtists.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            NavigationLink {
                                YouTubeArtistSimilarGridView(
                                    title: userStore.t("Artistas similares", "Similar Artists", "Artistas similares"),
                                    artists: page.similarArtists
                                )
                            } label: {
                                artistSectionHeader(userStore.t("Artistas similares", "Similar Artists", "Artistas similares"))
                            }
                            .buttonStyle(.plain)

                            artistHorizontalShelf(page.similarArtists, useVibrancy: true)
                        }
                    }
                }
            }
            .padding(.bottom, 40)
        }
        .artistTopScrollEdge(active: isTopEdgeActive)
        }

        .onPreferenceChange(ArtistHeroScrollUpKey.self) { scrollUp in
            // Native iOS 26/27 .soft top scroll edge: hidden at rest, smoothly revealed on scroll.
            let shouldActivate = scrollUp > 12.0
            if shouldActivate != isTopEdgeActive {
                withAnimation(.easeOut(duration: 0.22)) {
                    isTopEdgeActive = shouldActivate
                }
            }
        }
        .artistTopScrollEdge(active: isTopEdgeActive)
        .environment(\.colorScheme, .dark)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .trackDockScroll()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let bid = page?.browseId ?? browseId, bid.hasPrefix("UC"),
                   let url = URL(string: "https://music.youtube.com/channel/\(bid)") {
                    ShareLink(item: url, message: Text(resolvedName)) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .offset(y: -1)
                    }
                    .accessibilityLabel(userStore.t("Compartir", "Share", "Compartilhar"))
                } else {
                    ShareLink(item: resolvedName) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .offset(y: -1)
                    }
                    .accessibilityLabel(userStore.t("Compartir", "Share", "Compartilhar"))
                }

                Menu {
                    Button {
                        showBioSheet = true
                    } label: {
                        Label(userStore.t("Información del artista", "Artist Info", "Informações do artista"), systemImage: "info.circle")
                    }
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        let ref = YouTubeArtistRef(
                            id: page?.browseId ?? browseId ?? resolvedName.lowercased(),
                            name: resolvedName,
                            browseId: page?.browseId ?? browseId,
                            avatarURL: page?.bannerURL ?? fallbackAvatarURL
                        )
                        yt.toggleFollowArtist(ref)
                    } label: {
                        Label(
                            isFollowing
                                ? userStore.t("Dejar de seguir", "Unfollow", "Deixar de seguir")
                                : userStore.t("Seguir artista", "Follow Artist", "Seguir artista"),
                            systemImage: isFollowing ? "star.fill" : "star"
                        )
                    }
                    Button {
                        showHeroUploadSheet = true
                    } label: {
                        Label("Subir video de fondo", systemImage: "video.badge.plus")
                    }
                    Button {
                        showHeroPhotoUploadSheet = true
                    } label: {
                        Label("Subir foto de fondo", systemImage: "photo.badge.plus")
                    }
                    Button {
                        showLogoUploadSheet = true
                    } label: {
                        Label("Subir logo del artista", systemImage: "textformat.alt")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .tint(.white)
                .accessibilityLabel(userStore.t("Opciones del artista", "Artist Options", "Opções do artista"))
            }
            if isSheet {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                    }
                }
            }
        }
        .sheet(isPresented: $showBioSheet) {
            ArtistInfoSheet(
                artistName: resolvedName,
                imageURL: heroVideoStore.customHeroImageURL(for: resolvedName) ?? appleBannerURL ?? AnimatedArtworkService.cachedArtistAssetsSync(for: resolvedName)?.bannerURL ?? page?.bannerURL ?? AnimatedArtworkService.cachedArtistAssetsSync(for: resolvedName)?.profileURL ?? fallbackAvatarURL,
                subtitle: page?.subscriberText,
                biography: page?.description ?? userStore.t(
                    "Información del artista obtenida desde YouTube Music.",
                    "Artist information from YouTube Music.",
                    "Informações do artista do YouTube Music."
                ),
                aboutTitle: userStore.t("Acerca de", "About", "Sobre")
            )
        }
        .sheet(isPresented: $showHeroUploadSheet) {
            ArianaHeroUploadSheet(artistName: resolvedName) { newURL in
                withAnimation(.easeInOut(duration: 0.3)) {
                    if newURL != nil {
                        heroVideoStore.clearCustomHeroImage(for: resolvedName)
                    }
                    animatedHeroURL = newURL
                }
            }
        }
        .sheet(isPresented: $showHeroPhotoUploadSheet) {
            ArtistHeroPhotoUploadSheet(artistName: resolvedName) { newPhotoURL in
                withAnimation(.easeInOut(duration: 0.3)) {
                    if let newPhotoURL {
                        appleBannerURL = newPhotoURL
                    } else {
                        appleBannerURL = AnimatedArtworkService.cachedArtistAssetsSync(for: resolvedName)?.bannerURL
                    }
                }
            }
        }
        .sheet(isPresented: $showLogoUploadSheet) {
            ArtistLogoUploadSheet(artistName: resolvedName)
        }
        .task(id: "\(resolvedName)|\(artistLogoURL?.absoluteString ?? "")|\(heroVideoStore.customLogoImage(for: resolvedName) != nil)") {
            if let localLogo = heroVideoStore.customLogoImage(for: resolvedName) {
                let extracted = ArtistInfoSheet.extractCleanAccentColor(from: localLogo)
                withAnimation(.easeInOut(duration: 0.25)) {
                    logoAccentColor = extracted
                }
            } else if let logoURL = artistLogoURL ?? AnimatedArtworkService.cachedArtistAssetsSync(for: resolvedName)?.logoURL {
                if let img = await ImageCache.shared.loadFirstAvailable(urls: [logoURL]) {
                    let extracted = ArtistInfoSheet.extractCleanAccentColor(from: img)
                    withAnimation(.easeInOut(duration: 0.25)) {
                        logoAccentColor = extracted
                    }
                } else {
                    logoAccentColor = nil
                }
            } else {
                logoAccentColor = nil
            }
        }
        .task {
            await loadArtist()
        }
    }

    private var heroTitleAndButtons: some View {
        VStack(spacing: 16) {
            // Artist custom wordmark/logo image when available, otherwise clean Apple Music SF Pro Bold
            if let localLogo = heroVideoStore.customLogoImage(for: resolvedName) {
                let logoScale = heroVideoStore.logoScale(for: resolvedName)
                Image(uiImage: localLogo)
                    .resizable()
                    .scaledToFit()
                    .frame(
                        maxWidth: min(360, 280 * logoScale),
                        maxHeight: min(170, 84 * logoScale)
                    )
                    .shadow(color: .black.opacity(0.32), radius: 10, y: 3)
                    .padding(.horizontal, 16)
            } else if let logoURL = artistLogoURL ?? AnimatedArtworkService.cachedArtistAssetsSync(for: resolvedName)?.logoURL {
                AsyncImage(url: logoURL) { phase in
                    if let image = phase.image {
                        image
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 290, maxHeight: 88)
                            .shadow(color: .black.opacity(0.32), radius: 10, y: 3)
                    } else {
                        artistDisplayTitle
                    }
                }
                .padding(.horizontal, 24)
            } else {
                artistDisplayTitle
            }

            let actionAccent = logoAccentColor ?? .white

            HStack(spacing: 18) {
                VibrantIconCircleButton(
                    systemName: "info",
                    size: 48,
                    iconSize: 17,
                    tint: actionAccent,
                    accessibilityLabel: userStore.t("Información del artista", "Artist Info", "Informações do artista")
                ) {
                    showBioSheet = true
                }

                VibrantPlayCircleButton(
                    size: 68,
                    iconSize: 30,
                    fillColor: actionAccent,
                    accessibilityLabel: userStore.t("Reproducir", "Play", "Reproduzir")
                ) {
                    guard let songs = page?.topSongs, !songs.isEmpty else { return }
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    player.playArtistRadio(tracks: songs, artistName: resolvedName)
                    if let started = player.currentTrack {
                        yt.recordRecentTrack(started)
                    }
                }
                .disabled(page?.topSongs.isEmpty ?? true)
                .opacity((page?.topSongs.isEmpty ?? true) ? 0.5 : 1.0)

                VibrantIconCircleButton(
                    systemName: isFollowing ? "star.fill" : "star",
                    size: 48,
                    iconSize: 17,
                    tint: actionAccent,
                    accessibilityLabel: isFollowing
                        ? userStore.t("Dejar de seguir artista", "Unfollow Artist", "Deixar de seguir")
                        : userStore.t("Seguir artista", "Follow Artist", "Seguir artista")
                ) {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    let ref = YouTubeArtistRef(
                        id: page?.browseId ?? browseId ?? resolvedName.lowercased(),
                        name: resolvedName,
                        browseId: page?.browseId ?? browseId,
                        avatarURL: page?.bannerURL ?? fallbackAvatarURL
                    )
                    yt.toggleFollowArtist(ref)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var artistDisplayTitle: some View {
        Text(resolvedName)
            .font(.system(size: 36, weight: .bold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .padding(.horizontal, 24)
            .shadow(color: .black.opacity(0.28), radius: 10, x: 0, y: 2)
    }

    private func latestReleaseCard(_ release: YouTubeCollectionItem) -> some View {
        let zoomID = "yt_latest_\(release.browseId)"
        return NavigationLink {
            YouTubeCollectionView(
                title: release.title,
                artist: resolvedName,
                subtitle: release.subtitle,
                browseId: release.browseId,
                coverURL: release.coverURL
            )
            .albumZoomDestination(sourceID: zoomID, in: albumZoomNS)
        } label: {
            HStack(spacing: 16) {
                CachedCoverImage(url: release.coverURL, cornerRadius: 8)
                    .frame(width: 86, height: 86)
                    .clipped()

                VStack(alignment: .leading, spacing: 4) {
                    Text(userStore.t("Último lanzamiento", "Latest Release", "Último lançamento").uppercased())
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.58))
                        .vibrantSecondary(.plusLighter)
                    Text(release.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .blendMode(.plusLighter)
                        .lineLimit(1)
                    if !release.subtitle.isEmpty {
                        Text(release.subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.58))
                            .vibrantSecondary(.plusLighter)
                            .lineLimit(1)
                    }
                }
                Spacer()
                LatestReleaseActionButton(
                    downloadKey: "yt_latest_dl_\(release.browseId)",
                    isInLibrary: yt.isFavoriteAlbum(browseId: release.browseId),
                    isDownloaded: { ytLatestDownloaded(release) },
                    onAddToLibrary: {
                        if !yt.isFavoriteAlbum(browseId: release.browseId) {
                            yt.toggleFavoriteAlbum(release)
                        }
                    },
                    onStartDownload: {
                        let key = "yt_latest_dl_\(release.browseId)"
                        Task {
                            if let tracks = try? await yt.fetchCollectionTracks(
                                browseId: release.browseId,
                                fallbackTitle: release.title,
                                fallbackArtist: resolvedName,
                                fallbackCover: release.coverURL
                            ), !tracks.isEmpty {
                                YouTubeDirectDownloader.shared.downloadAlbumSilently(
                                    tracks: tracks,
                                    key: key,
                                    albumTitle: release.title
                                )
                            }
                        }
                    },
                    onRemoveDownloadOnly: {
                        let ids = ytLatestDownloadedTrackIDs(release)
                        YouTubeDirectDownloader.shared.deleteDownloads(trackIDs: ids)
                    },
                    onRemoveFromLibrary: {
                        let ids = ytLatestDownloadedTrackIDs(release)
                        YouTubeDirectDownloader.shared.deleteDownloads(trackIDs: ids)
                        for id in ids where userStore.isFavorite(id) {
                            userStore.toggleFavorite(id)
                        }
                        if yt.isFavoriteAlbum(browseId: release.browseId) {
                            yt.toggleFavoriteAlbum(release)
                        }
                    }
                )
            }
            .padding(14)
            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .background {
                Color.clear
                    .albumZoomSource(id: zoomID, in: albumZoomNS, cornerRadius: 22)
            }
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.10), lineWidth: 0.6))
        }
        .buttonStyle(.plain)
    }

    private func ytLatestDownloadedTrackIDs(_ release: YouTubeCollectionItem) -> [String] {
        let target = release.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return YouTubeDirectDownloader.shared.downloadedTracks
            .filter {
                $0.track.code == "yt" &&
                $0.track.collectionTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == target
            }
            .map(\.id)
    }

    private func ytLatestDownloaded(_ release: YouTubeCollectionItem) -> Bool {
        !ytLatestDownloadedTrackIDs(release).isEmpty
    }

    private func artistSectionHeader(_ title: String, showChevron: Bool = true) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(.white.opacity(0.94))
                .blendMode(.plusLighter)
            if showChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white.opacity(0.52))
                    .vibrantSecondary(.plusLighter)
            }
            Spacer()
        }
        .padding(.horizontal, 18)
        .contentShape(Rectangle())
    }

    private func collectionShelf(_ items: [YouTubeCollectionItem], artistName: String, sectionID: String = "shelf") -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(items) { item in
                    let zoomID = "yt_\(sectionID)_\(item.browseId)"
                    NavigationLink {
                        YouTubeCollectionView(
                            title: item.title,
                            artist: artistName,
                            subtitle: item.subtitle,
                            browseId: item.browseId,
                            coverURL: item.coverURL
                        )
                        .albumZoomDestination(sourceID: zoomID, in: albumZoomNS)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            CachedCoverImage(url: item.coverURL, cornerRadius: 8)
                                .frame(width: 156, height: 156)
                                .clipped()
                                .albumZoomSource(id: zoomID, in: albumZoomNS)
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text(item.title)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.92))
                                    .blendMode(.plusLighter)
                                    .lineLimit(1)
                                if !item.subtitle.isEmpty {
                                    Text(item.subtitle)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.white.opacity(0.58))
                                        .vibrantSecondary(.plusLighter)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .frame(width: 156, alignment: .leading)
                    }
                    .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))
                    .contextMenu {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            yt.toggleFavoriteAlbum(item)
                        } label: {
                            Label(
                                yt.isFavoriteAlbum(browseId: item.browseId)
                                    ? userStore.t("Quitar de álbumes favoritos", "Remove Favorite Album", "Remover álbum favorito")
                                    : userStore.t("Agregar a álbumes favoritos", "Favorite Album", "Favoritar álbum"),
                                systemImage: yt.isFavoriteAlbum(browseId: item.browseId) ? "star.fill" : "star"
                            )
                        }
                        let isAlbumHidden = userStore.isAlbumNotRecommended(item.browseId)
                        Button {
                            userStore.toggleNotRecommendedAlbum(item.browseId)
                        } label: {
                            Label(
                                isAlbumHidden
                                    ? userStore.t("Volver a recomendar", "Recommend Again", "Recomendar novamente")
                                    : userStore.t("No recomendar este álbum", "Suggest Less Like This Album", "Sugerir menos este álbum"),
                                systemImage: isAlbumHidden ? "hand.thumbsdown.fill" : "hand.thumbsdown"
                            )
                        }
                        if !item.browseId.isEmpty, let url = BabydollDeepLink.album(browseId: item.browseId, title: item.title, artist: artistName) {
                            ShareLink(item: url, message: Text(artistName.isEmpty ? item.title : "\(item.title) — \(artistName)")) {
                                Label(userStore.t("Compartir", "Share", "Compartilhar"), systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
        }
    }

    private func videosShelf(_ videos: [PlayableTrack]) -> some View {
        let sortedVideos = yt.sortVideosByDate(videos)
        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(sortedVideos) { video in
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        yt.recordRecentTrack(video)
                        player.play(track: video, in: sortedVideos, artistOnly: resolvedName)
                    } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            CachedCoverImage(url: video.coverURL ?? video.thumbURL, cornerRadius: 8)
                                .frame(width: 210, height: 118)
                                .clipped()
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Text(video.title)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.92))
                                        .blendMode(.plusLighter)
                                        .lineLimit(1)
                                    if video.isExplicit == true {
                                        ExplicitBadge(useVibrancy: true)
                                    }
                                }
                                Text(yt.formattedVideoDate(for: video) ?? video.artist)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.white.opacity(0.58))
                                    .vibrantSecondary(.plusLighter)
                                    .lineLimit(1)
                            }
                        }
                        .frame(width: 210, alignment: .leading)
                    }
                    .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))
                    .task(id: video.msgID) {
                        await yt.fetchMissingVideoDates(for: [video])
                    }
                    .contextMenu {
                        Button {
                            yt.toggleSavedVideo(video)
                        } label: {
                            Label(
                                yt.isSavedVideo(video.id)
                                    ? userStore.t("Quitar de videos guardados", "Remove from Saved Videos", "Remover dos vídeos salvos")
                                    : userStore.t("Guardar video", "Save Video", "Salvar vídeo"),
                                systemImage: yt.isSavedVideo(video.id) ? "bookmark.fill" : "bookmark"
                            )
                        }
                        Button {
                            YouTubeDirectDownloader.shared.downloadAndShare(track: video)
                        } label: {
                            Label(userStore.t("Descargar video", "Download Video", "Baixar vídeo"), systemImage: "arrow.down.circle")
                        }
                        let isVideoHidden = userStore.isTrackIDNotRecommended(video.id)
                        Button {
                            userStore.toggleNotRecommendedTrack(video)
                        } label: {
                            Label(
                                isVideoHidden
                                    ? userStore.t("Volver a recomendar", "Recommend Again", "Recomendar novamente")
                                    : userStore.t("No recomendar este video", "Suggest Less Like This Video", "Sugerir menos este vídeo"),
                                systemImage: isVideoHidden ? "hand.thumbsdown.fill" : "hand.thumbsdown"
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
        }
    }

    private func loadArtist() async {
        // Keep the already-loaded artist page (and its Similar Artists order) stable when returning from an album.
        if let existing = page {
            if fallbackArtistVideos.isEmpty && !existing.name.isEmpty {
                let targetName = existing.name
                let targetID = existing.browseId
                let seed = existing.videos
                Task {
                    let fetched = await yt.fetchArtistAllVideos(artistName: targetName, browseId: targetID, seedVideos: seed, limit: 60)
                    if !fetched.isEmpty {
                        fallbackArtistVideos = fetched
                        await yt.fetchMissingVideoDates(for: fetched)
                    }
                }
            }
            return
        }
        if let cachedPage = yt.cachedArtistPage(name: artistName, browseId: browseId) {
            page = cachedPage
            isLoading = false
            if fallbackArtistVideos.isEmpty && !cachedPage.name.isEmpty {
                let targetName = cachedPage.name
                let targetID = cachedPage.browseId
                let seed = cachedPage.videos
                Task {
                    let fetched = await yt.fetchArtistAllVideos(artistName: targetName, browseId: targetID, seedVideos: seed, limit: 60)
                    if !fetched.isEmpty {
                        fallbackArtistVideos = fetched
                        await yt.fetchMissingVideoDates(for: fetched)
                    }
                }
            }
        } else {
            isLoading = true
        }
        loadError = nil
        defer { isLoading = false }
        if let cached = AnimatedArtworkService.cachedArtistAssetsSync(for: artistName) {
            if artistLogoURL == nil { artistLogoURL = cached.logoURL }
            if appleBannerURL == nil { appleBannerURL = cached.bannerURL }
            if animatedHeroURL == nil, userStore.animatedArtworkMode != .off, let v = cached.videoURL {
                animatedHeroURL = v
            }
        }
        Task {
            if let assets = await AnimatedArtworkService.shared.resolveArtistAssets(artist: artistName) {
                await MainActor.run {
                    if let logo = assets.logoURL { artistLogoURL = logo }
                    if let banner = assets.bannerURL { appleBannerURL = banner }
                    if heroVideoStore.customHeroURL(for: resolvedName) == nil,
                       userStore.animatedArtworkMode != .off,
                       let motionVideo = assets.videoURL {
                        animatedHeroURL = motionVideo
                    }
                }
            }
        }
        do {
            let loaded = try await yt.fetchArtist(name: artistName, browseId: browseId)
            page = loaded
            if !loaded.name.isEmpty {
                let targetName = loaded.name
                let targetID = loaded.browseId
                let seed = loaded.videos
                Task {
                    let fetched = await yt.fetchArtistAllVideos(artistName: targetName, browseId: targetID, seedVideos: seed, limit: 60)
                    if !fetched.isEmpty {
                        fallbackArtistVideos = fetched
                        await yt.fetchMissingVideoDates(for: fetched)
                    }
                }
            }
            // Keep ONLY manual custom video or the artist's real Apple Music header video.
            // Never overwrite or fall back to animated album covers on the artist profile.
            if let custom = heroVideoStore.customHeroURL(for: loaded.name) {
                animatedHeroURL = custom
            }
        } catch {
            if page == nil {
                loadError = error.localizedDescription
            }
        }
    }
}

// MARK: - YouTube Album / Single / EP Tracklist View (matches DetailView aesthetic)

struct YouTubeCollectionView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var userStore: UserStore
    @ObservedObject private var yt = YouTubeMusicService.shared
    @ObservedObject private var cal = NowPlayingCalibrator.shared

    let title: String
    let artist: String
    let subtitle: String
    let browseId: String
    let coverURL: URL?

    @State private var tracks: [PlayableTrack]
    @State private var isLoading: Bool
    @State private var loadError: String?

    init(
        title: String,
        artist: String,
        subtitle: String,
        browseId: String,
        coverURL: URL?,
        initialTracks: [PlayableTrack]? = nil
    ) {
        self.title = title
        self.artist = artist
        self.subtitle = subtitle
        self.browseId = browseId
        self.coverURL = coverURL
        let seed: [PlayableTrack]
        if let initialTracks, !initialTracks.isEmpty {
            seed = initialTracks
        } else if !browseId.isEmpty {
            seed = YouTubeMusicService.shared.cachedCollectionTracks(for: browseId) ?? []
        } else {
            seed = []
        }
        _tracks = State(initialValue: seed)
        _isLoading = State(initialValue: seed.isEmpty && !browseId.isEmpty)
    }
    @State private var trackForPlaylist: PlayableTrack?
    @ObservedObject private var heroTuning = SplitHeroTuning.shared
    @State private var animatedAlbumURL: URL?
    @State private var isTopEdgeActive = false
    @State private var showHeroCalibrator = false
    @State private var sampledAlbumColor: Color = .clear
    @State private var albumDescription: String? = nil
    @State private var albumGenre: String? = nil
    @State private var albumReleaseYear: String? = nil
    @State private var albumArtistName: String? = nil
    @State private var albumCopyright: String? = nil
    @State private var albumReleaseDateFull: String? = nil
    @State private var showAlbumDescriptionSheet = false
    @State private var albumVideos: [PlayableTrack] = []

    private var formattedReleaseDateLine: String? {
        if let raw = albumReleaseDateFull, raw.count >= 10 {
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.dateFormat = "yyyy-MM-dd"
            if let date = parser.date(from: String(raw.prefix(10))) {
                let out = DateFormatter()
                let lang = userStore.t("es", "en", "pt")
                out.locale = Locale(identifier: lang == "es" ? "es_ES" : (lang == "pt" ? "pt_BR" : "en_US"))
                out.dateStyle = .long
                out.timeStyle = .none
                return out.string(from: date)
            }
        }
        if let yr = albumReleaseYear, !yr.isEmpty { return yr }
        let parts = subtitle
            .replacingOccurrences(of: " • ", with: " · ")
            .components(separatedBy: " · ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return parts.first(where: { $0.range(of: #"^(?:19|20)\d{2}$"#, options: .regularExpression) != nil })
    }

    private var albumStatsLine: String? {
        let count = tracks.count
        guard count > 0 else { return nil }
        let songsPart = "\(count) " + userStore.t(
            count == 1 ? "canción" : "canciones",
            count == 1 ? "song" : "songs",
            count == 1 ? "música" : "músicas"
        )
        let totalSeconds = tracks.compactMap(\.duration).filter { $0 > 0 }.reduce(0, +)
        if totalSeconds >= 60 {
            let minutes = Int((Double(totalSeconds) / 60.0).rounded())
            let minutesPart = "\(minutes) " + userStore.t(
                minutes == 1 ? "minuto" : "minutos",
                minutes == 1 ? "minute" : "minutes",
                minutes == 1 ? "minuto" : "minutos"
            )
            return "\(songsPart), \(minutesPart)"
        }
        return songsPart
    }

    private var albumCopyrightLine: String? {
        if let c = albumCopyright?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty {
            return c
        }
        let year = albumReleaseYear ?? formattedReleaseDateLine.flatMap { line in
            line.range(of: #"(?:19|20)\d{2}"#, options: .regularExpression).map { String(line[$0]) }
        }
        if let year, !displayedArtist.isEmpty {
            return "℗ \(year) \(displayedArtist)"
        }
        if !displayedArtist.isEmpty {
            return "℗ \(displayedArtist)"
        }
        return nil
    }

    private var displayedArtist: String {
        if let a = albumArtistName?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty { return a }
        let direct = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if !direct.isEmpty { return direct }
        if let firstTrackArtist = tracks.first?.artist.trimmingCharacters(in: .whitespacesAndNewlines),
           !firstTrackArtist.isEmpty, firstTrackArtist != "YouTube Music" {
            return firstTrackArtist
        }
        // Fallback: extract artist name from subtitle like "Álbum · Ariana Grande · 2026"
        let parts = subtitle
            .replacingOccurrences(of: " • ", with: " · ")
            .components(separatedBy: " · ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let generic: Set<String> = ["álbum", "album", "single", "sencillo", "ep", "playlist"]
        if let extracted = parts.first(where: { p in
            !generic.contains(p.lowercased()) && p.range(of: #"^(?:19|20)\d{2}$"#, options: .regularExpression) == nil
        }) {
            return extracted
        }
        return ""
    }

    private var resolvedAlbumYear: String? {
        if let y = albumReleaseYear, !y.isEmpty { return y }
        if let range = subtitle.range(of: #"(?:19|20)\d{2}"#, options: .regularExpression) {
            return String(subtitle[range])
        }
        return nil
    }

    /// Detects singles / multi-version bundles (e.g. YouTube Music "petal · Single · 2026"
    /// containing live/a cappella/instrumental variants) so they never steal the studio album's
    /// animated artwork, matching Babydoll's handling of "petal, bundle".
    private var isSingleOrBundle: Bool {
        let sub = subtitle.lowercased()
        let tit = title.lowercased()
        if sub.contains("single") || sub.contains("sencillo") { return true }
        let titleHints = ["bundle", "live", "a cappella", "acapella", "instrumental", "demo", "remix", "sped up", "slowed"]
        if titleHints.contains(where: { tit.contains($0) }) { return true }
        if !tracks.isEmpty && tracks.count <= 6 {
            let trackHints = ["a cappella", "acapella", "instrumental", "live version", "(live", "(demo", "remix", "sped up", "slowed"]
            let variantCount = tracks.filter { t in
                let lt = t.title.lowercased()
                return trackHints.contains(where: { lt.contains($0) })
            }.count
            if variantCount >= 1 { return true }
        }
        return false
    }

    private var activeAnimatedAlbumURL: URL? {
        guard userStore.animatedArtworkMode != .off, !isSingleOrBundle else { return nil }
        if let animatedAlbumURL { return animatedAlbumURL }
        return AnimatedArtworkService.cachedTallURLSync(
            artist: artist,
            album: title,
            coverHint: coverURL?.absoluteString
        )
    }

    var body: some View {
        let heroVideoURL = activeAnimatedAlbumURL
        let hasAnimatedHero = heroVideoURL != nil || userStore.animatedArtworkMode == .forceExpanded

        ZStack(alignment: .top) {
            Group {
                if hasAnimatedHero {
                    ArtistSolidBottomBackground(
                        imageURL: coverURL,
                        videoURL: heroVideoURL
                    )
                    .id("yt_bg_\(browseId)_\(heroVideoURL?.absoluteString ?? coverURL?.absoluteString ?? "")")
                } else {
                    DynamicAmbientBackground(
                        url: coverURL,
                        isAnimating: true,
                        tuning: cal.albumAnimated
                    )
                }
            }
            .overlay(
                Color.black.opacity(hasAnimatedHero ? heroTuning.ambientDim : 0.0)
                    .allowsHitTesting(false)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 20) {
                    if hasAnimatedHero {
                        ZStack(alignment: .bottom) {
                            InlineArtistHeroArtwork(
                                imageURL: coverURL,
                                animatedVideoURL: heroVideoURL,
                                height: CGFloat(heroTuning.heroHeight)
                            )
                            .id("yt_hero_\(browseId)_\(heroVideoURL?.absoluteString ?? coverURL?.absoluteString ?? "")")
                            .overlay(alignment: .top) {
                                // Smooth rise using the EXACT sampled album background color (never black!)
                                if heroTuning.scrimOpacity > 0.005 {
                                    let scrimH = CGFloat(heroTuning.heroHeight + heroTuning.reflectionHeight)
                                    let startLoc = max(0.0, min(0.88, heroTuning.scrimStartRatio))
                                    let solidLoc = min(0.96, startLoc + 0.24)
                                    LinearGradient(
                                        stops: [
                                            .init(color: .clear, location: startLoc),
                                            .init(color: sampledAlbumColor.opacity(heroTuning.scrimOpacity), location: solidLoc),
                                            .init(color: .clear, location: 1.0)
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                    .frame(height: scrimH)
                                    .allowsHitTesting(false)
                                }
                            }
                            VStack(spacing: 4) {
                                Text(title)
                                    .font(.system(size: 23, weight: .bold))
                                    .foregroundStyle(.white)
                                    .shadow(color: .black.opacity(heroTuning.textShadowOpacity), radius: CGFloat(heroTuning.textShadowRadius), x: 0, y: 2)
                                    .blendMode(.plusLighter)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 20)

                                if !displayedArtist.isEmpty {
                                    NavigationLink {
                                        YouTubeArtistView(
                                            artistName: displayedArtist,
                                            browseId: nil,
                                            fallbackAvatarURL: coverURL
                                        )
                                    } label: {
                                        Text(displayedArtist)
                                            .font(.system(size: 20, weight: .regular))
                                            .foregroundStyle(.white)
                                            .shadow(color: .black.opacity(heroTuning.textShadowOpacity * 0.85), radius: CGFloat(heroTuning.textShadowRadius * 0.75), x: 0, y: 1)
                                            .blendMode(.plusLighter)
                                    }
                                    .buttonStyle(.plain)
                                }

                                if albumGenre != nil || resolvedAlbumYear != nil {
                                    AlbumMetadataLineView(
                                        genre: albumGenre,
                                        year: resolvedAlbumYear,
                                        qualityLabel: "AAC",
                                        qualityIcon: "waveform"
                                    )
                                    .shadow(color: .black.opacity(heroTuning.textShadowOpacity * 0.75), radius: CGFloat(heroTuning.textShadowRadius * 0.6), x: 0, y: 1)
                                    .padding(.top, 2)
                                } else if !subtitle.isEmpty {
                                    AlbumMetadataLineView(
                                        genre: subtitle,
                                        year: nil,
                                        qualityLabel: "AAC",
                                        qualityIcon: "waveform"
                                    )
                                    .shadow(color: .black.opacity(heroTuning.textShadowOpacity * 0.75), radius: CGFloat(heroTuning.textShadowRadius * 0.6), x: 0, y: 1)
                                    .padding(.top, 2)
                                }
                            }
                            .padding(.bottom, 8)
                            .offset(y: CGFloat(heroTuning.textOffsetY) + 20)
                        }
                    }

                VStack(spacing: 14) {
                    if !hasAnimatedHero {
                    CachedCoverImage(url: coverURL, cornerRadius: 10)
                        .frame(width: 248, height: 248)
                        .shadow(color: .black.opacity(0.36), radius: 24, x: 0, y: 12)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .circular)
                                .strokeBorder(.white.opacity(0.10), lineWidth: 0.6)
                        )

                    VStack(spacing: 4) {
                        Text(title)
                            .font(.system(size: 23, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.26), radius: 10, x: 0, y: 2)
                            .blendMode(.plusLighter)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 20)

                        if !displayedArtist.isEmpty {
                            NavigationLink {
                                YouTubeArtistView(
                                    artistName: displayedArtist,
                                    browseId: nil,
                                    fallbackAvatarURL: coverURL
                                )
                            } label: {
                                Text(displayedArtist)
                                    .font(.system(size: 18, weight: .medium))
                                    .foregroundStyle(.white)
                                    .shadow(color: .black.opacity(0.20), radius: 8, x: 0, y: 1)
                                    .blendMode(.plusLighter)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 24)
                            }
                            .buttonStyle(.plain)
                        }

                        if albumGenre != nil || resolvedAlbumYear != nil {
                            AlbumMetadataLineView(
                                genre: albumGenre,
                                year: resolvedAlbumYear,
                                qualityLabel: "AAC",
                                qualityIcon: "waveform"
                            )
                            .padding(.top, 2)
                        } else if !subtitle.isEmpty {
                            AlbumMetadataLineView(
                                genre: subtitle,
                                year: nil,
                                qualityLabel: "AAC",
                                qualityIcon: "waveform"
                            )
                            .padding(.top, 2)
                        }
                    }
                    }

                    if !tracks.isEmpty {
                        let albumItem = YouTubeCollectionItem(
                            id: browseId,
                            title: title,
                            subtitle: subtitle,
                            browseId: browseId,
                            coverURL: coverURL,
                            artist: artist.isEmpty ? nil : artist
                        )
                        let isFavAlbum = yt.isFavoriteAlbum(browseId: browseId)

                        HStack(spacing: 14) {
                            VibrantIconCircleButton(
                                systemName: "shuffle",
                                iconSize: 17,
                                accessibilityLabel: userStore.t("Aleatorio", "Shuffle", "Aleatório")
                            ) {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                yt.recordRecentAlbum(albumItem)
                                player.playShuffled(list: tracks, applyShuffleFilter: false, source: title)
                            }

                            VibrantPlayPillButton(
                                title: userStore.t("Reproducir", "Play", "Reproduzir")
                            ) {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                yt.recordRecentAlbum(albumItem)
                                if let first = tracks.first {
                                    yt.recordRecentTrack(first)
                                    player.play(track: first, in: tracks, source: title)
                                }
                            }

                            VibrantIconCircleButton(
                                systemName: isFavAlbum ? "star.fill" : "star",
                                iconSize: 17,
                                tint: .white,
                                accessibilityLabel: isFavAlbum
                                    ? userStore.t("Quitar de álbumes favoritos", "Remove Favorite Album", "Remover álbum favorito")
                                    : userStore.t("Agregar a álbumes favoritos", "Favorite Album", "Favoritar álbum")
                            ) {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                yt.toggleFavoriteAlbum(albumItem)
                            }
                        }
                        .padding(.top, 4)
                        .offset(y: hasAnimatedHero ? CGFloat(heroTuning.buttonsOffsetY) : 0)
                    }
                }
                .padding(.top, hasAnimatedHero ? 20 : 18)

                if let desc = albumDescription, !desc.isEmpty {
                    AlbumDescriptionPreviewView(
                        text: desc,
                        moreLabel: userStore.t("MÁS", "MORE", "MAIS"),
                        topPadding: hasAnimatedHero ? 2 : 10,
                        offsetY: hasAnimatedHero ? CGFloat(heroTuning.buttonsOffsetY) + 8 : 0
                    ) {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        showAlbumDescriptionSheet = true
                    }
                    // Padding y no offset: sube también la línea y las canciones
                    .padding(.top, hasAnimatedHero ? -16 : -8)
                } else {
                    Divider()
                        .overlay(Color.white.opacity(0.14))
                        .blendMode(.plusLighter)
                        .padding(.horizontal, 20)
                        .padding(.top, hasAnimatedHero ? -6 : 4)
                        .padding(.bottom, -12)
                        .offset(y: hasAnimatedHero ? CGFloat(heroTuning.buttonsOffsetY) + 8 : 0)
                }

                if isLoading && tracks.isEmpty {
                    ProgressView()
                        .controlSize(.large)
                        .padding(.vertical, 40)
                } else if tracks.isEmpty {
                    ContentUnavailableView {
                        Label(
                            userStore.t("No disponible", "Unavailable", "Indisponível"),
                            systemImage: "exclamationmark.triangle"
                        )
                    } description: {
                        Text(loadError ?? userStore.t(
                            "No se pudieron cargar las canciones.",
                            "Could not load tracks.",
                            "Não foi possível carregar as músicas."
                        ))
                    } actions: {
                        Button(userStore.t("Reintentar", "Retry", "Tentar novamente")) {
                            Task { await load() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.white.opacity(0.22))
                    }
                    .padding(.vertical, 24)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(tracks.enumerated()), id: \.offset) { idx, track in
                            TrackRowView(
                                track: track,
                                indexNumber: idx + 1,
                                showArtwork: false,
                                useVibrancy: true,
                                onAddToPlaylist: { trackForPlaylist = track },
                                onTap: {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    yt.recordRecentTrack(track)
                                    player.play(track: track, in: tracks, source: title)
                                }
                            )
                            .padding(.horizontal, 18)
                            .padding(.vertical, 4)
                            if idx < tracks.count - 1 {
                                Divider()
                                    .overlay(Color.white.opacity(0.14))
                                    .blendMode(.plusLighter)
                                    .padding(.leading, 56)
                                    .padding(.trailing, 18)
                            }
                        }
                    }
                    .padding(.top, hasAnimatedHero ? -10 : 4)
                }

                if !tracks.isEmpty && (formattedReleaseDateLine != nil || albumStatsLine != nil || albumCopyrightLine != nil) {
                    VStack(alignment: .leading, spacing: 3) {
                        if let dateLine = formattedReleaseDateLine {
                            Text(dateLine)
                        }
                        if let statsLine = albumStatsLine {
                            Text(statsLine)
                        }
                        if let copyLine = albumCopyrightLine {
                            Text(copyLine)
                                .padding(.top, 2)
                        }
                    }
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.50))
                    .vibrantSecondary(.plusLighter)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.top, 14)
                }

                if !albumVideos.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(userStore.t("Videos musicales", "Music Videos", "Videoclipes"))
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.white.opacity(0.95))
                            .blendMode(.plusLighter)
                            .padding(.horizontal, 18)

                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 14) {
                                ForEach(albumVideos) { video in
                                    Button {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        yt.recordRecentTrack(video)
                                        player.play(track: video, in: albumVideos, source: title)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 7) {
                                            CachedCoverImage(url: video.coverURL ?? video.thumbURL, cornerRadius: 8)
                                                .frame(width: 268, height: 151)
                                                .clipped()
                                            VStack(alignment: .leading, spacing: 2) {
                                                HStack(spacing: 4) {
                                                    Text(video.title)
                                                        .font(.system(size: 13.5, weight: .semibold))
                                                        .foregroundStyle(.white.opacity(0.92))
                                                        .blendMode(.plusLighter)
                                                        .lineLimit(1)
                                                    if video.isExplicit == true {
                                                        ExplicitBadge(useVibrancy: true)
                                                    }
                                                }
                                                Text(video.artist)
                                                    .font(.system(size: 12))
                                                    .foregroundStyle(.white.opacity(0.58))
                                                    .vibrantSecondary(.plusLighter)
                                                    .lineLimit(1)
                                            }
                                        }
                                        .frame(width: 268, alignment: .leading)
                                    }
                                    .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))
                                    .contextMenu {
                                        Button {
                                            yt.toggleSavedVideo(video)
                                        } label: {
                                            Label(
                                                yt.isSavedVideo(video.id)
                                                    ? userStore.t("Quitar de videos guardados", "Remove from Saved Videos", "Remover dos vídeos salvos")
                                                    : userStore.t("Guardar video", "Save Video", "Salvar vídeo"),
                                                systemImage: yt.isSavedVideo(video.id) ? "bookmark.fill" : "bookmark"
                                            )
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 18)
                        }
                    }
                    .padding(.top, 20)
                }
            }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 40)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(edges: hasAnimatedHero ? .top : [])
            .onPreferenceChange(ArtistHeroScrollUpKey.self) { scrollUp in
                let shouldShow = scrollUp > 12.0
                if shouldShow != isTopEdgeActive {
                    isTopEdgeActive = shouldShow
                }
            }
            .artistTopScrollEdge(active: !hasAnimatedHero || isTopEdgeActive)

            if SplitHeroTuning.isCalibratorUIEnabled && hasAnimatedHero {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            showHeroCalibrator = true
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .background(Color.black.opacity(0.45), in: Circle())
                                .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.7))
                        }
                        .padding(.trailing, 18)
                        .padding(.bottom, 92)
                        .accessibilityLabel("Ajustar portada animada")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .environment(\.colorScheme, .dark)
        .trackDockScroll()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !browseId.isEmpty, let url = BabydollDeepLink.album(browseId: browseId, title: title, artist: artist) {
                    ShareLink(item: url, message: Text(artist.isEmpty ? title : "\(title) — \(artist)")) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .offset(y: -1)
                    }
                    .accessibilityLabel(userStore.t("Compartir", "Share", "Compartilhar"))
                } else {
                    ShareLink(item: artist.isEmpty ? title : "\(title) — \(artist)") {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .offset(y: -1)
                    }
                    .accessibilityLabel(userStore.t("Compartir", "Share", "Compartilhar"))
                }

                Menu {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        let item = YouTubeCollectionItem(
                            id: browseId,
                            title: title,
                            subtitle: subtitle,
                            browseId: browseId,
                            coverURL: coverURL,
                            artist: artist.isEmpty ? nil : artist
                        )
                        yt.toggleFavoriteAlbum(item)
                    } label: {
                        Label(
                            yt.isFavoriteAlbum(browseId: browseId)
                                ? userStore.t("Quitar de álbumes favoritos", "Remove Favorite Album", "Remover álbum favorito")
                                : userStore.t("Agregar a álbumes favoritos", "Favorite Album", "Favoritar álbum"),
                            systemImage: yt.isFavoriteAlbum(browseId: browseId) ? "star.fill" : "star"
                        )
                    }

                    if let first = tracks.first {
                        Button {
                            player.playShuffled(list: tracks, applyShuffleFilter: false, source: title)
                        } label: {
                            Label(userStore.t("Reproducir en aleatorio", "Shuffle Play", "Reproduzir aleatoriamente"), systemImage: "shuffle")
                        }

                        Button {
                            player.appendToQueue(first)
                        } label: {
                            Label(userStore.t("Agregar a la cola", "Add to Queue", "Adicionar à fila"), systemImage: "text.append")
                        }

                        Button {
                            trackForPlaylist = first
                        } label: {
                            Label(userStore.t("Agregar a playlist...", "Add to Playlist...", "Adicionar à playlist..."), systemImage: "music.note.list")
                        }
                    }

                    if SplitHeroTuning.isCalibratorUIEnabled {
                        Button {
                            showHeroCalibrator = true
                        } label: {
                            Label("Ajustar portada animada", systemImage: "slider.horizontal.3")
                        }
                    }

                    if !tracks.isEmpty {
                        Button {
                            YouTubeDirectDownloader.shared.downloadAndShareAlbum(tracks: tracks, albumTitle: title)
                        } label: {
                            Label(userStore.t("Descargar álbum", "Download Album", "Baixar álbum"), systemImage: "arrow.down.circle")
                        }
                    }

                    if !browseId.isEmpty, let url = BabydollDeepLink.album(browseId: browseId, title: title, artist: artist) {
                        ShareLink(item: url, message: Text(artist.isEmpty ? title : "\(title) — \(artist)")) {
                            Label(userStore.t("Compartir", "Share", "Compartilhar"), systemImage: "square.and.arrow.up")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .tint(.white)
                .accessibilityLabel(userStore.t("Opciones del álbum", "Album Options", "Opções do álbum"))
            }
        }
        .sheet(isPresented: $showHeroCalibrator) {
            SplitHeroCalibratorSheet()
        }
        .sheet(item: $trackForPlaylist) { track in
            PlaylistPickerSheet(track: track)
        }
        .sheet(isPresented: $showAlbumDescriptionSheet) {
            if let desc = albumDescription {
                AlbumDescriptionSheet(
                    title: title,
                    artist: displayedArtist,
                    descriptionText: desc,
                    accentColor: sampledAlbumColor
                )
            }
        }
        .task(id: "\(browseId)|\(userStore.t("es", "en", "pt"))") {
            guard !browseId.isEmpty, !title.isEmpty else {
                albumDescription = nil
                albumGenre = nil
                albumReleaseYear = nil
                albumArtistName = nil
                albumCopyright = nil
                albumReleaseDateFull = nil
                return
            }
            let meta = await AnimatedArtworkService.shared.fetchAlbumMetadata(
                artist: artist,
                album: title,
                languageCode: userStore.t("es", "en", "pt")
            )
            albumGenre = meta?.genre
            albumReleaseYear = meta?.releaseYear
            albumArtistName = meta?.artistName
            albumCopyright = meta?.copyright
            albumReleaseDateFull = meta?.releaseDateFull
            albumDescription = isSingleOrBundle ? nil : meta?.description
        }
        .task {
            await load()
        }
    }

    private func load() async {
        if let coverURL {
            Task {
                if let img = await ImageCache.shared.loadFirstAvailable(urls: [coverURL]),
                   let sampled = ArtistInfoSheet.sampleBottomColor(from: img) {
                    sampledAlbumColor = sampled
                }
            }
        }
        // Single-track / Recents mode reuses the exact album view chrome & sampled color without fetching a browseId
        guard !browseId.isEmpty else {
            isLoading = false
            loadError = nil
            return
        }
        let albumItem = YouTubeCollectionItem(
            id: browseId,
            title: title,
            subtitle: subtitle,
            browseId: browseId,
            coverURL: coverURL,
            artist: artist.isEmpty ? nil : artist
        )
        yt.recordRecentAlbum(albumItem)
        if tracks.isEmpty {
            isLoading = true
        }
        loadError = nil
        defer { isLoading = false }
        do {
            let fetched = try await yt.fetchCollectionTracks(
                browseId: browseId,
                fallbackTitle: title,
                fallbackArtist: artist,
                fallbackCover: coverURL
            )
            if !fetched.isEmpty {
                tracks = fetched
            } else if tracks.isEmpty {
                loadError = nil
            }
        } catch {
            if tracks.isEmpty {
                loadError = error.localizedDescription
            }
        }
        // Fetch videos strictly matching this album's artist & track titles (independent of animated artwork or single/EP status)
        if !displayedArtist.isEmpty && albumVideos.isEmpty {
            let titles = tracks.map(\.title)
            // El año filtra videos de otras eras. Los metadatos cargan en otra tarea y pueden
            // no haber llegado todavía, así que se usa el de YouTube Music o se espera por ellos.
            var yr = subtitle.range(of: #"(?:19|20)\d{2}"#, options: .regularExpression).map { String(subtitle[$0]) }
                ?? albumReleaseYear
            if yr == nil {
                yr = await AnimatedArtworkService.shared.fetchAlbumMetadata(
                    artist: artist,
                    album: title,
                    languageCode: userStore.t("es", "en", "pt")
                )?.releaseYear
            }
            albumVideos = await yt.fetchAlbumVideos(artist: displayedArtist, albumTitle: title, trackTitles: titles, albumYear: yr, browseId: browseId, limit: 8)
        }
        // Wait until tracks are known so Single/Bundle releases never steal the studio album's animated cover
        guard userStore.animatedArtworkMode != .off, !artist.isEmpty, !isSingleOrBundle else {
            animatedAlbumURL = nil
            return
        }
        if let resolved = await AnimatedArtworkService.shared.resolveTallURL(
            artist: artist,
            album: title,
            coverHint: coverURL?.absoluteString
        ) {
            withAnimation(.easeInOut(duration: 0.35)) {
                animatedAlbumURL = resolved
            }
            if !tracks.isEmpty {
                await AnimatedArtworkService.shared.registerTracks(tracks.map(\.id), url: resolved, album: title)
            }
        }
    }
}

/// 2-column Music Videos grid opened from an artist's "Videos musicales >" header (matches Apple Music).
struct YouTubeArtistVideosGridView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var userStore: UserStore
    @ObservedObject private var yt = YouTubeMusicService.shared

    let title: String
    let artistName: String
    var artistBrowseId: String? = nil
    let videos: [PlayableTrack]

    @State private var allVideos: [PlayableTrack] = []
    @State private var isLoadingMore = false

    private var displayedVideos: [PlayableTrack] {
        yt.sortVideosByDate(allVideos.isEmpty ? videos : allVideos)
    }

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                ForEach(displayedVideos) { video in
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        yt.recordRecentTrack(video)
                        player.play(track: video, in: displayedVideos, artistOnly: artistName)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            CachedCoverImage(url: video.coverURL ?? video.thumbURL, cornerRadius: 6)
                                .aspectRatio(16.0 / 9.0, contentMode: .fill)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .circular))
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Text(video.title)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if video.isExplicit == true {
                                        ExplicitBadge(useVibrancy: false)
                                    }
                                }
                                Text(yt.formattedVideoDate(for: video) ?? video.artist)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))
                    .contextMenu {
                        Button {
                            yt.toggleSavedVideo(video)
                        } label: {
                            Label(
                                yt.isSavedVideo(video.id)
                                    ? userStore.t("Quitar de videos guardados", "Remove from Saved Videos", "Remover dos vídeos salvos")
                                    : userStore.t("Guardar video", "Save Video", "Salvar vídeo"),
                                systemImage: yt.isSavedVideo(video.id) ? "bookmark.fill" : "bookmark"
                            )
                        }
                        Button {
                            YouTubeDirectDownloader.shared.downloadAndShare(track: video)
                        } label: {
                            Label(userStore.t("Descargar video", "Download Video", "Baixar vídeo"), systemImage: "arrow.down.circle")
                        }
                        let isVideoHidden = userStore.isTrackIDNotRecommended(video.id)
                        Button {
                            userStore.toggleNotRecommendedTrack(video)
                        } label: {
                            Label(
                                isVideoHidden
                                    ? userStore.t("Volver a recomendar", "Recommend Again", "Recomendar novamente")
                                    : userStore.t("No recomendar este video", "Suggest Less Like This Video", "Sugerir menos este vídeo"),
                                systemImage: isVideoHidden ? "hand.thumbsdown.fill" : "hand.thumbsdown"
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 120)
        }
        .trackDockScroll()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if allVideos.isEmpty {
                allVideos = videos
            }
            await yt.fetchMissingVideoDates(for: videos)
            guard !artistName.isEmpty, !isLoadingMore else { return }
            isLoadingMore = true
            defer { isLoadingMore = false }
            let fetched = await yt.fetchArtistAllVideos(artistName: artistName, browseId: artistBrowseId, seedVideos: videos, limit: 60)
            if !fetched.isEmpty {
                allVideos = fetched
                await yt.fetchMissingVideoDates(for: fetched)
            }
        }
    }
}

private struct AlbumDescriptionPreviewView: View {
    let text: String
    let moreLabel: String
    let topPadding: CGFloat
    let offsetY: CGFloat
    let onTapMore: () -> Void

    @State private var isTruncated = false
    @State private var limitedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    private func updateTruncation() {
        guard limitedHeight > 0, fullHeight > 0 else { return }
        isTruncated = fullHeight > limitedHeight + 1.5
    }

    var body: some View {
        VStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                Text(text)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.38))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        GeometryReader { geo in
                            Color.clear
                                .onAppear {
                                    limitedHeight = geo.size.height
                                    updateTruncation()
                                }
                                .onChange(of: geo.size.height) { _, h in
                                    limitedHeight = h
                                    updateTruncation()
                                }
                        }
                    )
                    .background(
                        Text(text)
                            .font(.system(size: 14, weight: .medium))
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .hidden()
                            .background(
                                GeometryReader { geo in
                                    Color.clear
                                        .onAppear {
                                            fullHeight = geo.size.height
                                            updateTruncation()
                                        }
                                        .onChange(of: geo.size.height) { _, h in
                                            fullHeight = h
                                            updateTruncation()
                                        }
                                }
                            )
                    )
                    .mask(
                        Group {
                            if isTruncated {
                                VStack(spacing: 0) {
                                    Color.black
                                    LinearGradient(
                                        stops: [
                                            .init(color: .black, location: 0.0),
                                            .init(color: .black, location: 0.84),
                                            .init(color: .clear, location: 0.90),
                                            .init(color: .clear, location: 1.0)
                                        ],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                }
                            } else {
                                Color.black
                            }
                        }
                    )
                    .vibrantSecondary(.plusLighter)

                if isTruncated {
                    Text(moreLabel)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.leading, 6)
                }
            }

            Divider()
                .overlay(Color.white.opacity(0.14))
                .blendMode(.plusLighter)
        }
        .padding(.horizontal, 20)
        .padding(.top, topPadding)
        .padding(.bottom, -12)
        .offset(y: offsetY)
        .contentShape(Rectangle())
        .onTapGesture {
            guard isTruncated else { return }
            onTapMore()
        }
    }
}

struct AlbumMetadataLineView: View {
    let genre: String?
    let year: String?
    let qualityLabel: String?
    let qualityIcon: String?

    var body: some View {
        HStack(spacing: 5) {
            if let genre, !genre.isEmpty {
                Text(genre)
            }
            if let year, !year.isEmpty {
                if genre?.isEmpty == false {
                    Text("·")
                }
                Text(year)
            }
            if let qualityLabel, !qualityLabel.isEmpty {
                if (genre?.isEmpty == false) || (year?.isEmpty == false) {
                    Text("·")
                }
                HStack(spacing: 3) {
                    if let qualityIcon, !qualityIcon.isEmpty {
                        Image(systemName: qualityIcon)
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    Text(qualityLabel)
                }
            }
        }
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(.white.opacity(0.6))
        // Una sola capa: vibrantSecondary dibuja una copia detrás y aquí se veía doble.
        .blendMode(.plusLighter)
        .lineLimit(1)
        .minimumScaleFactor(0.82)
        .padding(.horizontal, 18)
    }

    static func detectAudioQualityLabel(for track: PlayableTrack) async -> String? {
        if track.code == "yt" {
            return "AAC"
        }
        if let local = AudioCache.shared.localURL(for: track.id) {
            return label(fromExtension: local.pathExtension)
        }
        guard let url = track.streamURL else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.httpMethod = "HEAD"
        if let (_, resp) = try? await URLSession.shared.data(for: req),
           let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
            let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            if ct.contains("flac") || ct.contains("wav") || ct.contains("alac") { return "Lossless" }
            if ct.contains("mp4") || ct.contains("aac") || ct.contains("m4a") { return "AAC" }
            if ct.contains("mpeg") || ct.contains("mp3") { return "MP3" }
            if let ext = resp.suggestedFilename.flatMap({ URL(string: $0)?.pathExtension }), !ext.isEmpty {
                return label(fromExtension: ext)
            }
        }
        return nil
    }

    private static func label(fromExtension ext: String) -> String? {
        switch ext.lowercased() {
        case "flac", "wav": return "Lossless"
        case "m4a", "aac":  return "AAC"
        case "mp3":         return "MP3"
        default:            return nil
        }
    }
}

struct AlbumDescriptionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let artist: String
    let descriptionText: String
    var accentColor: Color = .clear

    private var paragraphs: [String] {
        descriptionText
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ZStack {
                Color(red: 0.09, green: 0.09, blue: 0.11)
                if accentColor != .clear {
                    accentColor.opacity(0.35)
                }
            }
            .ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(.white)
                        if !artist.isEmpty {
                            Text(artist)
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(.white.opacity(0.55))
                                .vibrantSecondary(.plusLighter)
                        }
                    }
                    .padding(.top, 56)

                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, para in
                            Text(para)
                                .font(.system(size: 16))
                                .lineSpacing(4)
                                .foregroundStyle(.white.opacity(0.68))
                                .vibrantSecondary(.plusLighter)
                        }
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 36)
            }

            GlassCloseButton {
                dismiss()
            }
            .padding(.top, 16)
            .padding(.leading, 18)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Shared Helpers

private struct GlassCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        #if compiler(>=6.2)
        .modifier(NativeGlassCircleModifier())
        #else
        .background(.ultraThinMaterial, in: Circle())
        .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.6))
        #endif
        .accessibilityLabel("Cerrar")
    }
}

#if compiler(>=6.2)
private struct NativeGlassCircleModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.6))
        }
    }
}
#endif

private func artistHorizontalShelf(_ artists: [YouTubeArtistRef], useVibrancy: Bool = false) -> some View {
    ScrollView(.horizontal, showsIndicators: false) {
        LazyHStack(alignment: .top, spacing: 14) {
            ForEach(artists) { artist in
                NavigationLink {
                    YouTubeArtistView(
                        artistName: artist.name,
                        browseId: artist.browseId,
                        fallbackAvatarURL: artist.avatarURL
                    )
                } label: {
                    VStack(spacing: 7) {
                        ArtistAvatarImage(artistName: artist.name, fallbackURL: artist.avatarURL, cornerRadius: 46)
                            .frame(width: 92, height: 92)
                            .clipShape(Circle())
                            .overlay(
                                Circle()
                                    .strokeBorder(.white.opacity(0.10), lineWidth: 0.6)
                            )
                            .shadow(color: .black.opacity(0.22), radius: 8, x: 0, y: 4)
                        if useVibrancy {
                            Text(artist.name)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.92))
                                .blendMode(.plusLighter)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                        } else {
                            Text(artist.name)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                        }
                    }
                    .frame(width: 96)
                }
                .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.95))
            }
        }
        .padding(.horizontal, 18)
    }
}

private struct YouTubeTrackRow: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var userStore: UserStore
    @ObservedObject private var yt = YouTubeMusicService.shared

    let track: PlayableTrack
    let isCurrent: Bool
    var useNeutralFavoriteStar: Bool = false
    var onOpenArtist: ((YouTubeArtistRef) -> Void)? = nil
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                // Tight reserved fixed-width gutter on the far left matching Apple Music
                Image(systemName: "star.fill")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(
                        useNeutralFavoriteStar
                            ? Color.white.opacity(userStore.isFavorite(track.id) ? 0.60 : 0.0)
                            : Color(red: 1.0, green: 0.84, blue: 0.04).opacity(userStore.isFavorite(track.id) ? 1.0 : 0.0)
                    )
                    .blendMode(useNeutralFavoriteStar ? .plusLighter : .normal)
                    .frame(width: 12, alignment: .center)

                CachedCoverImage(url: track.thumbURL ?? track.coverURL, cornerRadius: 6)
                    .frame(width: 48, height: 48)
                    .clipped()
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(track.title)
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(.white.opacity(0.92))
                        .blendMode(.plusLighter)
                        .lineLimit(1)
                    if track.isExplicit == true {
                        ExplicitBadge(useVibrancy: true)
                    }
                }
                Text(track.artist)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.55))
                    .vibrantSecondary(.plusLighter)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            // Animated waveform EQ bars next to ellipsis when playing (never red text!)
            if isCurrent {
                AnimatedEQBars(isPlaying: player.isPlaying, tint: .white.opacity(0.68))
                    .blendMode(.plusLighter)
                    .frame(height: 14)
            }

            if !track.formattedDuration.isEmpty {
                Text(track.formattedDuration)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
                    .vibrantSecondary(.plusLighter)
            }

            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white.opacity(0.62))
                .vibrantSecondary(.plusLighter)
                .frame(width: 34, height: 34)
                .overlay {
                    Menu {
                        Button {
                            let ref = YouTubeArtistRef(
                                id: "row_art_\(track.artist.lowercased())",
                                name: track.artist,
                                browseId: yt.cachedArtistBrowseId(for: track),
                                avatarURL: track.coverURL
                            )
                            if let onOpenArtist {
                                onOpenArtist(ref)
                            } else {
                                AppNavigationRouter.shared.pendingYTArtist = ref
                            }
                        } label: {
                            Label(userStore.t("Ver artista", "View Artist", "Ver artista"), systemImage: "person.circle")
                        }
                        Button {
                            userStore.toggleFavorite(track.id)
                        } label: {
                            Label(
                                userStore.isFavorite(track.id)
                                    ? userStore.t("Quitar de favoritas", "Remove Favorite", "Remover favorita")
                                    : userStore.t("Agregar a favoritas", "Favorite", "Favoritar"),
                                systemImage: userStore.isFavorite(track.id) ? "star.slash" : "star"
                            )
                        }
                        Button {
                            player.playNextInQueue(track)
                        } label: {
                            Label(userStore.t("Reproducir siguiente", "Play Next", "Reproduzir a seguir"), systemImage: "text.insert")
                        }
                        Button {
                            player.appendToQueue(track)
                        } label: {
                            Label(userStore.t("Agregar a la cola", "Add to Queue", "Adicionar à fila"), systemImage: "text.append")
                        }
                        if track.code == "yt" {
                            Button {
                                YouTubeDirectDownloader.shared.downloadAndShare(track: track)
                            } label: {
                                Label(
                                    track.isMusicVideo
                                        ? userStore.t("Descargar video", "Download Video", "Baixar vídeo")
                                        : userStore.t("Descargar", "Download", "Baixar"),
                                    systemImage: "arrow.down.circle"
                                )
                            }
                        }
                        if let shareURL = track.shareableURL {
                            ShareLink(item: shareURL, message: Text("\(track.title) — \(track.artist)")) {
                                Label(userStore.t("Compartir", "Share", "Compartilhar"), systemImage: "square.and.arrow.up")
                            }
                        }
                    } label: {
                        Color.clear
                            .frame(width: 34, height: 34)
                            .contentShape(Rectangle())
                    }
                    .menuOrder(.fixed)
                    .tint(.primary)
                }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
    }
}

// MARK: - YouTube Music Artists Tab

struct YouTubeArtistsTabView: View {
    @EnvironmentObject private var userStore: UserStore
    @ObservedObject private var yt = YouTubeMusicService.shared

    var onOpenSettings: () -> Void = {}
    var embedded: Bool = false

    @State private var query = ""
    @State private var searchResults: [YouTubeArtistRef] = []
    @State private var isSearching = false
    @State private var searchTask: Task<Void, Never>?

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Combines followed artists + unique artists discovered from recent tracks & home shelves (never generic labels)
    private static func splitIndividualArtists(_ raw: String) -> [String] {
        let separators = [
            " y ", " & ", ", ", " and ", " e ",
            " feat. ", " feat ", " ft. ", " ft ",
            " x ", " × ", " / "
        ]
        var parts = [raw]
        for sep in separators {
            parts = parts.flatMap { chunk in
                chunk.components(separatedBy: sep)
            }
        }
        let cleaned = parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 }
        return cleaned.isEmpty ? [raw.trimmingCharacters(in: .whitespacesAndNewlines)] : cleaned
    }

    private var suggestedArtists: [YouTubeArtistRef] {
        var seen = Set<String>()
        var list: [YouTubeArtistRef] = []
        for a in yt.followedArtists {
            let key = a.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !key.isEmpty && seen.insert(key).inserted {
                list.append(a)
            }
        }
        let blocked: Set<String> = [
            "youtube music", "canción", "cancion", "song", "video",
            "varios artistas", "various artists", "disney"
        ]
        let allTracks = yt.recentTracks + yt.homeShelves.flatMap { $0.tracks }
        for track in allTracks {
            let individuals = Self.splitIndividualArtists(track.artist)
            let isSingle = individuals.count == 1
            for name in individuals {
                let key = name.lowercased()
                guard !key.isEmpty,
                      !blocked.contains(key),
                      seen.insert(key).inserted else { continue }
                list.append(
                    YouTubeArtistRef(
                        id: "sug_\(key)",
                        name: name,
                        browseId: isSingle ? yt.cachedArtistBrowseId(for: track) : nil,
                        avatarURL: track.coverURL ?? track.thumbURL
                    )
                )
                if list.count >= 24 { return list }
            }
        }
        return list
    }

    var body: some View {
        if embedded {
            artistsList
                .navigationTitle(userStore.t("Artistas", "Artists", "Artistas"))
                .navigationBarTitleDisplayMode(.large)
                .searchable(
                    text: $query,
                    placement: .navigationBarDrawer(displayMode: .automatic),
                    prompt: userStore.t("Buscar artistas...", "Search artists...", "Buscar artistas...")
                )
        } else {
            NavigationStack {
                artistsList
                    .barHeader(userStore.t("Artistas", "Artists", "Artistas"), hidesOnScroll: true)
                    .searchable(
                        text: $query,
                        placement: .navigationBarDrawer(displayMode: .automatic),
                        prompt: userStore.t("Buscar artistas...", "Search artists...", "Buscar artistas...")
                    )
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
    }

    private var artistsList: some View {
            List {
                if !trimmedQuery.isEmpty {
                    if isSearching && searchResults.isEmpty {
                        HStack {
                            Spacer()
                            ProgressView()
                                .padding(.vertical, 24)
                            Spacer()
                        }
                        .listRowBackground(Color.clear)
                    } else if searchResults.isEmpty {
                        ContentUnavailableView.search(text: trimmedQuery)
                            .listRowBackground(Color.clear)
                    } else {
                        Section {
                            ForEach(searchResults) { artist in
                                artistRow(artist, isFollowed: yt.isFollowingArtist(name: artist.name, browseId: artist.browseId))
                            }
                        } header: {
                            Text(userStore.t("Resultados", "Results", "Resultados"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .textCase(nil)
                        }
                    }
                } else {
                    if !yt.followedArtists.isEmpty {
                        Section {
                            ForEach(yt.followedArtists) { artist in
                                artistRow(artist, isFollowed: true)
                            }
                        } header: {
                            Text(userStore.t("Tus artistas", "Your Artists", "Seus artistas"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .textCase(nil)
                        }
                    }

                    let discovered = suggestedArtists.filter { cand in
                        !yt.followedArtists.contains { $0.name.caseInsensitiveCompare(cand.name) == .orderedSame }
                    }
                    if !discovered.isEmpty {
                        Section {
                            ForEach(discovered) { artist in
                                artistRow(artist, isFollowed: false)
                            }
                        } header: {
                            Text(userStore.t("Sugeridos", "Suggested", "Sugeridos"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .textCase(nil)
                        }
                    } else if yt.followedArtists.isEmpty {
                        ContentUnavailableView(
                            userStore.t("Artistas", "Artists", "Artistas"),
                            systemImage: "music.mic",
                            description: Text(userStore.t(
                                "Busca cualquier artista oficial de YouTube Music o reproduce canciones para verlo aquí.",
                                "Search any official YouTube Music artist or play songs to see them here.",
                                "Busque qualquer artista oficial do YouTube Music ou toque músicas para vê-lo aqui."
                            ))
                        )
                        .listRowBackground(Color.clear)
                    }
                }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.immediately)
            .trackDockScroll()
            .onChange(of: query) { _, newValue in
                searchTask?.cancel()
                let t = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.isEmpty {
                    searchResults = []
                    isSearching = false
                    return
                }
                searchTask = Task {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    guard !Task.isCancelled else { return }
                    await MainActor.run { isSearching = true }
                    defer { Task { @MainActor in isSearching = false } }
                    if let found = try? await yt.searchArtists(query: t), !Task.isCancelled {
                        await MainActor.run { searchResults = found }
                    }
                }
            }
    }

    private func artistRow(_ artist: YouTubeArtistRef, isFollowed: Bool) -> some View {
        NavigationLink {
            YouTubeArtistView(
                artistName: artist.name,
                browseId: artist.browseId,
                fallbackAvatarURL: artist.avatarURL
            )
        } label: {
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(Color(red: 1.0, green: 0.84, blue: 0.04).opacity(isFollowed ? 1.0 : 0.0))
                        .frame(width: 12, alignment: .center)

                    ArtistAvatarImage(artistName: artist.name, fallbackURL: artist.avatarURL, cornerRadius: 26)
                        .frame(width: 52, height: 52)
                        .clipShape(Circle())
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(artist.name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(isFollowed
                         ? userStore.t("Siguiendo", "Following", "Seguindo")
                         : userStore.t("Artista", "Artist", "Artista"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
        }
        .listRowBackground(Color.clear)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 78 }
    }
}


// MARK: - Unified Artists Tab (works identically in Babydoll R2 & YouTube Music)

struct ArtistsTabView: View {
    @ObservedObject private var modeStore = AppModeStore.shared
    var onOpenSettings: () -> Void

    var body: some View {
        if modeStore.mode == .youtube {
            YouTubeArtistsTabView(onOpenSettings: onOpenSettings)
        } else {
            BabydollArtistsTabView(onOpenSettings: onOpenSettings)
        }
    }
}

struct BabydollArtistEntry: Identifiable, Hashable {
    var id: String { normalizedKey }
    let normalizedKey: String
    let name: String
    let isMainArtist: Bool
    let tracks: [PlayableTrack]
    let fallbackCoverURL: URL?
}

@MainActor
private final class BabydollArtistPhotoCache: ObservableObject {
    static let shared = BabydollArtistPhotoCache()
    private let defaultsKey = "bm.babydoll.artistPhotos.v2"
    @Published private(set) var photos: [String: URL] = [:]
    private var inFlight = Set<String>()

    private init() {
        if let raw = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] {
            var restored: [String: URL] = [:]
            for (k, v) in raw {
                if let url = URL(string: v) { restored[k] = url }
            }
            photos = restored
        }
    }

    func photo(for artistName: String) -> URL? {
        photos[artistName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
    }

    func fetchIfNeeded(for artistName: String) async {
        let key = artistName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty, photos[key] == nil, !inFlight.contains(key) else { return }
        inFlight.insert(key)
        defer { inFlight.remove(key) }
        if let results = try? await YouTubeMusicService.shared.searchArtists(query: artistName),
           let best = results.first(where: { $0.name.caseInsensitiveCompare(artistName) == .orderedSame }) ?? results.first {
            // Prefer wide official artist banner if available, otherwise official HD avatar
            var chosenURL: URL? = nil
            if let bid = best.browseId,
               let page = try? await YouTubeMusicService.shared.fetchArtist(name: best.name, browseId: bid),
               let banner = page.bannerURL {
                chosenURL = banner
            }
            if chosenURL == nil {
                chosenURL = best.avatarURL
            }
            if let url = chosenURL {
                photos[key] = url
                var raw: [String: String] = [:]
                for (k, v) in photos { raw[k] = v.absoluteString }
                UserDefaults.standard.set(raw, forKey: defaultsKey)
            }
        }
    }
}

struct BabydollArtistsTabView: View {
    @EnvironmentObject private var catalog: CatalogService
    @EnvironmentObject private var userStore: UserStore

    var onOpenSettings: () -> Void

    private var arianaEntry: BabydollArtistEntry {
        BabydollArtistEntry(
            normalizedKey: "ariana grande",
            name: "Ariana Grande",
            isMainArtist: true,
            tracks: catalog.allTracks,
            fallbackCoverURL: catalog.albums.first?.cardCoverURL
        )
    }

    var body: some View {
        NavigationStack {
            BabydollArtistDetailView(entry: arianaEntry)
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
}

struct BabydollArtistDetailView: View {
    @EnvironmentObject private var catalog: CatalogService
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var userStore: UserStore
    @ObservedObject private var photoCache = BabydollArtistPhotoCache.shared
    @ObservedObject private var cal = NowPlayingCalibrator.shared
    @ObservedObject private var heroVideoStore = ArtistHeroVideoStore.shared

    let entry: BabydollArtistEntry

    @Namespace private var albumZoomNS
    @State private var trackForPlaylist: PlayableTrack?
    @State private var artistLogoURL: URL? = nil
    @State private var animatedHeroURL: URL? = nil
    @State private var showHeroUploadSheet = false
    @State private var showLogoUploadSheet = false
    @State private var showBioSheet = false
    @AppStorage("bm.babydoll.artistStarred.ariana") private var isStarred = true

    private var heroURL: URL? {
        photoCache.photo(for: entry.name) ?? entry.fallbackCoverURL
    }

    private var latestRelease: CatalogNode? {
        catalog.albums.first ?? catalog.singlesAndEPs.first
    }

    private var topSongs: [PlayableTrack] {
        let base = entry.tracks.isEmpty ? catalog.allTracks : entry.tracks
        return Array(base.prefix(10))
    }

    var body: some View {
        ZStack(alignment: .top) {
            let activeHeroVideoURL: URL? = heroVideoStore.customHeroURL(for: entry.name) ?? (userStore.animatedArtworkMode != .off ? animatedHeroURL : nil)

            ArtistSolidBottomBackground(
                imageURL: heroURL,
                videoURL: activeHeroVideoURL
            )
            .id("bm_artist_bg_\(entry.name)_\(activeHeroVideoURL?.absoluteString ?? heroURL?.absoluteString ?? "")")
            .ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    ZStack(alignment: .bottom) {
                        InlineArtistHeroArtwork(
                            imageURL: heroURL,
                            animatedVideoURL: activeHeroVideoURL,
                            height: 500
                        )
                        .id("bm_artist_hero_\(entry.name)_\(activeHeroVideoURL?.absoluteString ?? heroURL?.absoluteString ?? "")")

                        heroTitleAndButtons
                            .padding(.bottom, 12)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, -110)
                    .padding(.bottom, -6)
                    .ignoresSafeArea(edges: .top)

                if let latest = latestRelease {
                    latestReleaseCard(latest)
                        .padding(.horizontal, 18)
                }

                if !topSongs.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        NavigationLink {
                            AllSongsListView()
                        } label: {
                            sectionHeader(userStore.t("Top Canciones", "Top Songs", "Principais músicas"), showChevron: true)
                        }
                        .buttonStyle(.plain)

                        LazyVStack(spacing: 0) {
                            ForEach(Array(topSongs.enumerated()), id: \.element.id) { idx, track in
                                TrackRowView(
                                    track: track,
                                    showArtwork: true,
                                    useVibrancy: true,
                                    onAddToPlaylist: { trackForPlaylist = track },
                                    onTap: {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        player.play(track: track, in: topSongs, artistOnly: entry.name)
                                    }
                                )
                                .padding(.leading, 4)
                                .padding(.trailing, 18)
                                .padding(.vertical, 4)
                                if idx < topSongs.count - 1 {
                                    Divider()
                                        .overlay(Color.white.opacity(0.14))
                                        .blendMode(.plusLighter)
                                        .padding(.leading, 78)
                                        .padding(.trailing, 18)
                                }
                            }
                        }
                    }
                }

                if !catalog.albums.isEmpty {
                    collectionSection(title: userStore.t("Álbumes", "Albums", "Álbuns"), items: catalog.albums)
                }
                if !catalog.singlesAndEPs.isEmpty {
                    collectionSection(title: userStore.t("Sencillos y EPs", "Singles & EPs", "Singles e EPs"), items: catalog.singlesAndEPs)
                }
                if !catalog.collaborations.isEmpty {
                    collectionSection(title: userStore.t("Colaboraciones", "Collaborations", "Colaborações"), items: catalog.collaborations)
                }
            }
            .padding(.bottom, 40)
        }

        }
        .environment(\.colorScheme, .dark)
        .trackDockScroll()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShareLink(item: AppConfig.channelURL, message: Text("\(entry.name) — Babydoll Music")) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .offset(y: -1)
                }
                .accessibilityLabel(userStore.t("Compartir", "Share", "Compartilhar"))

                Menu {
                    Button {
                        showBioSheet = true
                    } label: {
                        Label(userStore.t("Información del artista", "Artist Info", "Informações do artista"), systemImage: "info.circle")
                    }
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        isStarred.toggle()
                    } label: {
                        Label(
                            isStarred
                                ? userStore.t("Quitar de favoritos", "Remove from Favorites", "Remover dos favoritos")
                                : userStore.t("Favorito", "Favorite", "Favorito"),
                            systemImage: isStarred ? "star.fill" : "star"
                        )
                    }
                    Button {
                        showHeroUploadSheet = true
                    } label: {
                        Label("Subir video de fondo", systemImage: "video.badge.plus")
                    }
                    Button {
                        showLogoUploadSheet = true
                    } label: {
                        Label("Subir logo del artista", systemImage: "textformat.alt")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .tint(.white)
                .accessibilityLabel(userStore.t("Opciones del artista", "Artist Options", "Opções do artista"))
            }
        }
        .sheet(item: $trackForPlaylist) { track in
            PlaylistPickerSheet(track: track)
        }
        .sheet(isPresented: $showBioSheet) {
            ArtistInfoSheet(
                artistName: entry.name,
                imageURL: heroURL,
                subtitle: userStore.t(
                    "\(catalog.allTracks.count) canciones · \(catalog.albums.count) álbumes en tu catálogo.",
                    "\(catalog.allTracks.count) songs · \(catalog.albums.count) albums in your catalog.",
                    "\(catalog.allTracks.count) músicas · \(catalog.albums.count) álbuns no seu catálogo."
                ),
                biography: userStore.t(
                    "Tu catálogo privado de Ariana Grande en Cloudflare R2.",
                    "Your private Ariana Grande catalog on Cloudflare R2.",
                    "Seu catálogo privado de Ariana Grande no Cloudflare R2."
                ),
                aboutTitle: userStore.t("Acerca de", "About", "Sobre")
            )
        }
        .sheet(isPresented: $showHeroUploadSheet) {
            ArianaHeroUploadSheet(artistName: entry.name) { newURL in
                withAnimation(.easeInOut(duration: 0.3)) {
                    animatedHeroURL = newURL
                }
            }
        }
        .sheet(isPresented: $showLogoUploadSheet) {
            ArtistLogoUploadSheet(artistName: entry.name)
        }
        .task {
            await photoCache.fetchIfNeeded(for: entry.name)
            let assets = await AnimatedArtworkService.shared.resolveArtistAssets(artist: entry.name)
            if let logo = assets?.logoURL {
                artistLogoURL = logo
            }
            if let custom = heroVideoStore.customHeroURL(for: entry.name) {
                animatedHeroURL = custom
            } else if userStore.animatedArtworkMode != .off, let motionVideo = assets?.videoURL {
                animatedHeroURL = motionVideo
            }
        }
    }

    private var heroTitleAndButtons: some View {
        VStack(spacing: 16) {
            if let localLogo = heroVideoStore.customLogoImage(for: entry.name) {
                let logoScale = heroVideoStore.logoScale(for: entry.name)
                Image(uiImage: localLogo)
                    .resizable()
                    .scaledToFit()
                    .frame(
                        maxWidth: min(360, 280 * logoScale),
                        maxHeight: min(170, 84 * logoScale)
                    )
                    .shadow(color: .black.opacity(0.32), radius: 10, y: 3)
                    .padding(.horizontal, 16)
            } else if let logoURL = artistLogoURL ?? AnimatedArtworkService.cachedArtistAssetsSync(for: entry.name)?.logoURL {
                AsyncImage(url: logoURL) { phase in
                    if let image = phase.image {
                        image
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 290, maxHeight: 88)
                            .shadow(color: .black.opacity(0.32), radius: 10, y: 3)
                    } else {
                        artistTitle
                    }
                }
                .padding(.horizontal, 24)
            } else {
                artistTitle
            }

            // Artist hero action row matching Apple Music reference: Info · Large Play Circle · Star
            HStack(spacing: 18) {
                VibrantIconCircleButton(
                    systemName: "info",
                    size: 48,
                    iconSize: 17,
                    accessibilityLabel: userStore.t("Información del artista", "Artist info", "Informações do artista")
                ) {
                    showBioSheet = true
                }

                VibrantPlayCircleButton(
                    size: 68,
                    iconSize: 30,
                    accessibilityLabel: userStore.t("Reproducir", "Play", "Reproduzir")
                ) {
                    guard !entry.tracks.isEmpty else { return }
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    player.playArtistRadio(tracks: entry.tracks, artistName: entry.name)
                }
                .disabled(topSongs.isEmpty)
                .opacity(topSongs.isEmpty ? 0.5 : 1.0)

                VibrantIconCircleButton(
                    systemName: isStarred ? "star.fill" : "star",
                    size: 48,
                    iconSize: 17,
                    tint: .white,
                    accessibilityLabel: userStore.t("Favorito", "Favorite", "Favorito")
                ) {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    isStarred.toggle()
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func latestReleaseCard(_ node: CatalogNode) -> some View {
        let zoomID = "bd_latest_\(node.id)"
        return NavigationLink {
            DetailView(node: node)
                .albumZoomDestination(sourceID: zoomID, in: albumZoomNS)
        } label: {
            HStack(spacing: 16) {
                CachedCoverImage(url: node.cardCoverURL, cornerRadius: 8)
                    .frame(width: 86, height: 86)
                    .clipped()

                VStack(alignment: .leading, spacing: 4) {
                    Text(userStore.t("Destacado por Ariana Grande", "Pinned by Ariana Grande", "Destacado por Ariana Grande"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.60))
                        .vibrantSecondary(.plusLighter)
                        .lineLimit(1)
                    Text(node.displayTitle)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .blendMode(.plusLighter)
                        .lineLimit(1)
                    if let year = node.year, !year.isEmpty {
                        Text(year)
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.58))
                            .vibrantSecondary(.plusLighter)
                            .lineLimit(1)
                    }
                }
                Spacer()
                LatestReleaseActionButton(
                    downloadKey: "bd_latest_dl_\(node.id)",
                    isInLibrary: userStore.isFavoriteAlbum(node.id),
                    isDownloaded: {
                        let tracks = node.allTracksRecursive()
                        return !tracks.isEmpty && tracks.allSatisfy { YouTubeDirectDownloader.shared.isDownloaded($0.id) }
                    },
                    onAddToLibrary: {
                        if !userStore.isFavoriteAlbum(node.id) {
                            userStore.toggleFavoriteAlbum(node.id)
                        }
                    },
                    onStartDownload: {
                        let tracks = node.allTracksRecursive()
                        YouTubeDirectDownloader.shared.downloadAlbumSilently(
                            tracks: tracks,
                            key: "bd_latest_dl_\(node.id)",
                            albumTitle: node.displayTitle
                        )
                    },
                    onRemoveDownloadOnly: {
                        let ids = node.allTracksRecursive().map(\.id)
                        YouTubeDirectDownloader.shared.deleteDownloads(trackIDs: ids)
                    },
                    onRemoveFromLibrary: {
                        let ids = node.allTracksRecursive().map(\.id)
                        YouTubeDirectDownloader.shared.deleteDownloads(trackIDs: ids)
                        for id in ids where userStore.isFavorite(id) {
                            userStore.toggleFavorite(id)
                        }
                        if userStore.isFavoriteAlbum(node.id) {
                            userStore.toggleFavoriteAlbum(node.id)
                        }
                    }
                )
            }
            .padding(14)
            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .background {
                Color.clear
                    .albumZoomSource(id: zoomID, in: albumZoomNS, cornerRadius: 22)
            }
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.10), lineWidth: 0.6))
        }
        .buttonStyle(.plain)
    }

    private var artistTitle: some View {
        Text(entry.name)
            .font(.system(size: 36, weight: .bold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .padding(.horizontal, 24)
            .shadow(color: .black.opacity(0.28), radius: 10, x: 0, y: 2)
    }

    private func sectionHeader(_ title: String, showChevron: Bool = false) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(.white.opacity(0.94))
                .blendMode(.plusLighter)
            if showChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white.opacity(0.52))
                    .vibrantSecondary(.plusLighter)
            }
            Spacer()
        }
        .padding(.horizontal, 18)
    }

    private func collectionSection(title: String, items: [CatalogNode]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink {
                BabydollArtistCollectionGridView(title: title, items: items)
            } label: {
                sectionHeader(title, showChevron: true)
            }
            .buttonStyle(.plain)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 13) {
                    ForEach(items) { node in
                        let zoomID = "bd_shelf_\(title)_\(node.id)"
                        NavigationLink {
                            DetailView(node: node)
                                .albumZoomDestination(sourceID: zoomID, in: albumZoomNS)
                        } label: {
                            CollectionCardView(node: node, useVibrancy: true)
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


// MARK: - Full Section Views for Artist Page Chevrons

private struct YouTubeArtistCollectionGridView: View {
    let title: String
    let artistName: String
    let items: [YouTubeCollectionItem]
    @Namespace private var albumZoomNS

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                ForEach(items) { item in
                    let zoomID = "yt_grid_\(item.browseId)"
                    NavigationLink {
                        YouTubeCollectionView(
                            title: item.title,
                            artist: artistName,
                            subtitle: item.subtitle,
                            browseId: item.browseId,
                            coverURL: item.coverURL
                        )
                        .albumZoomDestination(sourceID: zoomID, in: albumZoomNS)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            CachedCoverImage(url: item.coverURL, cornerRadius: 8)
                                .aspectRatio(1, contentMode: .fit)
                                .clipped()
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text(item.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.94))
                                    .lineLimit(1)
                                if !item.subtitle.isEmpty {
                                    Text(item.subtitle)
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(.white.opacity(0.60))
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))
                    .albumZoomSource(id: zoomID, in: albumZoomNS)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
        }
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
        .environment(\.colorScheme, .dark)
        .trackDockScroll()
    }
}

private struct YouTubeArtistAllTracksView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var yt = YouTubeMusicService.shared

    let title: String
    let tracks: [PlayableTrack]
    var artistName: String? = nil

    @State private var selectedArtist: YouTubeArtistRef?

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 0) {
                ForEach(tracks) { track in
                    YouTubeTrackRow(
                        track: track,
                        isCurrent: player.currentTrack?.id == track.id,
                        onOpenArtist: { artist in
                            selectedArtist = artist
                        }
                    ) {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        yt.recordRecentTrack(track)
                        player.play(track: track, in: tracks, source: title, artistOnly: artistName)
                    }
                    Divider()
                        .overlay(Color.white.opacity(0.14))
                        .blendMode(.plusLighter)
                        .padding(.leading, 80)
                        .padding(.trailing, 18)
                }
            }
            .padding(.vertical, 12)
        }
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
        .navigationDestination(item: $selectedArtist) { artist in
            YouTubeArtistView(
                artistName: artist.name,
                browseId: artist.browseId,
                fallbackAvatarURL: artist.avatarURL
            )
        }
        .environment(\.colorScheme, .dark)
        .trackDockScroll()
    }
}

private struct YouTubeArtistSimilarGridView: View {
    let title: String
    let artists: [YouTubeArtistRef]

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVGrid(columns: columns, alignment: .center, spacing: 20) {
                ForEach(artists) { artist in
                    NavigationLink {
                        YouTubeArtistView(
                            artistName: artist.name,
                            browseId: artist.browseId,
                            fallbackAvatarURL: artist.avatarURL
                        )
                    } label: {
                        VStack(spacing: 8) {
                            ArtistAvatarImage(artistName: artist.name, fallbackURL: artist.avatarURL, cornerRadius: 68)
                                .frame(width: 136, height: 136)
                                .clipShape(Circle())
                            Text(artist.name)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.94))
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                        }
                    }
                    .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
        }
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
        .environment(\.colorScheme, .dark)
        .trackDockScroll()
    }
}

private struct BabydollArtistCollectionGridView: View {
    let title: String
    let items: [CatalogNode]
    @Namespace private var albumZoomNS

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                ForEach(items) { node in
                    let zoomID = "bd_grid_\(node.id)"
                    NavigationLink {
                        DetailView(node: node)
                            .albumZoomDestination(sourceID: zoomID, in: albumZoomNS)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            CachedCoverImage(url: node.cardCoverURL, cornerRadius: 8)
                                .aspectRatio(1, contentMode: .fit)
                                .clipped()
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text(node.displayTitle)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.94))
                                    .lineLimit(1)
                                if let year = node.year, !year.isEmpty {
                                    Text(year)
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(.white.opacity(0.60))
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))
                    .albumZoomSource(id: zoomID, in: albumZoomNS)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
        }
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
        .environment(\.colorScheme, .dark)
        .trackDockScroll()
    }
}


// MARK: - Apple Music-Style Artist Info Sheet (bottom-pixel solid background + seamless scroll fade)

private struct ArtistInfoSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var userStore: UserStore
    @ObservedObject private var heroVideoStore = ArtistHeroVideoStore.shared

    let artistName: String
    let imageURL: URL?
    var videoURL: URL? = nil
    let subtitle: String?
    let biography: String
    let aboutTitle: String

    @State private var bottomColor: Color = Color(white: 0.08)
    @State private var metadata: AnimatedArtworkService.ArtistInfoMetadata? = nil
    @State private var headerImage: UIImage? = nil
    @State private var headerProfileURL: URL? = nil

    private var bioParagraphs: [String] {
        let split = biography
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return split.isEmpty ? [biography] : split
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Solid ambient color sampled directly from the bottom pixels of the artist photo
            bottomColor
                .ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ZStack(alignment: .bottomLeading) {
                        GeometryReader { geo in
                            let minY = geo.frame(in: .named("artistInfoScroll")).minY
                            let scrollUp = max(0, -minY)
                            let heroHeight: CGFloat = 390
                            // Exact same scroll-up parallax, blur, and fade as InlineArtistHeroArtwork
                            // while staying static on pull-down so the sheet dismiss gesture never stretches the image.
                            let parallaxOffsetY = scrollUp * 0.42
                            let blurStart: CGFloat = 45
                            let blurRange: CGFloat = 170
                            let blurT = min(1.0, max(0.0, (scrollUp - blurStart) / blurRange))
                            let smoothBlurT = blurT * blurT * (3.0 - 2.0 * blurT)
                            let scrollBlurRadius: CGFloat = smoothBlurT * 24.0

                            let fadeStart: CGFloat = 220
                            let fadeRange: CGFloat = 190
                            let rawT = min(1.0, max(0.0, (scrollUp - fadeStart) / fadeRange))
                            let fadeOpacity = 1.0 - (rawT * rawT * (3.0 - 2.0 * rawT))

                            // Static Apple Music artist profile photo (auto-cropped to remove white circular padding/corners)
                            let activeHeaderURL = headerProfileURL ?? imageURL
                            if activeHeaderURL != nil || headerImage != nil {
                                ZStack(alignment: .top) {
                                    if let display = headerImage ?? activeHeaderURL.flatMap({ ArtistAvatarCropper.cachedCroppedRect(for: $0) }) {
                                        Image(uiImage: display)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: geo.size.width, height: heroHeight, alignment: .center)
                                            .clipped()
                                    } else if let activeHeaderURL {
                                        CachedCoverImage(
                                            url: activeHeaderURL,
                                            cornerRadius: 0,
                                            placeholderIcon: "person.fill"
                                        )
                                        .scaledToFill()
                                        .frame(width: geo.size.width, height: heroHeight, alignment: .top)
                                        .clipped()
                                    }

                                    VariableBlurView(
                                        maxBlurRadius: 30,
                                        direction: .blurredBottomClearTop,
                                        startOffset: 0.62
                                    )
                                    .frame(width: geo.size.width, height: heroHeight)
                                    .allowsHitTesting(false)
                                }
                                .mask(
                                    Gradient.smoothMask(
                                        opaqueUntil: 0.56,
                                        clearAt: 1.0,
                                        curve: .easeInOut,
                                        steps: 28
                                    )
                                )
                                .blur(radius: scrollBlurRadius)
                                .opacity(fadeOpacity)
                                .frame(width: geo.size.width, height: heroHeight, alignment: .top)
                                .offset(y: parallaxOffsetY)
                            } else {
                                bottomColor
                                    .frame(width: geo.size.width, height: 140)
                            }
                        }
                        .frame(height: (headerImage != nil || headerProfileURL != nil || imageURL != nil) ? 390 : 120)

                        Text(artistName)
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 22)
                            .padding(.bottom, 12)
                    }

                    VStack(alignment: .leading, spacing: 26) {
                        if let meta = metadata, (meta.origin != nil || meta.born != nil || meta.genre != nil) {
                            VStack(alignment: .leading, spacing: 18) {
                                if meta.origin != nil || meta.born != nil {
                                    HStack(alignment: .top, spacing: 24) {
                                        if let origin = meta.origin {
                                            metadataField(
                                                label: userStore.t("De", "From", "De"),
                                                value: origin
                                            )
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        if let born = meta.born {
                                            metadataField(
                                                label: userStore.t("Nacimiento", "Born", "Nascimento"),
                                                value: born
                                            )
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                    }
                                }
                                if let genre = meta.genre {
                                    metadataField(
                                        label: userStore.t("Género", "Genre", "Gênero"),
                                        value: genre
                                    )
                                }
                            }
                        } else if let subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.system(size: 14.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.56))
                                .vibrantSecondary(.plusLighter)
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            Text(aboutTitle)
                                .font(.system(size: 21, weight: .bold))
                                .foregroundStyle(.white)

                            VStack(alignment: .leading, spacing: 18) {
                                ForEach(Array(bioParagraphs.enumerated()), id: \.offset) { _, paragraph in
                                    Text(paragraph)
                                        .font(.system(size: 16.5, weight: .regular))
                                        .foregroundStyle(.white.opacity(0.62))
                                        .vibrantSecondary(.plusLighter)
                                        .lineSpacing(4.5)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.top, 10)
                    .padding(.bottom, 52)
                }
            }
            .coordinateSpace(name: "artistInfoScroll")
            .ignoresSafeArea(edges: .top)

            // Top-left native Liquid Glass close button
            GlassCloseButton {
                dismiss()
            }
            .padding(.top, 18)
            .padding(.leading, 18)
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .task(id: artistName.lowercased()) {
            async let metaTask = AnimatedArtworkService.shared.fetchArtistInfoMetadata(artist: artistName)
            async let assetsTask = AnimatedArtworkService.shared.resolveArtistAssets(artist: artistName)

            let targetURL: URL?
            if let cached = AnimatedArtworkService.cachedArtistAssetsSync(for: artistName)?.profileURL {
                headerProfileURL = cached
                targetURL = cached
            } else {
                let assets = await assetsTask
                if let profile = assets?.profileURL {
                    headerProfileURL = profile
                    targetURL = profile
                } else {
                    targetURL = imageURL
                }
            }

            if let targetURL {
                let resolvedHeader: UIImage?
                if let hit = ArtistAvatarCropper.cachedCroppedRect(for: targetURL) {
                    resolvedHeader = hit
                } else if let img = await ImageCache.shared.loadFirstAvailable(urls: [targetURL]) {
                    resolvedHeader = await Task.detached(priority: .utility) {
                        ArtistAvatarCropper.cropIfPadded(img, cacheKey: targetURL, inscribedSquare: true)
                    }.value
                } else {
                    resolvedHeader = nil
                }
                headerImage = resolvedHeader
                if let resolvedHeader, let sampled = Self.sampleBottomColor(from: resolvedHeader) {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        bottomColor = sampled
                    }
                }
            }
            metadata = await metaTask
        }
        .task(id: "\(headerProfileURL?.absoluteString ?? "")|\(imageURL?.absoluteString ?? "")") {
            // Sample independently from the profile photo displayed in THIS sheet,
            // falling back to imageURL only when no profile photo image is loaded.
            guard headerImage == nil else { return }
            guard let fallbackURL = headerProfileURL ?? imageURL else { return }
            let img: UIImage?
            if let cached = ImageCache.shared.image(for: fallbackURL) {
                img = cached
            } else {
                img = await ImageCache.shared.load(url: fallbackURL)
            }
            guard headerImage == nil, let img, let sampled = Self.sampleBottomColor(from: img) else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                bottomColor = sampled
            }
        }
    }

    /// Samples the bottom 25% band of the artist image so the solid background blends seamlessly into its lower edge.
    private func metadataField(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.46))
                .vibrantSecondary(.plusLighter)
            Text(value)
                .font(.system(size: 15.5, weight: .semibold))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Extracts a single clean, non-muddy dominant hue from a transparent artist logo PNG.
    /// Returns `nil` for monochrome (white/black/gray) logos so buttons stay pure white.
    static func extractCleanAccentColor(from image: UIImage) -> Color? {
        guard let cgImage = image.cgImage else { return nil }
        let width = 64
        let height = 64
        let bytesPerPixel = 4
        let bytesPerRow = bytesPerPixel * width
        var rawData = [UInt8](repeating: 0, count: height * bytesPerRow)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: &rawData,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }

        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let bucketCount = 24 // 15 deg per bucket
        var bucketWeights = [Double](repeating: 0, count: bucketCount)
        var visibleCount = 0
        var coloredCount = 0

        struct Sample {
            let h: Double
            let s: Double
            let v: Double
            let w: Double
        }
        var samples: [Sample] = []
        samples.reserveCapacity(1024)

        for i in stride(from: 0, to: rawData.count, by: 4) {
            let a = Double(rawData[i + 3]) / 255.0
            guard a >= 0.35 else { continue }
            visibleCount += 1

            // Un-premultiply RGB
            let r = min(1.0, (Double(rawData[i]) / 255.0) / a)
            let g = min(1.0, (Double(rawData[i + 1]) / 255.0) / a)
            let b = min(1.0, (Double(rawData[i + 2]) / 255.0) / a)

            let maxC = max(r, g, b)
            let minC = min(r, g, b)
            let delta = maxC - minC
            let s = maxC > 0.0001 ? delta / maxC : 0
            let v = maxC

            // Ignore white, gray, and near-black pixels
            guard s >= 0.18, v >= 0.22 else { continue }
            coloredCount += 1

            var h: Double = 0
            if delta > 0.0001 {
                if maxC == r {
                    h = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
                } else if maxC == g {
                    h = ((b - r) / delta) + 2
                } else {
                    h = ((r - g) / delta) + 4
                }
                h /= 6.0
                if h < 0 { h += 1.0 }
            }

            let weight = a * (0.30 + s * 0.70)
            let bucket = min(bucketCount - 1, max(0, Int(h * Double(bucketCount))))
            bucketWeights[bucket] += weight
            samples.append(Sample(h: h, s: s, v: v, w: weight))
        }

        // Monochrome logo check: require at least 12% colored pixels
        guard visibleCount > 0, Double(coloredCount) / Double(visibleCount) >= 0.12 else {
            return nil
        }

        guard let bestBucket = bucketWeights.enumerated().max(by: { $0.element < $1.element })?.offset else {
            return nil
        }
        let bestCenterH = (Double(bestBucket) + 0.5) / Double(bucketCount)

        // Weighted circular average of pixels within +-15 deg of the winning hue bucket
        var sumSin = 0.0
        var sumCos = 0.0
        var sumS = 0.0
        var sumV = 0.0
        var sumW = 0.0

        for sample in samples {
            var diff = abs(sample.h - bestCenterH)
            if diff > 0.5 { diff = 1.0 - diff }
            guard diff <= (1.0 / Double(bucketCount)) + 0.001 else { continue }
            let angle = sample.h * 2.0 * Double.pi
            sumSin += sin(angle) * sample.w
            sumCos += cos(angle) * sample.w
            sumS += sample.s * sample.w
            sumV += sample.v * sample.w
            sumW += sample.w
        }

        guard sumW > 0 else { return nil }
        var finalH = atan2(sumSin, sumCos) / (2.0 * Double.pi)
        if finalH < 0 { finalH += 1.0 }

        // Keep button crisp & Apple Music-like (no muddy gray/brown, high contrast vs dark play cutout)
        let avgS = sumS / sumW
        let avgV = sumV / sumW
        let cleanS = min(max(avgS, 0.36), 0.78)
        let cleanV = min(max(avgV, 0.80), 0.96)

        return Color(hue: finalH, saturation: cleanS, brightness: cleanV)
    }

    static func sampleBottomColor(from image: UIImage) -> Color? {
        let size = 16
        let bytesPerPixel = 4
        let bytesPerRow = bytesPerPixel * size
        var pixels = [UInt8](repeating: 0, count: size * size * bytesPerPixel)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: &pixels,
                  width: size,
                  height: size,
                  bitsPerComponent: 8,
                  bytesPerRow: bytesPerRow,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let cg = image.cgImage else {
            return nil
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: size, height: size))

        // Dominant-hue histogram (12 bins) so opposing hues (e.g. purple background + warm skin)
        // never average together into muddy brown.
        let bins = 12
        var binWeight = [Double](repeating: 0, count: bins)
        var binR = [Double](repeating: 0, count: bins)
        var binG = [Double](repeating: 0, count: bins)
        var binB = [Double](repeating: 0, count: bins)

        var rSum: Double = 0
        var gSum: Double = 0
        var bSum: Double = 0
        var totalWeight: Double = 0
        var satPixelCount: Int = 0
        let totalPixels = size * size

        for y in 0..<size {
            // Favor upper/middle backdrop slightly where the album's signature color lives
            let spatialWeight = y < Int(Double(size) * 0.72) ? 1.25 : 0.75
            for x in 0..<size {
                let idx = (y * bytesPerRow) + (x * bytesPerPixel)
                let r = Double(pixels[idx]) / 255.0
                let g = Double(pixels[idx + 1]) / 255.0
                let b = Double(pixels[idx + 2]) / 255.0

                let maxC = max(r, max(g, b))
                let minC = min(r, min(g, b))
                let delta = maxC - minC
                let sat = maxC > 0.001 ? (delta / maxC) : 0.0
                let val = maxC

                if sat > 0.16 && val > 0.10 && val < 0.96 {
                    satPixelCount += 1
                    var hDeg: Double = 0
                    if delta > 0.0001 {
                        if maxC == r {
                            hDeg = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
                        } else if maxC == g {
                            hDeg = 60.0 * (((b - r) / delta) + 2.0)
                        } else {
                            hDeg = 60.0 * (((r - g) / delta) + 4.0)
                        }
                        if hDeg < 0 { hDeg += 360.0 }
                    }
                    let bin = Int((hDeg / 360.0) * Double(bins)) % bins
                    // Weight vivid, non-dark pixels strongly without letting tiny accents dominate
                    let w = spatialWeight * (0.35 + sat * 1.65) * (0.25 + val * 0.75)
                    binWeight[bin] += w
                    binR[bin] += r * w
                    binG[bin] += g * w
                    binB[bin] += b * w
                }

                rSum += r * spatialWeight
                gSum += g * spatialWeight
                bSum += b * spatialWeight
                totalWeight += spatialWeight
            }
        }

        guard totalWeight > 0 else { return nil }
        let colorfulRatio = Double(satPixelCount) / Double(max(1, totalPixels))

        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0

        if colorfulRatio >= 0.12, let bestBin = binWeight.indices.max(by: { binWeight[$0] < binWeight[$1] }), binWeight[bestBin] > 0.1 {
            // Merge only immediate neighbor hues to stay pure and rich (never brown out)
            let prevBin = (bestBin - 1 + bins) % bins
            let nextBin = (bestBin + 1) % bins
            var wTotal = binWeight[bestBin]
            var rTotal = binR[bestBin]
            var gTotal = binG[bestBin]
            var bTotal = binB[bestBin]
            if binWeight[prevBin] > binWeight[bestBin] * 0.25 {
                wTotal += binWeight[prevBin]
                rTotal += binR[prevBin]
                gTotal += binG[prevBin]
                bTotal += binB[prevBin]
            }
            if binWeight[nextBin] > binWeight[bestBin] * 0.25 {
                wTotal += binWeight[nextBin]
                rTotal += binR[nextBin]
                gTotal += binG[nextBin]
                bTotal += binB[nextBin]
            }
            let uiColor = UIColor(red: rTotal / wTotal, green: gTotal / wTotal, blue: bTotal / wTotal, alpha: 1.0)
            uiColor.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
            let boostedSat = min(0.84, max(0.32, saturation * 1.18))
            let targetBri = min(0.46, max(0.20, brightness * 0.78))
            return Color(UIColor(hue: hue, saturation: boostedSat, brightness: targetBri, alpha: 1.0))
        } else {
            let uiColor = UIColor(red: rSum / totalWeight, green: gSum / totalWeight, blue: bSum / totalWeight, alpha: 1.0)
            uiColor.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
            let softSat = min(0.12, saturation * 0.40)
            let targetBri = min(0.44, max(0.16, brightness * 0.62))
            return Color(UIColor(hue: hue, saturation: softSat, brightness: targetBri, alpha: 1.0))
        }
    }
}
