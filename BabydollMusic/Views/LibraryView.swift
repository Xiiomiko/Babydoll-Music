import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var catalog: CatalogService
    @EnvironmentObject private var userStore: UserStore
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var modeStore = AppModeStore.shared
    @ObservedObject private var yt = YouTubeMusicService.shared
    @ObservedObject private var ytDownloader = YouTubeDirectDownloader.shared
    @Namespace private var recentZoomNS

    private var recentBabydollNodes: [CatalogNode] {
        let allNodes = catalog.albums + catalog.singlesAndEPs + catalog.collaborations
        return userStore.recentAlbumIDs.compactMap { id in
            allNodes.first(where: { $0.id == id })
        }
    }

    private let recentColumns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var onOpenSettings: () -> Void = {}

    private var arianaArtistEntry: BabydollArtistEntry {
        BabydollArtistEntry(
            normalizedKey: "ariana grande",
            name: "Ariana Grande",
            isMainArtist: true,
            tracks: catalog.allTracks,
            fallbackCoverURL: nil
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    if modeStore.mode == .youtube {
                        libraryNavRow(
                            title: userStore.t("Artistas", "Artists", "Artistas"),
                            icon: "music.mic",
                            count: yt.followedArtists.count,
                            destination: YouTubeArtistsTabView(onOpenSettings: onOpenSettings, embedded: true),
                            showDivider: true
                        )

                        libraryNavRow(
                            title: userStore.t("Álbumes", "Albums", "Álbuns"),
                            icon: "square.stack",
                            count: yt.favoriteAlbums.count,
                            destination: YouTubeLibraryAlbumsView(),
                            showDivider: true
                        )

                        libraryNavRow(
                            title: userStore.t("Canciones", "Songs", "Músicas"),
                            icon: "headphones",
                            count: yt.recentTracks.count,
                            destination: YouTubeLibrarySongsView(),
                            showDivider: true
                        )

                        libraryNavRow(
                            title: userStore.t("Favoritas", "Favorites", "Favoritas"),
                            icon: "star",
                            count: yt.recentTracks.filter { userStore.isFavorite($0.id) }.count,
                            destination: YouTubeLibraryFavoritesView(),
                            showDivider: true
                        )

                        libraryNavRow(
                            title: userStore.t("Mis playlists", "My Playlists", "Minhas playlists"),
                            icon: "music.note.list",
                            count: userStore.playlists.count,
                            destination: PlaylistsListView(),
                            showDivider: true
                        )

                        libraryNavRow(
                            title: userStore.t("Descargas", "Downloads", "Downloads"),
                            icon: "arrow.down.circle",
                            count: ytDownloader.downloadedTracks(for: .youtube).count,
                            destination: DownloadsLibraryView(),
                            showDivider: false
                        )
                    } else {
                        libraryNavRow(
                            title: userStore.t("Artistas", "Artists", "Artistas"),
                            icon: "music.mic",
                            destination: BabydollArtistDetailView(entry: arianaArtistEntry),
                            showDivider: true
                        )

                        libraryNavRow(
                            title: userStore.t("Álbumes", "Albums", "Álbuns"),
                            icon: "square.stack",
                            destination: CollectionGridView(
                                title: userStore.t("Álbumes", "Albums", "Álbuns"),
                                items: catalog.albums
                            ),
                            showDivider: true
                        )

                        libraryNavRow(
                            title: userStore.t("Colaboraciones", "Collaborations", "Colaborações"),
                            icon: "person.2",
                            destination: CollectionGridView(
                                title: userStore.t("Colaboraciones", "Collaborations", "Colaborações"),
                                items: catalog.collaborations
                            ),
                            showDivider: true
                        )

                        libraryNavRow(
                            title: userStore.t("Sencillos y EPs", "Singles & EPs", "Singles e EPs"),
                            icon: "music.note",
                            destination: CollectionGridView(
                                title: userStore.t("Sencillos y EPs", "Singles & EPs", "Singles e EPs"),
                                items: catalog.singlesAndEPs
                            ),
                            showDivider: true
                        )

                        libraryNavRow(
                            title: userStore.t("Canciones", "Songs", "Músicas"),
                            icon: "headphones",
                            count: catalog.allTracks.count,
                            destination: AllSongsListView(),
                            showDivider: true
                        )

                        libraryNavRow(
                            title: userStore.t("Favoritas", "Favorites", "Favoritas"),
                            icon: "star",
                            count: userStore.favoriteIDs.count,
                            destination: FavoritesListView(),
                            showDivider: true
                        )

                        libraryNavRow(
                            title: userStore.t("Mis playlists", "My Playlists", "Minhas playlists"),
                            icon: "music.note.list",
                            count: userStore.playlists.count,
                            destination: PlaylistsListView(),
                            showDivider: true
                        )

                        if !catalog.videos.isEmpty {
                            libraryNavRow(
                                title: userStore.t("Videos", "Videos", "Vídeos"),
                                icon: "play.rectangle",
                                destination: VideosListView(),
                                showDivider: true
                            )
                        }

                        libraryNavRow(
                            title: userStore.t("Descargas", "Downloads", "Downloads"),
                            icon: "arrow.down.circle",
                            count: ytDownloader.downloadedTracks(for: .babydoll).count,
                            destination: DownloadsLibraryView(),
                            showDivider: false
                        )
                    }

                    // Apple Music–style "Recientes" 2-column grid
                    libraryRecentsSection
                }
                .padding(.top, 8)
                .padding(.bottom, 120)
            }
            .trackDockScroll()
            .barHeader(userStore.t("Biblioteca", "Library", "Biblioteca"), hidesOnScroll: false)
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

    @ViewBuilder
    private var libraryRecentsSection: some View {
        let playlists = Array(userStore.playlists.prefix(6))
        if modeStore.mode == .youtube {
            let items = Array(yt.recentTracks.filter { !$0.isMusicVideo }.prefix(16))
            if !playlists.isEmpty || !items.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    Text(userStore.t("Recientes", "Recently Added", "Recentes"))
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 18)

                    LazyVGrid(columns: recentColumns, spacing: 18) {
                        ForEach(playlists) { pl in
                            NavigationLink {
                                PlaylistDetailView(playlistID: pl.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Color.clear
                                        .aspectRatio(1, contentMode: .fit)
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .fill(Color.primary.opacity(0.08))
                                                .overlay {
                                                    Image(systemName: "music.note.list")
                                                        .font(.system(size: 32, weight: .regular))
                                                        .foregroundStyle(.secondary)
                                                }
                                        }
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .circular))
                                    Text(pl.name)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(userStore.t("Playlist", "Playlist", "Playlist"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                        }

                        ForEach(items) { tr in
                            NavigationLink {
                                RecentTrackDetailView(track: tr)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Color.clear
                                        .aspectRatio(1, contentMode: .fit)
                                        .overlay {
                                            CachedCoverImage(
                                                url: tr.coverURL ?? tr.thumbURL,
                                                cornerRadius: 12
                                            )
                                        }
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .circular))
                                        .shadow(color: .black.opacity(0.18), radius: 6, x: 0, y: 3)

                                    Text(tr.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)

                                    Text(tr.artist)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 18)
                }
                .padding(.top, 24)
            }
        } else {
            let recentTracks: [PlayableTrack] = {
                let allNodes = catalog.albums + catalog.singlesAndEPs + catalog.collaborations
                var tracks: [PlayableTrack] = []
                for id in userStore.recentAlbumIDs {
                    if let node = allNodes.first(where: { $0.id == id }),
                       let firstTrack = node.allTracksRecursive().first {
                        tracks.append(firstTrack)
                    }
                }
                return Array(tracks.prefix(16))
            }()
            if !playlists.isEmpty || !recentTracks.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    Text(userStore.t("Recientes", "Recently Added", "Recentes"))
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 18)

                    LazyVGrid(columns: recentColumns, spacing: 18) {
                        ForEach(playlists) { pl in
                            NavigationLink {
                                PlaylistDetailView(playlistID: pl.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Color.clear
                                        .aspectRatio(1, contentMode: .fit)
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .fill(Color.primary.opacity(0.08))
                                                .overlay {
                                                    Image(systemName: "music.note.list")
                                                        .font(.system(size: 32, weight: .regular))
                                                        .foregroundStyle(.secondary)
                                                }
                                        }
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .circular))
                                    Text(pl.name)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(userStore.t("Playlist", "Playlist", "Playlist"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                        }

                        ForEach(recentTracks) { tr in
                            NavigationLink {
                                RecentTrackDetailView(track: tr)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Color.clear
                                        .aspectRatio(1, contentMode: .fit)
                                        .overlay {
                                            CachedCoverImage(
                                                url: tr.coverURL ?? tr.thumbURL,
                                                cornerRadius: 12
                                            )
                                        }
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .circular))
                                        .shadow(color: .black.opacity(0.18), radius: 6, x: 0, y: 3)

                                    Text(tr.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)

                                    Text(tr.artist)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 18)
                }
                .padding(.top, 24)
            }
        }
    }

    private func libraryNavRow<Dest: View>(
        title: String,
        icon: String,
        count: Int? = nil,
        destination: Dest,
        showDivider: Bool
    ) -> some View {
        VStack(spacing: 0) {
            NavigationLink {
                destination
            } label: {
                HStack(spacing: 13) {
                    Image(systemName: icon)
                        .font(.system(size: 21, weight: .regular))
                        .foregroundStyle(.primary)
                        .frame(width: 28)
                    Text(title)
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(.primary)
                    Spacer()
                    if let count, count > 0 {
                        Text("\(count)")
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showDivider {
                Divider()
                    .overlay(Color.primary.opacity(0.18))
                    .padding(.leading, 59)
                    .padding(.trailing, 18)
            }
        }
    }
}


private struct ListPlayActionsRow: View {
    let playTitle: String
    let shuffleTitle: String
    let onShuffle: () -> Void
    let onPlay: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onPlay) {
                HStack(spacing: 7) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 14, weight: .bold))
                    Text(playTitle)
                        .font(.system(size: 15, weight: .semibold))
                }
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
            }
            .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))

            Button(action: onShuffle) {
                HStack(spacing: 7) {
                    Image(systemName: "shuffle")
                        .font(.system(size: 14, weight: .bold))
                    Text(shuffleTitle)
                        .font(.system(size: 15, weight: .semibold))
                }
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
            }
            .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))
        }
        .padding(.vertical, 2)
    }
}

