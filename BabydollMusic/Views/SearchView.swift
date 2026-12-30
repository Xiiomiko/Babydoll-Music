import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var catalog: CatalogService
    @EnvironmentObject private var userStore: UserStore
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var modeStore = AppModeStore.shared
    @ObservedObject private var yt = YouTubeMusicService.shared
    @Environment(\.openURL) private var openURL

    enum SearchScope: Hashable {
        case catalog
        case library
    }

    @Namespace private var albumZoomNS
    @State private var query = ""
    @State private var searching = false
    @StateObject private var voice = VoiceSearch()
    @State private var scope: SearchScope = .catalog
    @State private var trackForPlaylist: PlayableTrack?
    @State private var recentSearches: [String] = UserDefaults.standard.stringArray(forKey: "bm_recent_searches") ?? []

    // YouTube Music search state (used ONLY when modeStore.mode == .youtube)
    @State private var ytArtists: [YouTubeArtistRef] = []
    @State private var ytTracks: [PlayableTrack] = []
    @State private var ytIsSearching = false
    @State private var ytSearchError: String?
    @State private var ytSearchTask: Task<Void, Never>?

    private var isYouTube: Bool {
        modeStore.mode == .youtube
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var activeRecents: [String] {
        isYouTube ? yt.recentSearches : recentSearches
    }

    private var matchingCollections: [CatalogNode] {
        guard !isYouTube, scope == .catalog, !trimmedQuery.isEmpty else { return [] }
        return catalog.allCollections().filter {
            $0.displayTitle.localizedCaseInsensitiveContains(trimmedQuery)
                || ($0.year?.localizedCaseInsensitiveContains(trimmedQuery) ?? false)
        }
    }

    private var matchingTracks: [PlayableTrack] {
        guard !isYouTube, !trimmedQuery.isEmpty else { return [] }
        let source: [PlayableTrack]
        switch scope {
        case .catalog:
            source = catalog.allTracks
        case .library:
            var seen = Set<String>()
            var lib: [PlayableTrack] = []
            for t in catalog.allTracks where userStore.isFavorite(t.id) {
                if seen.insert(t.id).inserted { lib.append(t) }
            }
            for pl in userStore.playlists {
                for id in pl.trackIDs {
                    if let t = catalog.allTracks.first(where: { $0.id == id }), seen.insert(t.id).inserted {
                        lib.append(t)
                    }
                }
            }
            source = lib
        }
        return Array(source.filter {
            $0.title.localizedCaseInsensitiveContains(trimmedQuery)
                || $0.artist.localizedCaseInsensitiveContains(trimmedQuery)
                || $0.collectionTitle.localizedCaseInsensitiveContains(trimmedQuery)
        }.prefix(80))
    }

    private var ytLibraryArtists: [YouTubeArtistRef] {
        guard isYouTube, scope == .library else { return [] }
        if trimmedQuery.isEmpty { return Array(yt.followedArtists.prefix(30)) }
        return yt.followedArtists.filter {
            $0.name.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private var ytLibraryAlbums: [YouTubeCollectionItem] {
        guard isYouTube, scope == .library else { return [] }
        let source = yt.favoriteAlbums
        if trimmedQuery.isEmpty { return Array(source.prefix(20)) }
        return source.filter {
            $0.title.localizedCaseInsensitiveContains(trimmedQuery)
                || $0.subtitle.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private var ytLibraryTracks: [PlayableTrack] {
        guard isYouTube, scope == .library else { return [] }
        var seen = Set<String>()
        var combined: [PlayableTrack] = []
        for t in yt.recentTracks {
            if seen.insert(t.id).inserted { combined.append(t) }
        }
        if trimmedQuery.isEmpty { return Array(combined.prefix(30)) }
        return combined.filter {
            $0.title.localizedCaseInsensitiveContains(trimmedQuery)
                || $0.artist.localizedCaseInsensitiveContains(trimmedQuery)
                || $0.collectionTitle.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private var babydollLibraryTracks: [PlayableTrack] {
        guard !isYouTube, scope == .library else { return [] }
        var seen = Set<String>()
        var lib: [PlayableTrack] = []
        for t in catalog.allTracks where userStore.isFavorite(t.id) {
            if seen.insert(t.id).inserted { lib.append(t) }
        }
        for pl in userStore.playlists {
            for id in pl.trackIDs {
                if let t = catalog.allTracks.first(where: { $0.id == id }), seen.insert(t.id).inserted {
                    lib.append(t)
                }
            }
        }
        if trimmedQuery.isEmpty { return Array(lib.prefix(40)) }
        return Array(lib.filter {
            $0.title.localizedCaseInsensitiveContains(trimmedQuery)
                || $0.artist.localizedCaseInsensitiveContains(trimmedQuery)
                || $0.collectionTitle.localizedCaseInsensitiveContains(trimmedQuery)
        }.prefix(80))
    }

    private var babydollLibraryCollections: [CatalogNode] {
        guard !isYouTube, scope == .library else { return [] }
        let favs = catalog.allCollections().filter { userStore.isFavoriteAlbum($0.id) }
        if trimmedQuery.isEmpty { return Array(favs.prefix(20)) }
        return favs.filter {
            $0.displayTitle.localizedCaseInsensitiveContains(trimmedQuery)
                || ($0.year?.localizedCaseInsensitiveContains(trimmedQuery) ?? false)
        }
    }

    private var matchingVideos: [VideoNode] {
        guard !isYouTube, scope == .catalog, !trimmedQuery.isEmpty else { return [] }
        return catalog.videos.filter {
            $0.title.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private let browseColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        Group {
            if scope == .library && (searching || !trimmedQuery.isEmpty) {
                libraryScopeList
            } else if trimmedQuery.isEmpty && searching {
                ScrollView(showsIndicators: false) {
                    recentsList
                }
                .contentMargins(.top, 16, for: .scrollContent)
                .scrollDismissesKeyboard(.immediately)
            } else if trimmedQuery.isEmpty {
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        VStack(alignment: .leading, spacing: 12) {
                            LazyVGrid(columns: browseColumns, spacing: 12) {
                                if isYouTube {
                                    youtubeBrowseTiles
                                } else {
                                    babydollBrowseTiles
                                }
                            }
                            .padding(.horizontal, 18)
                        }
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                    // Deja un poco de recorrido para que iOS pueda esconder "Buscar"
                    .containerRelativeFrame(.vertical, alignment: .top) { height, _ in height + 80 }
                }
                .trackDockScroll()
            } else if isYouTube {
                youtubeResultsContent
            } else if matchingCollections.isEmpty && matchingTracks.isEmpty && matchingVideos.isEmpty {
                ContentUnavailableView.search(text: trimmedQuery)
            } else {
                babydollResultsList
            }
        }
        // Mismo encabezado y mismo comportamiento que Inicio: se esconde al bajar.
        .barHeader(userStore.t("Buscar", "Search", "Buscar"), hidesOnScroll: true)
        .searchable(
            text: $query,
            isPresented: $searching,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: scope == .library
                ? userStore.t("Buscar en tu biblioteca...", "Search your library...", "Buscar na sua biblioteca...")
                : userStore.t("Artistas, álbumes, canciones...", "Artists, albums, songs...", "Artistas, álbuns, músicas...")
        )
        .searchScopes($scope, activation: .onSearchPresentation) {
            Text(userStore.t("Catálogo", "Catalog", "Catálogo")).tag(SearchScope.catalog)
            Text(userStore.t("Tu biblioteca", "Your Library", "Sua biblioteca")).tag(SearchScope.library)
        }
        .onSubmit(of: .search) {
            saveRecent(trimmedQuery)
            if isYouTube {
                triggerYouTubeSearch(trimmedQuery)
            }
        }
        .onChange(of: query) { _, newValue in
            guard isYouTube else { return }
            ytSearchTask?.cancel()
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                ytArtists = []
                ytTracks = []
                ytSearchError = nil
                ytIsSearching = false
                return
            }
            ytSearchTask = Task {
                try? await Task.sleep(nanoseconds: 320_000_000)
                guard !Task.isCancelled else { return }
                await performYouTubeSearch(trimmed)
            }
        }
        .onChange(of: modeStore.mode) { _, newMode in
            ytSearchTask?.cancel()
            if newMode == .youtube && !trimmedQuery.isEmpty {
                triggerYouTubeSearch(trimmedQuery)
            } else if newMode == .babydoll {
                ytArtists = []
                ytTracks = []
                ytSearchError = nil
                ytIsSearching = false
            }
        }
        .background(
            SearchBarExtras(
                hasText: !query.isEmpty,
                listening: voice.isListening
            ) {
                searching = true
                voice.toggle(locale: userStore.t("es-ES", "en-US", "pt-BR")) { query = $0 }
            }
            .frame(width: 0, height: 0)
        )
        .onDisappear {
            voice.stop()
            ytSearchTask?.cancel()
        }
        .sheet(item: $trackForPlaylist) { track in
            PlaylistPickerSheet(track: track)
        }
    }

    // MARK: - Babydoll Original Browse Tiles (100% intact)

    @ViewBuilder
    private var babydollBrowseTiles: some View {
        NavigationLink {
            CollectionGridView(
                title: userStore.t("Álbumes", "Albums", "Álbuns"),
                items: catalog.albums
            )
        } label: {
            browseTile(
                title: userStore.t("Álbumes", "Albums", "Álbuns"),
                icon: "square.stack.fill",
                cover: catalog.albums.first?.cardCoverURL,
                colors: [Color(red: 0.72, green: 0.24, blue: 0.42), Color(red: 0.34, green: 0.12, blue: 0.28)]
            )
        }
        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))

        NavigationLink {
            AllSongsListView()
        } label: {
            browseTile(
                title: userStore.t("Canciones", "Songs", "Músicas"),
                icon: "music.note",
                cover: catalog.albums.last?.cardCoverURL,
                colors: [Color(red: 0.18, green: 0.42, blue: 0.76), Color(red: 0.08, green: 0.18, blue: 0.42)]
            )
        }
        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))

        NavigationLink {
            CollectionGridView(
                title: userStore.t("Sencillos y EPs", "Singles & EPs", "Singles e EPs"),
                items: catalog.singlesAndEPs
            )
        } label: {
            browseTile(
                title: userStore.t("Sencillos y EPs", "Singles & EPs", "Singles e EPs"),
                icon: "opticaldisc.fill",
                cover: catalog.singlesAndEPs.first?.cardCoverURL,
                colors: [Color(red: 0.56, green: 0.28, blue: 0.72), Color(red: 0.24, green: 0.12, blue: 0.38)]
            )
        }
        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))

        NavigationLink {
            FavoritesListView()
        } label: {
            browseTile(
                title: userStore.t("Favoritas", "Favorites", "Favoritas"),
                icon: "star.fill",
                colors: [Color(red: 0.80, green: 0.52, blue: 0.16), Color(red: 0.44, green: 0.22, blue: 0.08)]
            )
        }
        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))

        if !catalog.collaborations.isEmpty {
            NavigationLink {
                CollectionGridView(
                    title: userStore.t("Colaboraciones", "Collaborations", "Colaborações"),
                    items: catalog.collaborations
                )
            } label: {
                browseTile(
                    title: userStore.t("Colaboraciones", "Collaborations", "Colaborações"),
                    icon: "person.2.fill",
                    cover: catalog.collaborations.first?.cardCoverURL,
                    colors: [Color(red: 0.16, green: 0.54, blue: 0.52), Color(red: 0.08, green: 0.26, blue: 0.30)]
                )
            }
            .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))
        }

        if !catalog.videos.isEmpty {
            NavigationLink {
                VideosListView()
            } label: {
                browseTile(
                    title: userStore.t("Videos", "Videos", "Vídeos"),
                    icon: "play.rectangle.fill",
                    cover: catalog.videos.first?.bestCoverURL,
                    colors: [Color(red: 0.68, green: 0.22, blue: 0.26), Color(red: 0.32, green: 0.09, blue: 0.14)]
                )
            }
            .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))
        }
    }

    // MARK: - YouTube Music Browse Tiles (exact same browseTile component)

    @ViewBuilder
    private var youtubeBrowseTiles: some View {
        let categories: [(title: String, icon: String, query: String, colors: [Color])] = [
            (userStore.t("Pop Hits", "Pop Hits", "Pop Hits"), "sparkles", "pop hits top songs", [Color(red: 0.72, green: 0.24, blue: 0.42), Color(red: 0.34, green: 0.12, blue: 0.28)]),
            (userStore.t("Urbano", "Urban", "Urbano"), "flame.fill", "reggaeton urbano top hits", [Color(red: 0.18, green: 0.42, blue: 0.76), Color(red: 0.08, green: 0.18, blue: 0.42)]),
            (userStore.t("Baladas", "Ballads", "Baladas"), "heart.fill", "baladas romanticas", [Color(red: 0.56, green: 0.28, blue: 0.72), Color(red: 0.24, green: 0.12, blue: 0.38)]),
            ("R&B / Soul", "waveform", "r&b soul essentials", [Color(red: 0.80, green: 0.52, blue: 0.16), Color(red: 0.44, green: 0.22, blue: 0.08)]),
            ("Indie", "guitars.fill", "indie pop essentials", [Color(red: 0.16, green: 0.54, blue: 0.52), Color(red: 0.08, green: 0.26, blue: 0.30)]),
            (userStore.t("Energía", "Workout", "Energia"), "bolt.fill", "workout energy music", [Color(red: 0.68, green: 0.22, blue: 0.26), Color(red: 0.32, green: 0.09, blue: 0.14)])
        ]
        ForEach(categories, id: \.title) { cat in
            Button {
                searching = true
                query = cat.query
                saveRecent(cat.query)
                triggerYouTubeSearch(cat.query)
            } label: {
                browseTile(title: cat.title, icon: cat.icon, colors: cat.colors)
            }
            .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))
        }
    }

    private func searchSectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.white)
            .textCase(nil)
    }

    // MARK: - Results Lists

    private var babydollResultsList: some View {
        List {
            if !matchingCollections.isEmpty {
                Section(header: searchSectionHeader(userStore.t("Colecciones", "Collections", "Coleções"))) {
                    ForEach(matchingCollections) { node in
                        let zoomID = "search_bd_\(node.id)"
                        NavigationLink {
                            DetailView(node: node)
                                .onAppear { saveRecent(trimmedQuery) }
                                .albumZoomDestination(sourceID: zoomID, in: albumZoomNS)
                        } label: {
                            HStack(spacing: 12) {
                                CachedCoverImage(url: node.thumbCoverURL ?? node.cardCoverURL, cornerRadius: 8)
                                    .frame(width: 48, height: 48)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(node.displayTitle)
                                        .font(.body.weight(.medium))
                                        .lineLimit(1)
                                    if let year = node.year, !year.isEmpty {
                                        Text(year)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .albumZoomSource(id: zoomID, in: albumZoomNS)
                        .listRowBackground(Color.clear)
                    }
                }
            }

            if !matchingTracks.isEmpty {
                Section(header: searchSectionHeader(userStore.t("Canciones", "Songs", "Músicas"))) {
                    ForEach(matchingTracks) { track in
                        TrackRowView(
                            track: track,
                            showArtwork: true,
                            onAddToPlaylist: { trackForPlaylist = track },
                            onTap: {
                                saveRecent(trimmedQuery)
                                player.play(track: track, in: matchingTracks)
                            }
                        )
                        .listRowBackground(Color.clear)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 60 }
                    }
                }
            }

            if !matchingVideos.isEmpty {
                Section(header: searchSectionHeader(userStore.t("Videos", "Videos", "Vídeos"))) {
                    ForEach(matchingVideos) { video in
                        Button {
                            saveRecent(trimmedQuery)
                            if let url = video.telegramURL { openURL(url) }
                        } label: {
                            HStack(spacing: 12) {
                                CachedCoverImage(url: video.bestCoverURL, cornerRadius: 8, placeholderIcon: "film")
                                    .frame(width: 64, height: 36)
                                Text(video.title)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "arrow.up.right.square")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .listRowBackground(Color.clear)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
        .trackDockScroll()
    }

    @ViewBuilder
    private var libraryScopeList: some View {
        if isYouTube {
            if ytLibraryArtists.isEmpty && ytLibraryAlbums.isEmpty && ytLibraryTracks.isEmpty {
                ContentUnavailableView(
                    userStore.t("Tu biblioteca está vacía", "Your library is empty", "Sua biblioteca está vazia"),
                    systemImage: "music.note.list",
                    description: Text(userStore.t(
                        "Sigue artistas o guarda álbumes en YouTube Music para encontrarlos aquí.",
                        "Follow artists or save albums in YouTube Music to find them here.",
                        "Siga artistas ou salve álbuns no YouTube Music para encontrá-los aqui."
                    ))
                )
            } else {
                List {
                    if !ytLibraryArtists.isEmpty {
                        Section(header: searchSectionHeader(userStore.t("Artistas seguidos", "Followed Artists", "Artistas seguidos"))) {
                            ForEach(ytLibraryArtists) { artist in
                                NavigationLink {
                                    YouTubeArtistView(
                                        artistName: artist.name,
                                        browseId: artist.browseId,
                                        fallbackAvatarURL: artist.avatarURL
                                    )
                                } label: {
                                    HStack(spacing: 12) {
                                        ArtistAvatarImage(artistName: artist.name, fallbackURL: artist.avatarURL, cornerRadius: 24)
                                            .frame(width: 48, height: 48)
                                            .clipShape(Circle())
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(artist.name)
                                                .font(.body.weight(.medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text(userStore.t("Artista", "Artist", "Artista"))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .listRowBackground(Color.clear)
                                .alignmentGuide(.listRowSeparatorLeading) { _ in 60 }
                            }
                        }
                    }

                    if !ytLibraryAlbums.isEmpty {
                        Section(header: searchSectionHeader(userStore.t("Álbumes guardados", "Saved Albums", "Álbuns salvos"))) {
                            ForEach(ytLibraryAlbums) { album in
                                let zoomID = "search_yt_lib_\(album.browseId)"
                                NavigationLink {
                                    YouTubeCollectionView(
                                        title: album.title,
                                        artist: "",
                                        subtitle: album.subtitle,
                                        browseId: album.browseId,
                                        coverURL: album.coverURL
                                    )
                                    .albumZoomDestination(sourceID: zoomID, in: albumZoomNS)
                                } label: {
                                    HStack(spacing: 12) {
                                        CachedCoverImage(url: album.coverURL, cornerRadius: 8)
                                            .frame(width: 48, height: 48)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(album.title)
                                                .font(.body.weight(.medium))
                                                .lineLimit(1)
                                            if !album.subtitle.isEmpty {
                                                Text(album.subtitle)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                    }
                                }
                                .albumZoomSource(id: zoomID, in: albumZoomNS)
                                .listRowBackground(Color.clear)
                                .alignmentGuide(.listRowSeparatorLeading) { _ in 60 }
                            }
                        }
                    }

                    if !ytLibraryTracks.isEmpty {
                        Section(header: searchSectionHeader(userStore.t("Escuchadas recientemente", "Recently Played", "Ouvidas recentemente"))) {
                            ForEach(ytLibraryTracks) { track in
                                TrackRowView(
                                    track: track,
                                    showArtwork: true,
                                    onAddToPlaylist: { trackForPlaylist = track },
                                    onTap: {
                                        player.play(track: track, in: ytLibraryTracks)
                                    }
                                )
                                .listRowBackground(Color.clear)
                                .alignmentGuide(.listRowSeparatorLeading) { _ in 60 }
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.immediately)
            }
        } else {
            if babydollLibraryCollections.isEmpty && babydollLibraryTracks.isEmpty {
                ContentUnavailableView(
                    userStore.t("Tu biblioteca está vacía", "Your library is empty", "Sua biblioteca está vazia"),
                    systemImage: "heart",
                    description: Text(userStore.t(
                        "Marca canciones o álbumes como favoritos para verlos y filtrarlos aquí.",
                        "Favorite songs or albums to browse and filter them here.",
                        "Favorite músicas ou álbuns para vê-los e filtrá-los aqui."
                    ))
                )
            } else {
                List {
                    if !babydollLibraryCollections.isEmpty {
                        Section(header: searchSectionHeader(userStore.t("Álbumes favoritos", "Favorite Albums", "Álbuns favoritos"))) {
                            ForEach(babydollLibraryCollections) { node in
                                let zoomID = "search_bd_lib_\(node.id)"
                                NavigationLink {
                                    DetailView(node: node)
                                        .albumZoomDestination(sourceID: zoomID, in: albumZoomNS)
                                } label: {
                                    HStack(spacing: 12) {
                                        CachedCoverImage(url: node.thumbCoverURL ?? node.cardCoverURL, cornerRadius: 8)
                                            .frame(width: 48, height: 48)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(node.displayTitle)
                                                .font(.body.weight(.medium))
                                                .lineLimit(1)
                                            if let year = node.year, !year.isEmpty {
                                                Text(year)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                }
                                .albumZoomSource(id: zoomID, in: albumZoomNS)
                                .listRowBackground(Color.clear)
                                .alignmentGuide(.listRowSeparatorLeading) { _ in 60 }
                            }
                        }
                    }

                    if !babydollLibraryTracks.isEmpty {
                        Section(header: searchSectionHeader(userStore.t("Favoritas y playlists", "Favorites & Playlists", "Favoritas e playlists"))) {
                            ForEach(babydollLibraryTracks) { track in
                                TrackRowView(
                                    track: track,
                                    showArtwork: true,
                                    onAddToPlaylist: { trackForPlaylist = track },
                                    onTap: {
                                        player.play(track: track, in: babydollLibraryTracks)
                                    }
                                )
                                .listRowBackground(Color.clear)
                                .alignmentGuide(.listRowSeparatorLeading) { _ in 60 }
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.immediately)
            }
        }
    }

    @ViewBuilder
    private var youtubeResultsContent: some View {
        if ytIsSearching && ytTracks.isEmpty && ytArtists.isEmpty {
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if (ytSearchError != nil && ytTracks.isEmpty && ytArtists.isEmpty) || (ytTracks.isEmpty && ytArtists.isEmpty) {
            ContentUnavailableView.search(text: trimmedQuery)
        } else {
            List {
                if !ytArtists.isEmpty {
                    Section(header: searchSectionHeader(userStore.t("Artistas", "Artists", "Artistas"))) {
                        ForEach(ytArtists) { artist in
                            NavigationLink {
                                YouTubeArtistView(
                                    artistName: artist.name,
                                    browseId: artist.browseId,
                                    fallbackAvatarURL: artist.avatarURL
                                )
                                .onAppear { saveRecent(trimmedQuery) }
                            } label: {
                                HStack(spacing: 12) {
                                    ArtistAvatarImage(artistName: artist.name, fallbackURL: artist.avatarURL, cornerRadius: 24)
                                        .frame(width: 48, height: 48)
                                        .clipShape(Circle())
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(artist.name)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(userStore.t("Artista", "Artist", "Artista"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .listRowBackground(Color.clear)
                            .alignmentGuide(.listRowSeparatorLeading) { _ in 60 }
                        }
                    }
                }

                if !ytTracks.isEmpty {
                    Section(header: searchSectionHeader(userStore.t("Canciones", "Songs", "Músicas"))) {
                        ForEach(ytTracks) { track in
                            TrackRowView(
                                track: track,
                                showArtwork: true,
                                onAddToPlaylist: { trackForPlaylist = track },
                                onTap: {
                                    saveRecent(trimmedQuery)
                                    yt.recordRecentTrack(track)
                                    player.play(track: track, in: ytTracks)
                                }
                            )
                            .listRowBackground(Color.clear)
                            .alignmentGuide(.listRowSeparatorLeading) { _ in 60 }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.immediately)
            .trackDockScroll()
        }
    }

    // MARK: - Shared Recents List & Browse Tile

    private var recentsList: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !activeRecents.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(userStore.t("Búsquedas recientes", "Recent Searches", "Buscas recentes"))
                            .font(.system(size: 18, weight: .bold))
                            .inspectableLayout(id: "search.recent_title", label: "Buscar · Recientes", screen: "Buscar")
                        Spacer()
                        Button(userStore.t("Borrar", "Clear", "Limpar")) {
                            if isYouTube {
                                yt.clearRecentSearches()
                            } else {
                                recentSearches.removeAll()
                                UserDefaults.standard.removeObject(forKey: "bm_recent_searches")
                            }
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.red)
                        .inspectableLayout(id: "search.clear_btn", label: "Buscar · Borrar", screen: "Buscar")
                    }
                    .padding(.horizontal, 18)

                    VStack(spacing: 0) {
                        ForEach(activeRecents, id: \.self) { item in
                            Button {
                                query = item
                                if isYouTube {
                                    triggerYouTubeSearch(item)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "clock")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 24)
                                    Text(item)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: "arrow.up.left")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 11)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) {
                                    removeRecent(item)
                                } label: {
                                    Label {
                                        Text(userStore.t("Eliminar", "Remove", "Remover"))
                                    } icon: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 14, weight: .medium))
                                    }
                                    .foregroundStyle(.red)
                                }
                                .tint(.red)
                            }
                            Divider()
                                .padding(.leading, 54)
                                .padding(.trailing, 18)
                        }
                    }
                }
            }
        }
    }

    private func browseTile(title: String, icon: String, cover: URL? = nil, colors: [Color]) -> some View {
        colors[0]
            .frame(height: 95)
            .overlay(alignment: .trailing) {
                if let cover {
                    CachedCoverImage(url: cover, cornerRadius: 0)
                        .frame(width: 95, height: 95)
                        .grayscale(1)
                        .brightness(0.12)
                        .colorMultiply(colors[0])
                        .mask(LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .center))
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 46, weight: .bold))
                        .foregroundStyle(.black.opacity(0.28))
                        .padding(.trailing, 16)
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .padding(12)
            }
            .compositingGroup()
            .saturation(1.4)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Helpers

    private func triggerYouTubeSearch(_ text: String) {
        ytSearchTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        ytSearchTask = Task { await performYouTubeSearch(trimmed) }
    }

    private func performYouTubeSearch(_ text: String) async {
        ytIsSearching = true
        ytSearchError = nil
        defer { ytIsSearching = false }
        do {
            let found = try await yt.searchAll(query: text)
            guard !Task.isCancelled else { return }
            ytArtists = found.artists
            ytTracks = found.tracks
        } catch {
            guard !Task.isCancelled else { return }
            ytSearchError = error.localizedDescription
            ytArtists = []
            ytTracks = []
        }
    }

    private func saveRecent(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if isYouTube {
            yt.recordSearch(clean)
            return
        }
        recentSearches.removeAll { $0.caseInsensitiveCompare(clean) == .orderedSame }
        recentSearches.insert(clean, at: 0)
        if recentSearches.count > 12 {
            recentSearches = Array(recentSearches.prefix(12))
        }
        UserDefaults.standard.set(recentSearches, forKey: "bm_recent_searches")
    }

    private func removeRecent(_ text: String) {
        if isYouTube {
            yt.removeRecentSearch(text)
            return
        }
        recentSearches.removeAll { $0 == text }
        UserDefaults.standard.set(recentSearches, forKey: "bm_recent_searches")
    }
}
