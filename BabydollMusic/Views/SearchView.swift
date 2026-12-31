import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var catalog: CatalogService
    @EnvironmentObject private var userStore: UserStore
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var modeStore = AppModeStore.shared
    @ObservedObject private var yt = YouTubeMusicService.shared
    @StateObject private var browseCache = SearchBrowseCache.shared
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
    @State private var ytAlbums: [YouTubeCollectionItem] = []
    @State private var ytFilterTab: SearchFilterTab = .topResults

    private enum SearchFilterTab: CaseIterable, Identifiable {
        case topResults, artists, albums, songs
        var id: Self { self }
    }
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
                ytAlbums = []
                ytTracks = []
                ytFilterTab = .topResults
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
                ytAlbums = []
                ytTracks = []
                ytFilterTab = .topResults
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

    // MARK: - YouTube Music Browse Tiles (Apple Music-style real-artwork cards)

    @ViewBuilder
    private var youtubeBrowseTiles: some View {
        ForEach(SearchBrowseCategory.curated) { cat in
            NavigationLink {
                SearchCategoryDetailView(category: cat)
            } label: {
                youtubeCategoryTile(cat)
            }
            .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))
            .task(id: cat.id) {
                await browseCache.loadCoverIfNeeded(for: cat)
            }
        }
    }

    private func youtubeCategoryTile(_ cat: SearchBrowseCategory) -> some View {
        let title = userStore.t(cat.titleES, cat.titleEN, cat.titlePT)
        let coverURL = browseCache.coverURLs[cat.id]
        return ZStack(alignment: .bottomLeading) {
            CategoryTileArtworkView(
                url: coverURL,
                accentColor: cat.accentColor,
                secondaryColor: cat.secondaryColor,
                icon: cat.icon
            )

            LinearGradient(
                colors: [.clear, .black.opacity(0.28)],
                startPoint: UnitPoint(x: 0.5, y: 0.52),
                endPoint: .bottom
            )

            Text(title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .shadow(color: .black.opacity(0.22), radius: 3, x: 0, y: 1)
                .padding(.horizontal, 12)
                .padding(.bottom, 11)
        }
        .frame(height: 112)
        .frame(maxWidth: .infinity)
        .compositingGroup()
        .saturation(1.38)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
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
        if ytIsSearching && ytTracks.isEmpty && ytArtists.isEmpty && ytAlbums.isEmpty {
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if (ytSearchError != nil && ytTracks.isEmpty && ytArtists.isEmpty && ytAlbums.isEmpty) || (ytTracks.isEmpty && ytArtists.isEmpty && ytAlbums.isEmpty) {
            ContentUnavailableView.search(text: trimmedQuery)
        } else {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(SearchFilterTab.allCases) { tab in
                            let isSelected = ytFilterTab == tab
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    ytFilterTab = tab
                                }
                            } label: {
                                Text(filterTabTitle(tab))
                                    .font(.system(size: 14, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(isSelected ? Color.blue : Color.clear)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }

                // Unified Apple Music-style flat list (no Artistas/Canciones section headers)
                List {
                if ytFilterTab == .topResults || ytFilterTab == .artists {
                    ForEach(ytFilterTab == .artists ? ytArtists : Array(ytArtists.prefix(3))) { artist in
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

                if ytFilterTab == .topResults || ytFilterTab == .albums {
                    ForEach(ytFilterTab == .albums ? ytAlbums : Array(ytAlbums.prefix(4))) { album in
                    NavigationLink {
                        YouTubeCollectionView(
                            title: album.title,
                            artist: album.artist ?? "",
                            subtitle: album.subtitle,
                            browseId: album.browseId,
                            coverURL: album.coverURL
                        )
                        .onAppear {
                            saveRecent(trimmedQuery)
                            yt.recordRecentAlbum(album)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            CachedCoverImage(url: album.coverURL, cornerRadius: 8)
                                .frame(width: 48, height: 48)
                                .clipped()
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(album.title)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if album.isExplicit == true {
                                        ExplicitBadge(useVibrancy: false)
                                    }
                                }
                                Text(albumSubtitleText(album))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .listRowBackground(Color.clear)
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 60 }
                }

                }

                if ytFilterTab == .topResults || ytFilterTab == .songs {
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
            .listStyle(.plain)
            .scrollDismissesKeyboard(.immediately)
            .trackDockScroll()
            }
        }
    }

    private func filterTabTitle(_ tab: SearchFilterTab) -> String {
        switch tab {
        case .topResults: return userStore.t("Principales", "Top Results", "Principais")
        case .artists:    return userStore.t("Artistas", "Artists", "Artistas")
        case .albums:     return userStore.t("Álbumes", "Albums", "Álbuns")
        case .songs:      return userStore.t("Canciones", "Songs", "Músicas")
        }
    }

    private func albumSubtitleText(_ album: YouTubeCollectionItem) -> String {
        let label = userStore.t("Álbum", "Album", "Álbum")
        if let a = album.artist, !a.isEmpty {
            return "\(label) · \(a)"
        }
        if !album.subtitle.isEmpty {
            return "\(label) · \(album.subtitle)"
        }
        return label
    }

    // MARK: - Shared Recents List & Browse Tile

    private var recentsList: some View {
        let hasRichRecents = isYouTube && (!yt.followedArtists.isEmpty || !yt.recentAlbums.isEmpty)
        return VStack(alignment: .leading, spacing: 6) {
            if hasRichRecents || !activeRecents.isEmpty {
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

                    if hasRichRecents {
                        VStack(spacing: 0) {
                            ForEach(yt.followedArtists.prefix(5)) { artist in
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
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 8)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Divider()
                                    .padding(.leading, 78)
                                    .padding(.trailing, 18)
                            }

                            ForEach(yt.recentAlbums.prefix(4)) { album in
                                NavigationLink {
                                    YouTubeCollectionView(
                                        title: album.title,
                                        artist: album.artist ?? "",
                                        subtitle: album.subtitle,
                                        browseId: album.browseId,
                                        coverURL: album.coverURL
                                    )
                                } label: {
                                    HStack(spacing: 12) {
                                        CachedCoverImage(url: album.coverURL, cornerRadius: 8)
                                            .frame(width: 48, height: 48)
                                            .clipped()
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(album.title)
                                                .font(.body.weight(.medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text(albumSubtitleText(album))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 8)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Divider()
                                    .padding(.leading, 78)
                                    .padding(.trailing, 18)
                            }
                        }
                    } else {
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
            async let allTask = yt.searchAll(query: text)
            async let albumsTask = yt.searchAlbums(query: text)
            let found = try await allTask
            let albums = await albumsTask
            guard !Task.isCancelled else { return }
            ytArtists = found.artists
            ytAlbums = albums
            ytTracks = found.tracks
        } catch {
            guard !Task.isCancelled else { return }
            ytSearchError = error.localizedDescription
            ytArtists = []
            ytAlbums = []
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


// MARK: - Curated Search Categories & Real-Artwork Cache

struct SearchBrowseCategory: Identifiable, Hashable {
    let id: String
    let titleES: String
    let titleEN: String
    let titlePT: String
    let subtitleES: String
    let subtitleEN: String
    let subtitlePT: String
    let query: String
    let albumQuery: String
    let icon: String
    let accentColor: Color
    let secondaryColor: Color

    private static var currentYearString: String {
        String(Calendar.current.component(.year, from: Date()))
    }

    static let curated: [SearchBrowseCategory] = [
        SearchBrowseCategory(
            id: "dj-mixes",
            titleES: "DJ Mixes",
            titleEN: "DJ Mixes",
            titlePT: "DJ Mixes",
            subtitleES: "Sesiones electrónicas, remixes y energía continua para cualquier momento.",
            subtitleEN: "Electronic sets, remixes, and nonstop energy for any moment.",
            subtitlePT: "Sets eletrônicos, remixes e energia contínua para qualquer momento.",
            query: "dj mix electronic dance hits",
            albumQuery: "electronic dance album",
            icon: "dial.high.fill",
            accentColor: Color(red: 0.08, green: 0.78, blue: 0.48),
            secondaryColor: Color(red: 0.03, green: 0.32, blue: 0.22)
        ),
        SearchBrowseCategory(
            id: "hits",
            titleES: "Hits",
            titleEN: "Hits",
            titlePT: "Hits",
            subtitleES: "Las canciones más grandes del momento, todas en un solo lugar.",
            subtitleEN: "The biggest songs right now, all in one place.",
            subtitlePT: "As maiores músicas do momento, todas em um só lugar.",
            query: "today top hits pop songs",
            albumQuery: "pop hits album",
            icon: "sparkles",
            accentColor: Color(red: 0.92, green: 0.74, blue: 0.08),
            secondaryColor: Color(red: 0.48, green: 0.34, blue: 0.04)
        ),
        SearchBrowseCategory(
            id: "charts",
            titleES: "Éxitos",
            titleEN: "Charts",
            titlePT: "Paradas",
            subtitleES: "Lo más escuchado y los lanzamientos que están marcando tendencia.",
            subtitleEN: "The most played tracks and releases topping the charts.",
            subtitlePT: "As mais ouvidas e os lançamentos que dominam as paradas.",
            query: "global top 100 songs",
            albumQuery: "top chart albums",
            icon: "chart.bar.fill",
            accentColor: Color(red: 0.56, green: 0.58, blue: 0.10),
            secondaryColor: Color(red: 0.22, green: 0.24, blue: 0.06)
        ),
        SearchBrowseCategory(
            id: "party",
            titleES: "Fiesta",
            titleEN: "Party",
            titlePT: "Festa",
            subtitleES: "Ritmos intensos para encender la pista y subir el ánimo.",
            subtitleEN: "High-energy beats to get the room moving.",
            subtitlePT: "Batidas vibrantes para animar qualquer festa.",
            query: "party dance club hits",
            albumQuery: "dance party album",
            icon: "party.popper.fill",
            accentColor: Color(red: 0.86, green: 0.24, blue: 0.62),
            secondaryColor: Color(red: 0.36, green: 0.08, blue: 0.28)
        ),
        SearchBrowseCategory(
            id: "summer",
            titleES: "Verano",
            titleEN: "Summertime Sounds",
            titlePT: "Verão",
            subtitleES: "Sonidos frescos, sol y vibra ligera para escuchar todo el día.",
            subtitleEN: "Sun-drenched sounds and effortless vibes all day long.",
            subtitlePT: "Sons leves e ensolarados para curtir o dia todo.",
            query: "summer vibes pop hits",
            albumQuery: "summer pop album",
            icon: "sun.max.fill",
            accentColor: Color(red: 0.96, green: 0.58, blue: 0.16),
            secondaryColor: Color(red: 0.14, green: 0.48, blue: 0.72)
        ),
        SearchBrowseCategory(
            id: "best-year",
            titleES: "Lo mejor de \(currentYearString)",
            titleEN: "Best of \(currentYearString)",
            titlePT: "Melhores de \(currentYearString)",
            subtitleES: "Los discos y canciones que definieron este año en todo el mundo.",
            subtitleEN: "The albums and songs that defined this year worldwide.",
            subtitlePT: "Os álbuns e músicas que definiram este ano no mundo todo.",
            query: "best songs of \(currentYearString) pop",
            albumQuery: "best albums \(currentYearString)",
            icon: "crown.fill",
            accentColor: Color(red: 0.52, green: 0.64, blue: 0.72),
            secondaryColor: Color(red: 0.18, green: 0.24, blue: 0.30)
        ),
        SearchBrowseCategory(
            id: "fitness",
            titleES: "Fitness",
            titleEN: "Fitness",
            titlePT: "Fitness",
            subtitleES: "Desde tu primer kilómetro hasta tu mejor marca, música para cada entrenamiento.",
            subtitleEN: "From first steps to personal bests, music to fuel every workout.",
            subtitlePT: "Do aquecimento ao último treino, música para dar energia.",
            query: "workout gym running motivation hits",
            albumQuery: "workout energy music",
            icon: "figure.run",
            accentColor: Color(red: 0.66, green: 0.78, blue: 0.08),
            secondaryColor: Color(red: 0.24, green: 0.30, blue: 0.04)
        ),
        SearchBrowseCategory(
            id: "chill",
            titleES: "Chill",
            titleEN: "Chill",
            titlePT: "Chill",
            subtitleES: "Melodías suaves y atmósferas tranquilas para desconectar.",
            subtitleEN: "Soft melodies and calm atmospheres to unwind.",
            subtitlePT: "Melodias suaves e climas tranquilos para relaxar.",
            query: "chill acoustic relaxing indie",
            albumQuery: "chill ambient album",
            icon: "water.waves",
            accentColor: Color(red: 0.12, green: 0.52, blue: 0.58),
            secondaryColor: Color(red: 0.05, green: 0.20, blue: 0.24)
        ),
        SearchBrowseCategory(
            id: "urbano",
            titleES: "Urbano",
            titleEN: "Latin Urban",
            titlePT: "Urbano",
            subtitleES: "Reggaetón, trap latino y los estrenos más pegados.",
            subtitleEN: "Reggaeton, Latin trap, and the hottest releases.",
            subtitlePT: "Reggaeton, trap latino e os maiores lançamentos.",
            query: "reggaeton latino urbano hits",
            albumQuery: "reggaeton urbano album",
            icon: "flame.fill",
            accentColor: Color(red: 0.18, green: 0.44, blue: 0.88),
            secondaryColor: Color(red: 0.08, green: 0.16, blue: 0.40)
        ),
        SearchBrowseCategory(
            id: "pop",
            titleES: "Pop",
            titleEN: "Pop",
            titlePT: "Pop",
            subtitleES: "Estrellas globales, coros pegajosos y producciones impecables.",
            subtitleEN: "Global stars, huge choruses, and standout production.",
            subtitlePT: "Estrelas globais, refrões marcantes e grandes produções.",
            query: "pop superstars essentials",
            albumQuery: "pop album essentials",
            icon: "star.fill",
            accentColor: Color(red: 0.88, green: 0.16, blue: 0.30),
            secondaryColor: Color(red: 0.38, green: 0.06, blue: 0.16)
        ),
        SearchBrowseCategory(
            id: "rnb",
            titleES: "R&B / Soul",
            titleEN: "R&B / Soul",
            titlePT: "R&B / Soul",
            subtitleES: "Voces con alma, groove aterciopelado y clásicos modernos.",
            subtitleEN: "Soulful vocals, smooth grooves, and modern classics.",
            subtitlePT: "Vozes marcantes, groove suave e clássicos modernos.",
            query: "r&b soul essentials",
            albumQuery: "r&b soul album",
            icon: "waveform",
            accentColor: Color(red: 0.86, green: 0.46, blue: 0.16),
            secondaryColor: Color(red: 0.40, green: 0.18, blue: 0.06)
        ),
        SearchBrowseCategory(
            id: "indie",
            titleES: "Indie",
            titleEN: "Indie",
            titlePT: "Indie",
            subtitleES: "Guitarras alternativas, pop alternativo y nuevas voces.",
            subtitleEN: "Alternative guitars, bedroom pop, and emerging voices.",
            subtitlePT: "Guitarras alternativas, pop indie e novas vozes.",
            query: "indie pop alternative essentials",
            albumQuery: "indie alternative album",
            icon: "guitars.fill",
            accentColor: Color(red: 0.48, green: 0.28, blue: 0.80),
            secondaryColor: Color(red: 0.20, green: 0.10, blue: 0.38)
        ),
        SearchBrowseCategory(
            id: "hip-hop",
            titleES: "Hip-Hop",
            titleEN: "Hip-Hop",
            titlePT: "Hip-Hop",
            subtitleES: "Barras, beats pesados y los lanzamientos clave del rap.",
            subtitleEN: "Bars, heavy beats, and the essential rap releases.",
            subtitlePT: "Rimas, batidas fortes e os principais lançamentos do rap.",
            query: "hip hop rap hits essentials",
            albumQuery: "hip hop rap album",
            icon: "mic.fill",
            accentColor: Color(red: 0.78, green: 0.18, blue: 0.16),
            secondaryColor: Color(red: 0.30, green: 0.06, blue: 0.08)
        ),
        SearchBrowseCategory(
            id: "rock",
            titleES: "Rock",
            titleEN: "Rock",
            titlePT: "Rock",
            subtitleES: "Clásicos inolvidables y guitarras que nunca pasan de moda.",
            subtitleEN: "Timeless anthems and guitars that never fade.",
            subtitlePT: "Clássicos inesquecíveis e guitarras marcantes.",
            query: "rock classics alternative hits",
            albumQuery: "rock album essentials",
            icon: "bolt.fill",
            accentColor: Color(red: 0.62, green: 0.14, blue: 0.24),
            secondaryColor: Color(red: 0.20, green: 0.06, blue: 0.10)
        ),
        SearchBrowseCategory(
            id: "romance",
            titleES: "Baladas",
            titleEN: "Romance",
            titlePT: "Românticas",
            subtitleES: "Canciones intensas y melodías hechas para dedicar.",
            subtitleEN: "Heartfelt songs and slow melodies made to share.",
            subtitlePT: "Canções apaixonadas e melodias para ouvir a dois.",
            query: "baladas romanticas love songs",
            albumQuery: "romantic ballads album",
            icon: "heart.fill",
            accentColor: Color(red: 0.90, green: 0.32, blue: 0.46),
            secondaryColor: Color(red: 0.40, green: 0.10, blue: 0.20)
        ),
        SearchBrowseCategory(
            id: "electronic",
            titleES: "Electrónica",
            titleEN: "Electronic",
            titlePT: "Eletrônica",
            subtitleES: "House, synth y drops brillantes para la pista.",
            subtitleEN: "House, synths, and sparkling drops for the floor.",
            subtitlePT: "House, sintetizadores e batidas para a pista.",
            query: "electronic house edm hits",
            albumQuery: "electronic house album",
            icon: "waveform.path.ecg",
            accentColor: Color(red: 0.06, green: 0.68, blue: 0.86),
            secondaryColor: Color(red: 0.04, green: 0.26, blue: 0.40)
        ),
        SearchBrowseCategory(
            id: "tropical",
            titleES: "Tropical",
            titleEN: "Tropical",
            titlePT: "Tropical",
            subtitleES: "Salsa, merengue y ritmos calientes con sabor latino.",
            subtitleEN: "Salsa, merengue, and warm Latin rhythms.",
            subtitlePT: "Salsa, ritmos quentes e clássicos latinos.",
            query: "salsa bachata tropical hits",
            albumQuery: "salsa tropical album",
            icon: "music.quarternote.3",
            accentColor: Color(red: 0.94, green: 0.42, blue: 0.12),
            secondaryColor: Color(red: 0.42, green: 0.16, blue: 0.04)
        ),
        SearchBrowseCategory(
            id: "kpop",
            titleES: "K-Pop",
            titleEN: "K-Pop",
            titlePT: "K-Pop",
            subtitleES: "Coreografías, pop global y los estrenos más recientes de Corea.",
            subtitleEN: "Global pop and the freshest releases straight from Korea.",
            subtitlePT: "Pop global e os maiores lançamentos da Coreia.",
            query: "kpop hits top songs",
            albumQuery: "kpop album essentials",
            icon: "sparkles.tv.fill",
            accentColor: Color(red: 0.72, green: 0.26, blue: 0.88),
            secondaryColor: Color(red: 0.30, green: 0.08, blue: 0.42)
        ),
        SearchBrowseCategory(
            id: "focus",
            titleES: "Enfoque",
            titleEN: "Focus",
            titlePT: "Foco",
            subtitleES: "Lo-fi, piano e instrumentales para estudiar o trabajar sin distraerte.",
            subtitleEN: "Lo-fi, piano, and instrumentals for deep work and study.",
            subtitlePT: "Lo-fi, piano e instrumentais para estudar ou trabalhar.",
            query: "lofi chill instrumental study focus",
            albumQuery: "instrumental piano study album",
            icon: "headphones",
            accentColor: Color(red: 0.24, green: 0.58, blue: 0.46),
            secondaryColor: Color(red: 0.10, green: 0.24, blue: 0.20)
        ),
        SearchBrowseCategory(
            id: "late-night",
            titleES: "Noche",
            titleEN: "Late Night",
            titlePT: "Noite",
            subtitleES: "Sonidos oscuros, suaves y envolventes para después de medianoche.",
            subtitleEN: "Moody, lush tracks tailored for after midnight.",
            subtitlePT: "Sons suaves e envolventes para depois da meia-noite.",
            query: "late night vibes moody r&b pop",
            albumQuery: "late night moody album",
            icon: "moon.stars.fill",
            accentColor: Color(red: 0.28, green: 0.26, blue: 0.74),
            secondaryColor: Color(red: 0.10, green: 0.08, blue: 0.28)
        )
    ]
}

@MainActor
final class SearchBrowseCache: ObservableObject {
    static let shared = SearchBrowseCache()

    struct Payload {
        let artists: [YouTubeArtistRef]
        let albums: [YouTubeCollectionItem]
        let tracks: [PlayableTrack]
    }

    @Published private(set) var coverURLs: [String: URL] = [:]
    private var payloads: [String: Payload] = [:]
    private var loadingCovers = Set<String>()
    private let coverDefaultsKey = "bm_search_cat_covers_v1"
    private let coverTimestampKey = "bm_search_cat_covers_ts_v1"
    private let coverTTL: TimeInterval = 24 * 60 * 60
    private var coverTimestamps: [String: TimeInterval] = [:]

    private init() {
        if let saved = UserDefaults.standard.dictionary(forKey: coverDefaultsKey) as? [String: String] {
            var restored: [String: URL] = [:]
            for (k, v) in saved {
                if let url = URL(string: v) {
                    restored[k] = url
                }
            }
            self.coverURLs = restored
        }
        if let ts = UserDefaults.standard.dictionary(forKey: coverTimestampKey) as? [String: TimeInterval] {
            self.coverTimestamps = ts
        }
    }

    func cachedPayload(for categoryID: String) -> Payload? {
        payloads[categoryID]
    }

    private func saveCoverCache() {
        var dict: [String: String] = [:]
        for (k, v) in coverURLs { dict[k] = v.absoluteString }
        UserDefaults.standard.set(dict, forKey: coverDefaultsKey)
        UserDefaults.standard.set(coverTimestamps, forKey: coverTimestampKey)
    }

    func loadCoverIfNeeded(for category: SearchBrowseCategory) async {
        let now = Date().timeIntervalSince1970
        let lastUpdated = coverTimestamps[category.id] ?? 0
        let isFresh = (coverURLs[category.id] != nil) && ((now - lastUpdated) < coverTTL)
        guard !isFresh, !loadingCovers.contains(category.id) else { return }
        loadingCovers.insert(category.id)
        defer { loadingCovers.remove(category.id) }

        do {
            let result = try await YouTubeMusicService.shared.searchAll(query: category.query)
            if let artURL = result.tracks.compactMap { $0.coverURL ?? $0.thumbURL }.first
                ?? result.artists.first(where: { $0.avatarURL != nil })?.avatarURL {
                coverURLs[category.id] = artURL
                coverTimestamps[category.id] = Date().timeIntervalSince1970
                saveCoverCache()
            }
        } catch {
            // Silently keep vibrant gradient fallback until next attempt
        }
    }

    func loadCategory(_ category: SearchBrowseCategory, force: Bool = false) async -> Payload? {
        if !force, let cached = payloads[category.id] {
            return cached
        }
        do {
            async let allTask = YouTubeMusicService.shared.searchAll(query: category.query)
            async let albumsTask = YouTubeMusicService.shared.searchAlbums(query: category.albumQuery, limit: 14)
            let found = try await allTask
            let albums = await albumsTask
            let payload = Payload(artists: found.artists, albums: albums, tracks: found.tracks)
            payloads[category.id] = payload
            if coverURLs[category.id] == nil,
               let artURL = albums.first(where: { $0.coverURL != nil })?.coverURL
                ?? found.tracks.compactMap { $0.coverURL ?? $0.thumbURL }.first {
                coverURLs[category.id] = artURL
                coverTimestamps[category.id] = Date().timeIntervalSince1970
                saveCoverCache()
            }
            return payload
        } catch {
            return nil
        }
    }
}

private struct CategoryTileArtworkView: View {
    let url: URL?
    let accentColor: Color
    let secondaryColor: Color
    let icon: String

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [accentColor, secondaryColor],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .grayscale(1.0)
                    .contrast(1.08)
                    .brightness(0.14)
                    .colorMultiply(accentColor)
                    .overlay(Rectangle().fill(accentColor).opacity(0.14).blendMode(.plusLighter))
                    .clipped()
                    .transition(.opacity)
            } else {
                Image(systemName: icon)
                    .font(.system(size: 44, weight: .bold))
                    .foregroundStyle(.white.opacity(0.18))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 12)
                    .padding(.trailing, 14)
            }
        }
        .clipped()
        .task(id: url?.absoluteString) {
            guard let url else {
                image = nil
                return
            }
            if let hit = ImageCache.shared.image(for: url) {
                image = hit
                return
            }
            let loaded = await ImageCache.shared.load(url: url)
            if !Task.isCancelled, let loaded {
                withAnimation(.easeInOut(duration: 0.22)) {
                    image = loaded
                }
            }
        }
    }
}

struct SearchCategoryDetailView: View {
    let category: SearchBrowseCategory

    @EnvironmentObject private var userStore: UserStore
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var yt = YouTubeMusicService.shared
    @ObservedObject private var browseCache = SearchBrowseCache.shared

    @State private var artists: [YouTubeArtistRef] = []
    @State private var albums: [YouTubeCollectionItem] = []
    @State private var tracks: [PlayableTrack] = []
    @State private var isLoading = false
    @State private var hasLoadedOnce = false
    @State private var trackForPlaylist: PlayableTrack?

    private func albumSubtitleLine(_ album: YouTubeCollectionItem) -> String {
        if let artist = album.artist, !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return artist
        }
        return album.subtitle
    }

    private var titleText: String {
        userStore.t(category.titleES, category.titleEN, category.titlePT)
    }

    private var subtitleText: String {
        userStore.t(category.subtitleES, category.subtitleEN, category.subtitlePT)
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 26) {
                headerSection

                if isLoading && tracks.isEmpty && albums.isEmpty {
                    ProgressView()
                        .controlSize(.large)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 60)
                } else if hasLoadedOnce && tracks.isEmpty && albums.isEmpty && artists.isEmpty {
                    ContentUnavailableView {
                        Label(
                            userStore.t("No se pudo cargar esta categoría", "Couldn't load this category", "Não foi possível carregar"),
                            systemImage: "wifi.exclamationmark"
                        )
                    } description: {
                        Text(userStore.t(
                            "Revisa tu conexión e inténtalo de nuevo.",
                            "Check your connection and try again.",
                            "Verifique sua conexão e tente novamente."
                        ))
                    } actions: {
                        Button(userStore.t("Reintentar", "Retry", "Tentar novamente")) {
                            Task { await load(force: true) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 36)
                } else {
                    if !albums.isEmpty {
                        featuredHeroShelf
                    }
                    if albums.count > 4 {
                        albumsShelf
                    }
                    if !tracks.isEmpty {
                        songsSection
                    }
                    if !artists.isEmpty {
                        artistsShelf
                    }
                }
            }
            .padding(.bottom, 40)
        }
        .trackDockScroll()
        .background(
            LinearGradient(
                colors: [
                    category.accentColor.opacity(0.28),
                    category.secondaryColor.opacity(0.14),
                    Color(.systemBackground)
                ],
                startPoint: .top,
                endPoint: UnitPoint(x: 0.5, y: 0.42)
            )
            .ignoresSafeArea()
        )
        .navigationTitle(titleText)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $trackForPlaylist) { track in
            PlaylistPickerSheet(track: track)
        }
        .task(id: category.id) {
            if let cached = browseCache.cachedPayload(for: category.id) {
                artists = cached.artists
                albums = cached.albums
                tracks = cached.tracks
                hasLoadedOnce = true
            } else {
                await load(force: false)
            }
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(titleText)
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(.primary)
            Text(subtitleText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
    }

    private var featuredHeroShelf: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(userStore.t("Destacados", "Featured", "Destaques"))
                .font(.system(size: 20, weight: .bold))
                .padding(.horizontal, 18)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(albums.prefix(4)) { album in
                        NavigationLink {
                            YouTubeCollectionView(
                                title: album.title,
                                artist: album.artist ?? "",
                                subtitle: album.subtitle,
                                browseId: album.browseId,
                                coverURL: album.coverURL
                            )
                            .onAppear { yt.recordRecentAlbum(album) }
                        } label: {
                            ZStack(alignment: .bottomLeading) {
                                CachedCoverImage(url: album.coverURL, cornerRadius: 16)
                                    .frame(width: 304, height: 192)
                                    .clipped()

                                LinearGradient(
                                    colors: [.clear, .black.opacity(0.72)],
                                    startPoint: UnitPoint(x: 0.5, y: 0.45),
                                    endPoint: .bottom
                                )

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 5) {
                                        Text(album.title)
                                            .font(.system(size: 16, weight: .bold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        if album.isExplicit == true {
                                            ExplicitBadge(useVibrancy: true)
                                        }
                                    }
                                    Text(albumSubtitleLine(album))
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.82))
                                        .lineLimit(1)
                                }
                                .padding(14)
                            }
                            .frame(width: 304, height: 192)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.97))
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private var albumsShelf: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(userStore.t("Álbumes y EPs", "Albums & EPs", "Álbuns e EPs"))
                .font(.system(size: 20, weight: .bold))
                .padding(.horizontal, 18)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(albums.dropFirst(4)) { album in
                        NavigationLink {
                            YouTubeCollectionView(
                                title: album.title,
                                artist: album.artist ?? "",
                                subtitle: album.subtitle,
                                browseId: album.browseId,
                                coverURL: album.coverURL
                            )
                            .onAppear { yt.recordRecentAlbum(album) }
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                CachedCoverImage(url: album.coverURL, cornerRadius: 12)
                                    .frame(width: 156, height: 156)
                                    .clipped()
                                HStack(spacing: 4) {
                                    Text(album.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if album.isExplicit == true {
                                        ExplicitBadge(useVibrancy: false)
                                    }
                                }
                                Text(albumSubtitleLine(album))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 156, alignment: .leading)
                        }
                        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.97))
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private var songsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(userStore.t("Canciones populares", "Top Songs", "Músicas populares"))
                .font(.system(size: 20, weight: .bold))
                .padding(.horizontal, 18)

            VStack(spacing: 0) {
                ForEach(Array(tracks.prefix(15).enumerated()), id: \.offset) { index, track in
                    TrackRowView(
                        track: track,
                        showArtwork: true,
                        onAddToPlaylist: { trackForPlaylist = track },
                        onTap: {
                            yt.recordRecentTrack(track)
                            player.play(track: track, in: tracks)
                        }
                    )
                    .padding(.horizontal, 18)
                    .padding(.vertical, 6)

                    if index < min(tracks.count, 15) - 1 {
                        Divider()
                            .padding(.leading, 93)
                            .padding(.trailing, 18)
                    }
                }
            }
        }
    }

    private var artistsShelf: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(userStore.t("Artistas destacados", "Featured Artists", "Artistas em destaque"))
                .font(.system(size: 20, weight: .bold))
                .padding(.horizontal, 18)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 16) {
                    ForEach(artists.prefix(10)) { artist in
                        NavigationLink {
                            YouTubeArtistView(
                                artistName: artist.name,
                                browseId: artist.browseId,
                                fallbackAvatarURL: artist.avatarURL
                            )
                        } label: {
                            VStack(spacing: 8) {
                                ArtistAvatarImage(artistName: artist.name, fallbackURL: artist.avatarURL, cornerRadius: 44)
                                    .frame(width: 88, height: 88)
                                    .clipShape(Circle())
                                Text(artist.name)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(width: 92)
                        }
                        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.96))
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private func load(force: Bool) async {
        isLoading = true
        defer {
            isLoading = false
            hasLoadedOnce = true
        }
        if let payload = await browseCache.loadCategory(category, force: force) {
            artists = payload.artists
            albums = payload.albums
            tracks = payload.tracks
        }
    }
}