struct FavoritesListView: View {
    @EnvironmentObject private var catalog: CatalogService
    @EnvironmentObject private var userStore: UserStore
    @EnvironmentObject private var player: AudioPlayerManager
    @State private var query = ""
    @State private var trackForPlaylist: PlayableTrack?

    private var favoriteTracks: [PlayableTrack] {
        catalog.allTracks.filter { userStore.isFavorite($0.id) }
    }

    private var filtered: [PlayableTrack] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return favoriteTracks }
        return favoriteTracks.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.artist.localizedCaseInsensitiveContains(q)
                || $0.collectionTitle.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        Group {
            if favoriteTracks.isEmpty {
                ContentUnavailableView(
                    userStore.t("Sin favoritas", "No Favorites", "Sem favoritas"),
                    systemImage: "star",
                    description: Text(userStore.t(
                        "Toca el menú ••• en cualquier canción para guardarla aquí.",
                        "Tap the ••• menu on any song to save it here.",
                        "Toque no menu ••• em qualquer música para salvá-la aqui."
                    ))
                )
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                List {
                    ListPlayActionsRow(
                        playTitle: userStore.t("Reproducir", "Play", "Tocar"),
                        shuffleTitle: userStore.t("Aleatorio", "Shuffle", "Aleatório"),
                        onShuffle: { player.playShuffled(list: filtered) },
                        onPlay: { player.play(track: filtered[0], in: filtered) }
                    )
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 8, leading: 18, bottom: 10, trailing: 18))

                    ForEach(filtered) { track in
                        TrackRowView(
                            track: track,
                            showArtwork: true,
                            onAddToPlaylist: { trackForPlaylist = track },
                            onTap: { player.play(track: track, in: filtered) }
                        )
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 18, bottom: 6, trailing: 14))
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 78 }
                        .alignmentGuide(.listRowSeparatorTrailing) { d in d[.trailing] - 18 }
                    }
                }
                .listStyle(.plain)
                .trackDockScroll()
                .ikodaScrollEdgeEffect()
            }
        }
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: userStore.t("Filtrar favoritas", "Filter favorites", "Filtrar favoritas")
        )
        .navigationTitle(userStore.t("Favoritas", "Favorites", "Favoritas"))
        .navigationBarTitleDisplayMode(.large)
        .sheet(item: $trackForPlaylist) { track in
            PlaylistPickerSheet(track: track)
        }
    }
}

struct AllSongsListView: View {
    @EnvironmentObject private var catalog: CatalogService
    @EnvironmentObject private var userStore: UserStore
    @EnvironmentObject private var player: AudioPlayerManager
    @State private var query = ""
    @State private var trackForPlaylist: PlayableTrack?

    private var filtered: [PlayableTrack] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return catalog.allTracks }
        return catalog.allTracks.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.artist.localizedCaseInsensitiveContains(q)
                || $0.collectionTitle.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        List {
            if !filtered.isEmpty {
                ListPlayActionsRow(
                    playTitle: userStore.t("Reproducir", "Play", "Tocar"),
                    shuffleTitle: userStore.t("Aleatorio", "Shuffle", "Aleatório"),
                    onShuffle: { player.playShuffled(list: filtered) },
                    onPlay: { player.play(track: filtered[0], in: filtered) }
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 8, leading: 18, bottom: 10, trailing: 18))
            }

            ForEach(filtered) { track in
                TrackRowView(
                    track: track,
                    showArtwork: true,
                    onAddToPlaylist: { trackForPlaylist = track },
                    onTap: { player.play(track: track, in: filtered) }
                )
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 6, leading: 18, bottom: 6, trailing: 14))
                .alignmentGuide(.listRowSeparatorLeading) { _ in 78 }
                .alignmentGuide(.listRowSeparatorTrailing) { d in d[.trailing] - 18 }
            }
        }
        .listStyle(.plain)
        .trackDockScroll()
        .ikodaScrollEdgeEffect()
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: userStore.t("Filtrar canciones", "Filter songs", "Filtrar músicas")
        )
        .navigationTitle(userStore.t("Canciones", "Songs", "Músicas"))
        .navigationBarTitleDisplayMode(.large)
        .sheet(item: $trackForPlaylist) { track in
            PlaylistPickerSheet(track: track)
        }
    }
}

struct CollectionGridView: View {
    let title: String
    let items: [CatalogNode]
    @EnvironmentObject private var userStore: UserStore
    @EnvironmentObject private var player: AudioPlayerManager
    @Namespace private var albumZoomNS

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                let allTracks: [PlayableTrack] = items.flatMap { $0.allTracksRecursive() }
                if !allTracks.isEmpty {
                    ListPlayActionsRow(
                        playTitle: userStore.t("Reproducir", "Play", "Tocar"),
                        shuffleTitle: userStore.t("Aleatorio", "Shuffle", "Aleatório"),
                        onShuffle: {
                            player.playShuffled(list: allTracks, applyShuffleFilter: false)
                        },
                        onPlay: {
                            if let first = allTracks.first {
                                player.play(track: first, in: allTracks)
                            }
                        }
                    )
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }

                LazyVGrid(columns: columns, spacing: 18) {
                ForEach(items) { node in
                    let zoomID = "lib_bd_\(node.id)"
                    NavigationLink {
                        DetailView(node: node)
                            .albumZoomDestination(sourceID: zoomID, in: albumZoomNS)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Color.clear
                                .aspectRatio(1, contentMode: .fit)
                                .overlay {
                                    CachedCoverImage(
                                        url: node.cardCoverURL,
                                        fallbackURLs: node.candidateCoverURLs(preferLarge: false),
                                        cornerRadius: 14
                                    )
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .circular))
                                .shadow(color: .black.opacity(0.20), radius: 7, x: 0, y: 4)

                            HStack(spacing: 5) {
                                Text(node.displayTitle)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .foregroundStyle(.primary)
                                if node.allTracksRecursive().contains(where: { $0.isExplicit == true }) {
                                    ExplicitBadge(useVibrancy: false)
                                }
                            }

                            if let year = node.year, !year.isEmpty {
                                Text(year)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .albumZoomSource(id: zoomID, in: albumZoomNS)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 28)
            }
        }
        .trackDockScroll()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct VideosListView: View {
    @EnvironmentObject private var catalog: CatalogService
    @EnvironmentObject private var userStore: UserStore
    @Environment(\.openURL) private var openURL
    @State private var query = ""

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    private var filteredVideos: [VideoNode] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return catalog.videos }
        return catalog.videos.filter { $0.title.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        ScrollView {
            if filteredVideos.isEmpty {
                ContentUnavailableView.search(text: query)
                    .padding(.top, 60)
            } else {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(filteredVideos) { video in
                        Button {
                            if let url = video.telegramURL { openURL(url) }
                        } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                ZStack(alignment: .bottomTrailing) {
                                    CachedCoverImage(
                                        url: video.bestCoverURL,
                                        cornerRadius: 14,
                                        placeholderIcon: "film"
                                    )
                                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                                    .clipped()
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
                                    )
                                    .shadow(color: .black.opacity(0.22), radius: 7, x: 0, y: 4)

                                    Image(systemName: "play.fill")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.white)
                                        .padding(6)
                                        .background(.ultraThinMaterial, in: Circle())
                                        .padding(7)
                                }

                                HStack(spacing: 4) {
                                    Text(video.title)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                        .foregroundStyle(.primary)

                                    Image(systemName: "paperplane.fill")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                }

                                if let year = video.year, !year.isEmpty {
                                    Text(year)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))
                    }
                }
                .padding()
            }
        }
        .searchable(text: $query, prompt: userStore.t("Filtrar videos", "Filter videos", "Filtrar vídeos"))
        .trackDockScroll()
        .navigationTitle(userStore.t("Videos", "Videos", "Vídeos"))
        .navigationBarTitleDisplayMode(.inline)
    }
}


// MARK: - YouTube Music Separated Library Subviews

struct YouTubeLibraryAlbumsView: View {
    @EnvironmentObject private var userStore: UserStore
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var yt = YouTubeMusicService.shared
    @Namespace private var albumZoomNS
    @State private var query = ""

    private var savedAlbums: [YouTubeCollectionItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return yt.favoriteAlbums }
        return yt.favoriteAlbums.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.subtitle.localizedCaseInsensitiveContains(q)
        }
    }

    private var recentOnly: [YouTubeCollectionItem] {
        let savedIDs = Set(yt.favoriteAlbums.map(\.browseId))
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return yt.recentAlbums.filter { item in
            guard !savedIDs.contains(item.browseId) else { return false }
            guard !q.isEmpty else { return true }
            return item.title.localizedCaseInsensitiveContains(q) || item.subtitle.localizedCaseInsensitiveContains(q)
        }
    }

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        Group {
            if savedAlbums.isEmpty && recentOnly.isEmpty {
                ContentUnavailableView(
                    userStore.t("Sin álbumes guardados", "No Saved Albums", "Sem álbuns salvos"),
                    systemImage: "square.stack",
                    description: Text(userStore.t(
                        "Guarda o reproduce álbumes de YouTube Music para verlos aquí.",
                        "Save or play YouTube Music albums to see them here.",
                        "Salve ou toque álbuns do YouTube Music para vê-los aqui."
                    ))
                )
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        ListPlayActionsRow(
                            playTitle: userStore.t("Reproducir", "Play", "Tocar"),
                            shuffleTitle: userStore.t("Aleatorio", "Shuffle", "Aleatório"),
                            onShuffle: {
                                let allDisplayed = savedAlbums + recentOnly
                                if let first = allDisplayed.randomElement() {
                                    Task { @MainActor in
                                        let list = (try? await yt.fetchCollectionTracks(
                                            browseId: first.browseId,
                                            fallbackTitle: first.title,
                                            fallbackArtist: first.subtitle,
                                            fallbackCover: first.coverURL
                                        )) ?? yt.recentTracks
                                        if !list.isEmpty {
                                            player.playShuffled(list: list, applyShuffleFilter: false)
                                        }
                                    }
                                } else if !yt.recentTracks.isEmpty {
                                    player.playShuffled(list: yt.recentTracks, applyShuffleFilter: false)
                                }
                            },
                            onPlay: {
                                let allDisplayed = savedAlbums + recentOnly
                                if let first = allDisplayed.first {
                                    Task { @MainActor in
                                        let list = (try? await yt.fetchCollectionTracks(
                                            browseId: first.browseId,
                                            fallbackTitle: first.title,
                                            fallbackArtist: first.subtitle,
                                            fallbackCover: first.coverURL
                                        )) ?? yt.recentTracks
                                        if let track = list.first {
                                            player.play(track: track, in: list)
                                        }
                                    }
                                } else if let track = yt.recentTracks.first {
                                    player.play(track: track, in: yt.recentTracks)
                                }
                            }
                        )

                        if !savedAlbums.isEmpty {
                            albumSection(userStore.t("Guardados", "Saved", "Salvos"), items: savedAlbums)
                        }
                        if !recentOnly.isEmpty {
                            albumSection(userStore.t("Recientes", "Recent", "Recentes"), items: recentOnly)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .padding(.bottom, 120)
                }
                .trackDockScroll()
            }
        }
        .barHeader(userStore.t("Álbumes", "Albums", "Álbuns"), hidesOnScroll: true)
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: userStore.t("Buscar álbumes...", "Search albums...", "Buscar álbuns...")
        )
    }

    private func albumSection(_ title: String, items: [YouTubeCollectionItem]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(items) { item in
                    let zoomID = "lib_yt_\(title)_\(item.browseId)"
                    NavigationLink {
                        YouTubeCollectionView(
                            title: item.title,
                            artist: "",
                            subtitle: item.subtitle,
                            browseId: item.browseId,
                            coverURL: item.coverURL
                        )
                        .albumZoomDestination(sourceID: zoomID, in: albumZoomNS)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            CachedCoverImage(url: item.coverURL, cornerRadius: 8)
                                .aspectRatio(1, contentMode: .fit)
                            HStack(spacing: 5) {
                                Text(item.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if item.isExplicit == true {
                                    ExplicitBadge(useVibrancy: false)
                                }
                            }
                            if !item.subtitle.isEmpty {
                                Text(item.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .albumZoomSource(id: zoomID, in: albumZoomNS)
                }
            }
        }
    }
}

struct YouTubeLibrarySongsView: View {
    @EnvironmentObject private var userStore: UserStore
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var yt = YouTubeMusicService.shared
    @State private var query = ""
    @State private var trackForPlaylist: PlayableTrack?

    private var filtered: [PlayableTrack] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return yt.recentTracks }
        return yt.recentTracks.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.artist.localizedCaseInsensitiveContains(q)
                || $0.collectionTitle.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        Group {
            if yt.recentTracks.isEmpty {
                ContentUnavailableView(
                    userStore.t("Sin canciones aún", "No Songs Yet", "Sem músicas ainda"),
                    systemImage: "headphones",
                    description: Text(userStore.t(
                        "Reproduce canciones en YouTube Music para llenar tu historial aquí.",
                        "Play songs in YouTube Music to populate your list here.",
                        "Toque músicas no YouTube Music para vê-las aqui."
                    ))
                )
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                List {
                    ListPlayActionsRow(
                        playTitle: userStore.t("Reproducir", "Play", "Tocar"),
                        shuffleTitle: userStore.t("Aleatorio", "Shuffle", "Aleatório"),
                        onShuffle: { player.playShuffled(list: filtered) },
                        onPlay: { player.play(track: filtered[0], in: filtered) }
                    )
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 8, leading: 18, bottom: 10, trailing: 18))

                    ForEach(filtered) { track in
                        TrackRowView(
                            track: track,
                            showArtwork: true,
                            onAddToPlaylist: { trackForPlaylist = track },
                            onTap: { player.play(track: track, in: filtered) }
                        )
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 18, bottom: 6, trailing: 14))
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 78 }
                        .alignmentGuide(.listRowSeparatorTrailing) { d in d[.trailing] - 18 }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 110) }
                .trackDockScroll()
            }
        }
        .barHeader(userStore.t("Canciones", "Songs", "Músicas"), hidesOnScroll: true)
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: userStore.t("Buscar canciones...", "Search songs...", "Buscar músicas...")
        )
        .sheet(item: $trackForPlaylist) { track in
            PlaylistPickerSheet(track: track)
        }
    }
}

struct YouTubeLibraryFavoritesView: View {
    @EnvironmentObject private var userStore: UserStore
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var yt = YouTubeMusicService.shared
    @State private var query = ""
    @State private var trackForPlaylist: PlayableTrack?

    private var favoriteTracks: [PlayableTrack] {
        yt.recentTracks.filter { userStore.isFavorite($0.id) }
    }

    private var filtered: [PlayableTrack] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return favoriteTracks }
        return favoriteTracks.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.artist.localizedCaseInsensitiveContains(q)
                || $0.collectionTitle.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        Group {
            if favoriteTracks.isEmpty {
                ContentUnavailableView(
                    userStore.t("Sin favoritas", "No Favorites", "Sem favoritas"),
                    systemImage: "star",
                    description: Text(userStore.t(
                        "Marca canciones de YouTube Music como favoritas para verlas aquí.",
                        "Favorite YouTube Music songs to save them here.",
                        "Favorite músicas do YouTube Music para salvá-las aqui."
                    ))
                )
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                List {
                    ListPlayActionsRow(
                        playTitle: userStore.t("Reproducir", "Play", "Tocar"),
                        shuffleTitle: userStore.t("Aleatorio", "Shuffle", "Aleatório"),
                        onShuffle: { player.playShuffled(list: filtered) },
                        onPlay: { player.play(track: filtered[0], in: filtered) }
                    )
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 8, leading: 18, bottom: 10, trailing: 18))

                    ForEach(filtered) { track in
                        TrackRowView(
                            track: track,
                            showArtwork: true,
                            onAddToPlaylist: { trackForPlaylist = track },
                            onTap: { player.play(track: track, in: filtered) }
                        )
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 18, bottom: 6, trailing: 14))
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 78 }
                        .alignmentGuide(.listRowSeparatorTrailing) { d in d[.trailing] - 18 }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 110) }
                .trackDockScroll()
            }
        }
        .barHeader(userStore.t("Favoritas", "Favorites", "Favoritas"), hidesOnScroll: true)
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: userStore.t("Buscar favoritas...", "Search favorites...", "Buscar favoritas...")
        )
        .sheet(item: $trackForPlaylist) { track in
            PlaylistPickerSheet(track: track)
        }
    }
}


// MARK: - Apple Music–style Single-Song Album View for Biblioteca › Recientes
struct RecentTrackDetailView: View {
    let track: PlayableTrack

    @EnvironmentObject private var catalog: CatalogService
    @EnvironmentObject private var userStore: UserStore
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var downloader = YouTubeDirectDownloader.shared
    @State private var trackForPlaylist: PlayableTrack?

    private var matchingBabydollNode: CatalogNode? {
        guard track.code != "yt" else { return nil }
        let allNodes = catalog.albums + catalog.singlesAndEPs + catalog.collaborations
        let col = track.collectionTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for node in allNodes {
            let tracks = node.allTracksRecursive()
            if tracks.contains(where: { $0.id == track.id }) {
                return node
            }
            if !col.isEmpty && node.displayTitle.lowercased() == col {
                return node
            }
        }
        return nil
    }

    private var formattedMinutes: String {
        guard track.duration > 0 else { return "" }
        let mins = max(1, Int((track.duration / 60.0).rounded()))
        return mins == 1
            ? userStore.t("1 minuto", "1 minute", "1 minuto")
            : userStore.t("\(mins) minutos", "\(mins) minutes", "\(mins) minutos")
    }

    private var isDownloaded: Bool {
        downloader.isDownloaded(track.id)
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 16) {
                CachedCoverImage(url: track.coverURL ?? track.thumbURL, cornerRadius: 10)
                    .frame(width: 240, height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .circular))
                    .shadow(color: .black.opacity(0.28), radius: 18, x: 0, y: 10)
                    .padding(.top, 12)

                VStack(spacing: 4) {
                    Text(track.title)
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)

                    Text(track.artist)
                        .font(.title3)
                        .foregroundStyle(.secondary)

                    if let year = track.year, !year.isEmpty {
                        Text(year)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.tertiary)
                    }
                }

                // Apple Music–style action bar: Shuffle, Play, Download
                HStack(spacing: 12) {
                    Button {
                        player.playShuffled(list: [track], applyShuffleFilter: false)
                    } label: {
                        Image(systemName: "shuffle")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 48, height: 48)
                            .background(Color.primary.opacity(0.10), in: Circle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        player.play(track: track, in: [track])
                    } label: {
                        Label(userStore.t("Reproducir", "Play", "Tocar"), systemImage: "play.fill")
                            .font(.headline)
                            .foregroundStyle(Color(UIColor.systemBackground))
                            .padding(.horizontal, 28)
                            .frame(height: 48)
                            .background(Color.primary, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        if track.code == "yt" {
                            downloader.downloadAndShare(track: track)
                        } else {
                            downloader.downloadBabydollTrack(track)
                        }
                    } label: {
                        AppleMusicDownloadProgressIcon(
                            isDownloading: downloader.isDownloading(track.id),
                            isDownloaded: isDownloaded,
                            progress: downloader.progress(for: track.id) ?? 0,
                            size: 24
                        )
                        .frame(width: 48, height: 48)
                        .background(Color.primary.opacity(0.10), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 4)

                // Single track row
                VStack(spacing: 0) {
                    Divider().padding(.horizontal, 18)

                    HStack(spacing: 12) {
                        Button {
                            player.play(track: track, in: [track])
                        } label: {
                            HStack(spacing: 12) {
                                Text("1")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 20)

                                Text(track.title)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)

                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Menu {
                            TrackMenuContent(
                                track: track,
                                player: player,
                                onPlay: { player.play(track: track, in: [track]) },
                                onAddToPlaylist: { trackForPlaylist = track }
                            )
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .frame(width: 32, height: 32)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)

                    Divider().padding(.horizontal, 18)
                }
                .padding(.top, 8)

                // Metadata footer
                VStack(alignment: .leading, spacing: 4) {
                    let meta = [
                        userStore.t("1 canción", "1 song", "1 música"),
                        formattedMinutes
                    ].filter { !$0.isEmpty }.joined(separator: ", ")
                    Text(meta)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)

                // "Mostrar álbum completo" row (Apple Music style)
                if let node = matchingBabydollNode {
                    VStack(spacing: 0) {
                        Divider().padding(.horizontal, 18)
                        NavigationLink {
                            DetailView(node: node)
                        } label: {
                            HStack {
                                Text(userStore.t("Mostrar álbum completo", "Show Complete Album", "Mostrar álbum completo"))
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 14)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.horizontal, 18)
                    }
                    .padding(.top, 6)
                }
            }
            .padding(.bottom, 120)
        }
        .trackDockScroll()
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $trackForPlaylist) { tr in
            PlaylistPickerSheet(track: tr)
        }
    }
}
