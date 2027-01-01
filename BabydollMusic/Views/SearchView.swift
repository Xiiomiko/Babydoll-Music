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
    @State private var ytHasSubmittedSearch = false
    @State private var ytSuggestions: [String] = []
    @State private var ytSongsContinuation: String?
    @State private var ytIsLoadingMore = false
    @State private var ytVideos: [PlayableTrack] = []
    @State private var suppressNextSubmitReset = false

    private enum SearchTopResultItem: Identifiable {
        case artist(YouTubeArtistRef)
        case album(YouTubeCollectionItem)
        case track(PlayableTrack)
        case video(PlayableTrack)

        var id: String {
            switch self {
            case .artist(let a): return "artist:\(a.browseId ?? a.name.lowercased())"
            case .album(let alb): return "album:\(alb.browseId)"
            case .track(let t): return "track:\(t.id)"
            case .video(let v): return "video:\(v.id)"
            }
        }
    }

    private var unifiedTopResults: [SearchTopResultItem] {
        let qNorm = trimmedQuery
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
        let verifiedKeys = Set(ytArtists.map {
            $0.name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
        })

        var candidates: [(item: SearchTopResultItem, score: Int, order: Int)] = []
        var order = 0

        func matchScore(title: String, artist: String) -> Int {
            let t = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
            let a = artist.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
            var s = 0
            if !qNorm.isEmpty {
                if t == qNorm { s += 120 }
                else if t.hasPrefix(qNorm) { s += 65 }
                else if t.contains(qNorm) { s += 30 }
                if a == qNorm { s += 100 }
                else if a.hasPrefix(qNorm) { s += 45 }
                else if a.contains(qNorm) { s += 20 }
            }
            s += yt.tasteScore(forArtist: artist, verifiedArtistNames: verifiedKeys)
            return s
        }

        let artistSource = ytHasSubmittedSearch ? ytArtists : Array(ytArtists.prefix(3))
        let albumSource = ytHasSubmittedSearch ? ytAlbums : Array(ytAlbums.prefix(4))
        let trackSource = ytHasSubmittedSearch ? ytTracks : Array(ytTracks.prefix(5))
        let videoSource = ytHasSubmittedSearch ? ytVideos : Array(ytVideos.prefix(2))

        for (i, artist) in artistSource.enumerated() {
            let s = matchScore(title: artist.name, artist: artist.name) + max(0, 18 - i * 3)
            candidates.append((.artist(artist), s, order))
            order += 1
        }
        for (i, album) in albumSource.enumerated() {
            let s = matchScore(title: album.title, artist: album.artist ?? "") + max(0, 20 - i * 2)
            candidates.append((.album(album), s, order))
            order += 1
        }
        for (i, track) in trackSource.enumerated() {
            let s = matchScore(title: track.title, artist: track.artist) + max(0, 22 - i * 2)
            candidates.append((.track(track), s, order))
            order += 1
        }
        for (i, video) in videoSource.enumerated() {
            let s = matchScore(title: video.title, artist: video.artist) + max(0, 14 - i * 2)
            candidates.append((.video(video), s, order))
            order += 1
        }

        return candidates.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.order < rhs.order
        }.map(\.item)
    }

    private enum SearchFilterTab: CaseIterable, Identifiable {
        case topResults, artists, albums, songs, videos
        var id: Self { self }
    }
    @State private var ytIsSearching = false
    @State private var ytSearchGeneration: Int = 0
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
            $0.displayTitle.localizedStandardContains(trimmedQuery)
                || ($0.year?.localizedStandardContains(trimmedQuery) ?? false)
        }
    }

    private var matchingTracks: [PlayableTrack] {
        guard !isYouTube, !trimmedQuery.isEmpty else { return [] }
        let candidates: [PlayableTrack]?
        switch scope {
        case .catalog:
            candidates = nil
        case .library:
            var seen = Set<String>()
            var lib: [PlayableTrack] = []
            for t in catalog.allTracks where userStore.isFavorite(t.id) {
                if seen.insert(t.id).inserted { lib.append(t) }
            }
            for pl in userStore.playlists {
                for id in pl.trackIDs {
                    if let t = catalog.tracksByID[id], seen.insert(t.id).inserted {
                        lib.append(t)
                    }
                }
            }
            candidates = lib
        }
        return catalog.searchTracks(
            query: trimmedQuery,
            candidates: candidates,
            isFavorite: { userStore.isFavorite($0) },
            playCount: { userStore.playCounts[$0] ?? 0 },
            limit: 80
        )
    }

    private var ytLibraryArtists: [YouTubeArtistRef] {
        guard isYouTube, scope == .library else { return [] }
        if trimmedQuery.isEmpty { return Array(yt.followedArtists.prefix(30)) }
        return yt.followedArtists.filter {
            $0.name.localizedStandardContains(trimmedQuery)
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
                    .padding(.bottom, 120)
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
            if !ytHasSubmittedSearch {
                Text(userStore.t("Catálogo", "Catalog", "Catálogo")).tag(SearchScope.catalog)
                Text(userStore.t("Tu biblioteca", "Your Library", "Sua biblioteca")).tag(SearchScope.library)
            }
        }
        .onSubmit(of: .search) {
            saveRecent(trimmedQuery)
            if isYouTube {
                ytHasSubmittedSearch = !trimmedQuery.isEmpty
                ytFilterTab = .topResults
                triggerYouTubeSearch(trimmedQuery)
            }
        }
        .onChange(of: query) { _, newValue in
            guard isYouTube else { return }
            ytSearchTask?.cancel()
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if suppressNextSubmitReset {
                suppressNextSubmitReset = false
            } else {
                ytHasSubmittedSearch = false
                ytFilterTab = .topResults
            }
            if trimmed.isEmpty {
                ytArtists = []
                ytAlbums = []
                ytTracks = []
                ytSuggestions = []
                ytSongsContinuation = nil
                ytIsLoadingMore = false
                ytVideos = []
                ytFilterTab = .topResults
                ytHasSubmittedSearch = false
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
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .circular))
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
                                CachedCoverImage(url: node.thumbCoverURL ?? node.cardCoverURL, cornerRadius: 6)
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
                                CachedCoverImage(url: video.bestCoverURL, cornerRadius: 6, placeholderIcon: "film")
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
                                        CachedCoverImage(url: album.coverURL, cornerRadius: 6)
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
                                        CachedCoverImage(url: node.thumbCoverURL ?? node.cardCoverURL, cornerRadius: 6)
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
            // Unified Apple Music-style flat list with identical row geometry & typography across
            // artists, albums, and songs. Filter pills only appear after pressing Enter/Search.
            List {
                // Filter pills inside the List so there is no permanent .bar fog and the blue pill stays crisp;
                // nativeTopEdge() blur only appears once the user starts scrolling (matches Biblioteca).
                if ytHasSubmittedSearch {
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
                        .padding(.top, 4)
                        .padding(.bottom, 8)
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }

                // Live magnifying-glass suggestions while typing (matches Apple Music)
                if !ytHasSubmittedSearch && !ytSuggestions.isEmpty {
                    ForEach(Array(ytSuggestions.enumerated()), id: \.element) { index, suggestion in
                        Button {
                            suppressNextSubmitReset = true
                            ytHasSubmittedSearch = true
                            ytFilterTab = .topResults
                            query = suggestion
                            saveRecent(suggestion)
                            triggerYouTubeSearch(suggestion)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 16, weight: .regular))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24)
                                Text(suggestion)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(index == 0 ? .hidden : .visible, edges: .top)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 36 }
                    }
                }

                let activeTab: SearchFilterTab = ytHasSubmittedSearch ? ytFilterTab : .topResults

                if activeTab == .topResults {
                    let displayItems = ytHasSubmittedSearch ? unifiedTopResults : Array(unifiedTopResults.prefix(5))
                    ForEach(displayItems) { item in
                        switch item {
                        case .artist(let artist):
                            searchArtistRow(artist)
                        case .album(let album):
                            searchAlbumRow(album)
                        case .track(let track):
                            searchTrackRow(track, queue: ytTracks)
                        case .video(let video):
                            searchVideoRow(video, queue: ytVideos)
                        }
                    }

                    // Apple Music-style "Show All Results" button while typing
                    if !ytHasSubmittedSearch && !trimmedQuery.isEmpty {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            saveRecent(trimmedQuery)
                            withAnimation(.easeInOut(duration: 0.18)) {
                                ytHasSubmittedSearch = true
                                ytFilterTab = .topResults
                            }
                        } label: {
                            Text(userStore.t(
                                "Mostrar todos los resultados",
                                "Show All Results",
                                "Mostrar todos os resultados"
                            ))
                            .font(.body.weight(.medium))
                            .foregroundStyle(Color.blue)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                    }
                } else if activeTab == .artists {
                    ForEach(ytArtists) { artist in
                        searchArtistRow(artist)
                    }
                } else if activeTab == .albums {
                    ForEach(ytAlbums) { album in
                        searchAlbumRow(album)
                    }
                } else if activeTab == .songs {
                    ForEach(ytTracks) { track in
                        searchTrackRow(track, queue: ytTracks)
                    }
                } else {
                    ForEach(ytVideos) { video in
                        searchVideoRow(video, queue: ytVideos)
                    }
                }

                // Real pagination button when more songs exist from YouTube Music
                if ytHasSubmittedSearch && (activeTab == .topResults || activeTab == .songs), ytSongsContinuation != nil {
                    Button {
                        loadMoreYouTubeSongs()
                    } label: {
                        HStack(spacing: 10) {
                            if ytIsLoadingMore {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(userStore.t(
                                "Cargar más canciones",
                                "Show More Songs",
                                "Carregar mais músicas"
                            ))
                            .font(.body.weight(.medium))
                            .foregroundStyle(Color.blue)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(ytIsLoadingMore)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .nativeTopEdge()
            .trackDockScroll()
        }
    }

    // MARK: - Unified Search Result Rows (exact same artwork size, font & spacing)

    private func searchArtistRow(_ artist: YouTubeArtistRef) -> some View {
        NavigationLink {
            YouTubeArtistView(
                artistName: artist.name,
                browseId: artist.browseId,
                fallbackAvatarURL: artist.avatarURL
            )
            .onAppear { yt.recordRecentSearchArtist(artist) }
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
                        .lineLimit(1)
                }
            }
        }
        .listRowBackground(Color.clear)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 60 }
    }

    private func searchAlbumRow(_ album: YouTubeCollectionItem) -> some View {
        NavigationLink {
            YouTubeCollectionView(
                title: album.title,
                artist: album.artist ?? "",
                subtitle: album.subtitle,
                browseId: album.browseId,
                coverURL: album.coverURL
            )
            .onAppear {
                yt.recordRecentAlbum(album)
                yt.recordRecentSearchAlbum(album)
            }
        } label: {
            HStack(spacing: 12) {
                CachedCoverImage(url: album.coverURL, cornerRadius: 6)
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

    private func searchTrackRow(_ track: PlayableTrack, queue: [PlayableTrack]) -> some View {
        HStack(spacing: 12) {
            CachedCoverImage(url: track.coverURL ?? track.thumbURL, cornerRadius: 6)
                .frame(width: 48, height: 48)
                .clipped()
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(track.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if track.isExplicit == true {
                        ExplicitBadge(useVibrancy: false)
                    }
                }
                Text("\(userStore.t("Canción", "Song", "Música")) · \(track.artist)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .overlay {
                    Menu {
                        TrackMenuContent(
                            track: track,
                            player: player,
                            onPlay: {
                                yt.recordRecentTrack(track)
                                yt.recordRecentSearchTrack(track)
                                player.play(track: track, in: queue)
                            },
                            onAddToPlaylist: { trackForPlaylist = track },
                            onRemoveFromPlaylist: nil
                        )
                    } label: {
                        Color.clear
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .menuOrder(.fixed)
                    .tint(.primary)
                }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            yt.recordRecentTrack(track)
            yt.recordRecentSearchTrack(track)
            player.play(track: track, in: queue)
        }
        .contextMenu {
            TrackMenuContent(
                track: track,
                player: player,
                onPlay: {
                    yt.recordRecentTrack(track)
                    yt.recordRecentSearchTrack(track)
                    player.play(track: track, in: queue)
                },
                onAddToPlaylist: { trackForPlaylist = track },
                onRemoveFromPlaylist: nil
            )
        }
        .listRowBackground(Color.clear)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 60 }
    }

    private func searchVideoRow(_ video: PlayableTrack, queue: [PlayableTrack]) -> some View {
        HStack(spacing: 12) {
            CachedCoverImage(url: video.coverURL ?? video.thumbURL, cornerRadius: 6)
                .frame(width: 86, height: 48)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(video.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if video.isExplicit == true {
                        ExplicitBadge(useVibrancy: false)
                    }
                }
                Text("\(userStore.t("Video musical", "Music Video", "Videoclipe")) · \(video.artist)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .overlay {
                    Menu {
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
                        if let url = video.shareableURL {
                            Button {
                                openURL(url)
                            } label: {
                                Label(
                                    userStore.t("Abrir en YouTube Music", "Open in YouTube Music", "Abrir no YouTube Music"),
                                    systemImage: "play.rectangle"
                                )
                            }
                        }
                        TrackMenuContent(
                            track: video,
                            player: player,
                            onPlay: {
                                yt.recordRecentTrack(video)
                                yt.recordRecentSearchTrack(video)
                                player.play(track: video, in: queue)
                            },
                            onAddToPlaylist: { trackForPlaylist = video },
                            onRemoveFromPlaylist: nil
                        )
                    } label: {
                        Color.clear
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .menuOrder(.fixed)
                    .tint(.primary)
                }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            yt.recordRecentTrack(video)
            yt.recordRecentSearchTrack(video)
            player.play(track: video, in: queue)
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
            if let url = video.shareableURL {
                Button {
                    openURL(url)
                } label: {
                    Label(
                        userStore.t("Abrir en YouTube Music", "Open in YouTube Music", "Abrir no YouTube Music"),
                        systemImage: "play.rectangle"
                    )
                }
            }
        }
        .listRowBackground(Color.clear)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 98 }
    }

    private func filterTabTitle(_ tab: SearchFilterTab) -> String {
        switch tab {
        case .topResults: return userStore.t("Principales", "Top Results", "Principais")
        case .artists:    return userStore.t("Artistas", "Artists", "Artistas")
        case .albums:     return userStore.t("Álbumes", "Albums", "Álbuns")
        case .songs:      return userStore.t("Canciones", "Songs", "Músicas")
        case .videos:     return userStore.t("Videos", "Videos", "Vídeos")
        }
    }

    private func albumSubtitleText(_ album: YouTubeCollectionItem) -> String {
        let label = userStore.t("Álbum", "Album", "Álbum")
        let sub = album.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let subLower = sub.lowercased()
        let alreadyTyped = subLower.hasPrefix("álbum") || subLower.hasPrefix("album")
            || subLower.hasPrefix("single") || subLower.hasPrefix("ep")
        if alreadyTyped && !sub.isEmpty {
            return sub
        }
        if let a = album.artist, !a.isEmpty {
            return "\(label) · \(a)"
        }
        if !sub.isEmpty {
            return "\(label) · \(sub)"
        }
        return label
    }

    // MARK: - Shared Recents List & Browse Tile

    private var recentsList: some View {
        let hasUnifiedRecents = isYouTube && !yt.recentSearchItems.isEmpty
        return VStack(alignment: .leading, spacing: 6) {
            if hasUnifiedRecents || !activeRecents.isEmpty {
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

                    if hasUnifiedRecents {
                        VStack(spacing: 0) {
                            ForEach(yt.recentSearchItems) { entry in
                                recentSearchEntryRow(entry)
                            }
                        }
                    } else {
                        VStack(spacing: 0) {
                            ForEach(activeRecents, id: \.self) { item in
                                Button {
                                    if isYouTube {
                                        suppressNextSubmitReset = true
                                        ytHasSubmittedSearch = true
                                        ytFilterTab = .topResults
                                    }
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

    @ViewBuilder
    private func recentSearchEntryRow(_ entry: YouTubeRecentSearchEntry) -> some View {
        switch entry {
        case .artist(let artist):
            NavigationLink {
                YouTubeArtistView(
                    artistName: artist.name,
                    browseId: artist.browseId,
                    fallbackAvatarURL: artist.avatarURL
                )
                .onAppear { yt.recordRecentSearchArtist(artist) }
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
            .contextMenu { recentEntryDeleteButton(entry) }
            Divider()
                .padding(.leading, 78)
                .padding(.trailing, 18)

        case .album(let album):
            NavigationLink {
                YouTubeCollectionView(
                    title: album.title,
                    artist: album.artist ?? "",
                    subtitle: album.subtitle,
                    browseId: album.browseId,
                    coverURL: album.coverURL
                )
                .onAppear {
                    yt.recordRecentAlbum(album)
                    yt.recordRecentSearchAlbum(album)
                }
            } label: {
                HStack(spacing: 12) {
                    CachedCoverImage(url: album.coverURL, cornerRadius: 6)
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
            .contextMenu { recentEntryDeleteButton(entry) }
            Divider()
                .padding(.leading, 78)
                .padding(.trailing, 18)

        case .track(let track):
            Button {
                yt.recordRecentTrack(track)
                yt.recordRecentSearchTrack(track)
                player.play(track: track, in: [track])
            } label: {
                HStack(spacing: 12) {
                    CachedCoverImage(url: track.coverURL ?? track.thumbURL, cornerRadius: 6)
                        .frame(width: 48, height: 48)
                        .clipped()
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(track.title)
                                .font(.body.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if track.isExplicit == true {
                                ExplicitBadge(useVibrancy: false)
                            }
                        }
                        Text("\(userStore.t("Canción", "Song", "Música")) · \(track.artist)")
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
            .contextMenu { recentEntryDeleteButton(entry) }
            Divider()
                .padding(.leading, 78)
                .padding(.trailing, 18)

        case .query(let item):
            Button {
                suppressNextSubmitReset = true
                ytHasSubmittedSearch = true
                ytFilterTab = .topResults
                query = item
                yt.recordSearch(item)
                triggerYouTubeSearch(item)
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
            .contextMenu { recentEntryDeleteButton(entry) }
            Divider()
                .padding(.leading, 54)
                .padding(.trailing, 18)
        }
    }

    private func recentEntryDeleteButton(_ entry: YouTubeRecentSearchEntry) -> some View {
        Button(role: .destructive) {
            yt.removeRecentSearchEntry(entry)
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
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .circular))
    }

    // MARK: - Helpers

    private func triggerYouTubeSearch(_ text: String) {
        ytSearchTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        ytSearchTask = Task { await performYouTubeSearch(trimmed) }
    }

    private func performYouTubeSearch(_ text: String) async {
        ytSearchGeneration &+= 1
        let gen = ytSearchGeneration
        ytIsSearching = true
        ytSearchError = nil
        defer {
            if gen == ytSearchGeneration {
                ytIsSearching = false
            }
        }
        do {
            async let allTask = yt.searchAll(query: text)
            async let albumsTask = yt.searchAlbums(query: text, limit: 10)
            async let suggTask = yt.fetchSearchSuggestions(query: text, limit: 3)
            async let videosTask = yt.searchVideos(query: text, limit: 12)
            let found = try await allTask
            let albums = await albumsTask
            let suggestions = await suggTask
            let videos = await videosTask
            guard !Task.isCancelled, gen == ytSearchGeneration else { return }
            ytArtists = found.artists
            ytAlbums = albums
            ytTracks = found.tracks
            ytSuggestions = suggestions
            ytVideos = videos
            ytSongsContinuation = found.songsContinuation
        } catch {
            guard !Task.isCancelled, gen == ytSearchGeneration else { return }
            ytSearchError = error.localizedDescription
            ytArtists = []
            ytAlbums = []
            ytTracks = []
        }
    }

    private func loadMoreYouTubeSongs() {
        guard !ytIsLoadingMore, let token = ytSongsContinuation else { return }
        let q = trimmedQuery
        ytIsLoadingMore = true
        Task {
            let result = await yt.fetchMoreSearchSongs(continuation: token, query: q)
            ytIsLoadingMore = false
            guard q == trimmedQuery else { return }
            var existing = Set(ytTracks.map(\.id))
            let newOnes = result.tracks.filter { existing.insert($0.id).inserted }
            ytTracks.append(contentsOf: newOnes)
            ytSongsContinuation = newOnes.isEmpty ? nil : result.nextContinuation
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
    let seedArtists: [String]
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
            query: "Calvin Harris",
            albumQuery: "Fred again",
            seedArtists: ["Calvin Harris", "Fred again..", "Disclosure", "KAYTRANADA", "Peggy Gou", "David Guetta", "Tiësto"],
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
            query: "Sabrina Carpenter",
            albumQuery: "Ariana Grande",
            seedArtists: ["Bruno Mars", "Tate McRae", "The Weeknd", "Sabrina Carpenter", "Dua Lipa", "Lady Gaga", "Benson Boone", "SZA", "Kendrick Lamar", "Charli xcx"],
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
            query: "Bad Bunny",
            albumQuery: "The Weeknd",
            seedArtists: ["Bad Bunny", "Rosé", "Lady Gaga", "The Weeknd", "Kendrick Lamar", "Karol G", "Sabrina Carpenter", "Travis Scott", "SZA", "Billie Eilish"],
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
            query: "Charli xcx",
            albumQuery: "Dua Lipa",
            seedArtists: ["Charli xcx", "Dua Lipa", "Calvin Harris", "Bad Bunny", "Rauw Alejandro", "Beyoncé", "Troye Sivan"],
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
            query: "Dua Lipa",
            albumQuery: "Karol G",
            seedArtists: ["Dua Lipa", "Karol G", "Sabrina Carpenter", "Tyla", "Harry Styles", "Feid", "Doja Cat"],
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
            query: "Ariana Grande",
            albumQuery: "Olivia Rodrigo",
            seedArtists: ["Kendrick Lamar", "Chappell Roan", "Lady Gaga", "Bad Bunny", "Tate McRae", "SZA", "Tyler, The Creator", "Charli xcx", "Sabrina Carpenter", "Billie Eilish"],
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
            query: "Travis Scott",
            albumQuery: "Drake",
            seedArtists: ["Travis Scott", "Drake", "Kendrick Lamar", "Eminem", "Dua Lipa", "Fred again..", "David Guetta"],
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
            query: "Cigarettes After Sex",
            albumQuery: "Clairo",
            seedArtists: ["Cigarettes After Sex", "Clairo", "Lana Del Rey", "Frank Ocean", "Men I Trust", "Kali Uchis", "Beabadoobee"],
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
            query: "Bad Bunny",
            albumQuery: "Feid",
            seedArtists: ["Bad Bunny", "Feid", "Karol G", "Rauw Alejandro", "ROSALÍA", "Myke Towers", "Eladio Carrión", "Young Miko"],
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
            query: "Ariana Grande",
            albumQuery: "Olivia Rodrigo",
            seedArtists: ["Ariana Grande", "Olivia Rodrigo", "Taylor Swift", "Gracie Abrams", "Chappell Roan", "Dua Lipa", "Tate McRae", "Charli xcx", "Sabrina Carpenter", "Troye Sivan"],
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
            query: "SZA",
            albumQuery: "Frank Ocean",
            seedArtists: ["SZA", "Frank Ocean", "Summer Walker", "Daniel Caesar", "Brent Faiyaz", "Kali Uchis", "Olivia Dean", "Victoria Monét"],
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
            query: "Tame Impala",
            albumQuery: "Arctic Monkeys",
            seedArtists: ["Tame Impala", "Arctic Monkeys", "The Neighbourhood", "Clairo", "Mitski", "Laufey", "Phoebe Bridgers", "Beabadoobee"],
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
            query: "Kendrick Lamar",
            albumQuery: "Tyler, The Creator",
            seedArtists: ["Kendrick Lamar", "Tyler, The Creator", "Travis Scott", "Drake", "J. Cole", "Future", "Playboi Carti", "A$AP Rocky"],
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
            query: "Radiohead",
            albumQuery: "Fleetwood Mac",
            seedArtists: ["Radiohead", "Fleetwood Mac", "Arctic Monkeys", "Nirvana", "The Strokes", "Paramore", "Queen", "Coldplay"],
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
            query: "Adele",
            albumQuery: "Lana Del Rey",
            seedArtists: ["Adele", "Lana Del Rey", "Sam Smith", "Luis Miguel", "Natalia Lafourcade", "Bruno Mars", "Hozier", "Laufey"],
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
            query: "Daft Punk",
            albumQuery: "Justice",
            seedArtists: ["Daft Punk", "Justice", "Disclosure", "RÜFÜS DU SOL", "Fred again..", "Kaytranada", "ODESZA", "Peggy Gou"],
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
            query: "Marc Anthony",
            albumQuery: "Romeo Santos",
            seedArtists: ["Marc Anthony", "Romeo Santos", "Juan Luis Guerra", "Carlos Vives", "Aventura", "Celia Cruz", "Rubén Blades"],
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
            query: "NewJeans",
            albumQuery: "BLACKPINK",
            seedArtists: ["NewJeans", "BLACKPINK", "LE SSERAFIM", "aespa", "TWICE", "BTS", "JENNIE", "Stray Kids"],
            icon: "sparkles.tv.fill",
            accentColor: Color(red: 0.72, green: 0.26, blue: 0.88),
            secondaryColor: Color(red: 0.30, green: 0.08, blue: 0.42)
        ),
        SearchBrowseCategory(
            id: "focus",
            titleES: "Enfoque",
            titleEN: "Focus",
            titlePT: "Foco",
            subtitleES: "Piano, ambient e instrumentales para estudiar o trabajar sin distraerte.",
            subtitleEN: "Piano, ambient, and instrumentals for deep work and study.",
            subtitlePT: "Piano, ambient e instrumentais para estudar ou trabalhar.",
            query: "Ludovico Einaudi",
            albumQuery: "Max Richter",
            seedArtists: ["Ludovico Einaudi", "Max Richter", "Nils Frahm", "Ólafur Arnalds", "Brian Eno", "Ryuichi Sakamoto"],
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
            query: "The Weeknd",
            albumQuery: "Frank Ocean",
            seedArtists: ["The Weeknd", "Frank Ocean", "Cigarettes After Sex", "Brent Faiyaz", "SZA", "Lana Del Rey", "FKA twigs"],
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
    private var inFlightCoverArtistKeys = Set<String>()
    private let coverDefaultsKey = "bm_search_cat_covers_v4"
    private let coverTimestampKey = "bm_search_cat_covers_ts_v4"
    private let coverArtistsDefaultsKey = "bm_search_cat_cover_artists_v4"
    private let coverTTL: TimeInterval = 24 * 60 * 60
    private var coverTimestamps: [String: TimeInterval] = [:]
    private var coverArtistKeys: [String: String] = [:]
    /// Artists whose YouTube Music avatar has pillarboxed/white sidebars or looks poor tinted.
    private let excludedCoverArtistKeys: Set<String> = ["billieeilish"]

    private static func normalizedKey(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
    }

    private init() {
        if let savedArtists = UserDefaults.standard.dictionary(forKey: coverArtistsDefaultsKey) as? [String: String] {
            self.coverArtistKeys = savedArtists
        }
        if let saved = UserDefaults.standard.dictionary(forKey: coverDefaultsKey) as? [String: String] {
            var restored: [String: URL] = [:]
            var usedURLs = Set<String>()
            var usedArtists = Set<String>()
            var validArtists: [String: String] = [:]
            for cat in SearchBrowseCategory.curated {
                let k = cat.id
                guard let v = saved[k], let url = URL(string: v) else { continue }
                let artistKey = coverArtistKeys[k] ?? ""
                if !artistKey.isEmpty && (excludedCoverArtistKeys.contains(artistKey) || usedArtists.contains(artistKey)) {
                    continue
                }
                if usedURLs.contains(v) {
                    continue
                }
                restored[k] = url
                usedURLs.insert(v)
                if !artistKey.isEmpty {
                    usedArtists.insert(artistKey)
                    validArtists[k] = artistKey
                }
            }
            self.coverURLs = restored
            self.coverArtistKeys = validArtists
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
        UserDefaults.standard.set(coverArtistKeys, forKey: coverArtistsDefaultsKey)
    }

    /// Picks up to `count` seed artists, putting any matching user-followed / recently played artists first.
    private func prioritizedSeeds(for category: SearchBrowseCategory, count: Int) -> [String] {
        let yt = YouTubeMusicService.shared
        let followedKeys = Set(yt.followedArtists.map { Self.normalizedKey($0.name) })
        let recentKeys = Set(yt.recentTracks.prefix(20).map { Self.normalizedKey($0.artist) })

        let ranked = category.seedArtists.enumerated().sorted { lhs, rhs in
            let lName = Self.normalizedKey(lhs.element)
            let rName = Self.normalizedKey(rhs.element)
            let lScore = (followedKeys.contains(lName) ? 10 : 0) + (recentKeys.contains(lName) ? 6 : 0)
            let rScore = (followedKeys.contains(rName) ? 10 : 0) + (recentKeys.contains(rName) ? 6 : 0)
            if lScore != rScore { return lScore > rScore }
            return lhs.offset < rhs.offset
        }.map(\.element)

        return Array(ranked.prefix(count))
    }

    func loadCoverIfNeeded(for category: SearchBrowseCategory) async {
        let now = Date().timeIntervalSince1970
        let lastUpdated = coverTimestamps[category.id] ?? 0
        let isFresh = (coverURLs[category.id] != nil) && ((now - lastUpdated) < coverTTL)
        guard !isFresh, !loadingCovers.contains(category.id) else { return }
        loadingCovers.insert(category.id)
        defer { loadingCovers.remove(category.id) }

        let usedArtistKeys = Set(coverArtistKeys.filter { $0.key != category.id }.values)
        let candidateSeeds = prioritizedSeeds(for: category, count: category.seedArtists.count).filter { seed in
            let key = Self.normalizedKey(seed)
            return !excludedCoverArtistKeys.contains(key) && !usedArtistKeys.contains(key)
        }
        let seedsToTry = candidateSeeds.isEmpty ? [category.query] : candidateSeeds

        for seed in seedsToTry {
            let seedKey = Self.normalizedKey(seed)
            let currentlyUsedArtists = Set(coverArtistKeys.filter { $0.key != category.id }.values)
            if excludedCoverArtistKeys.contains(seedKey)
                || currentlyUsedArtists.contains(seedKey)
                || inFlightCoverArtistKeys.contains(seedKey) {
                continue
            }
            inFlightCoverArtistKeys.insert(seedKey)
            defer { inFlightCoverArtistKeys.remove(seedKey) }
            do {
                let result = try await YouTubeMusicService.shared.searchAll(query: seed)
                let cleanTracks = YouTubeMusicService.shared.filterAndRankTracks(
                    result.tracks,
                    query: seed,
                    strictRecommendation: true,
                    verifiedArtists: result.artists
                )
                let cleanArtists = result.artists.filter {
                    !YouTubeMusicService.isExplicitAIContent(title: $0.name)
                    && !excludedCoverArtistKeys.contains(Self.normalizedKey($0.name))
                }
                let currentlyUsedURLs = Set(coverURLs.filter { $0.key != category.id }.values.map(\.absoluteString))
                let artistURLCandidates = cleanArtists.compactMap(\.avatarURL)
                let trackURLCandidates = cleanTracks.compactMap { $0.coverURL ?? $0.thumbURL }
                if let artURL = (artistURLCandidates + trackURLCandidates).first(where: { !currentlyUsedURLs.contains($0.absoluteString) }) {
                    // Re-check uniqueness on MainActor after await before committing
                    let finalUsedArtists = Set(coverArtistKeys.filter { $0.key != category.id }.values)
                    let finalUsedURLs = Set(coverURLs.filter { $0.key != category.id }.values.map(\.absoluteString))
                    if !finalUsedArtists.contains(seedKey) && !finalUsedURLs.contains(artURL.absoluteString) {
                        coverURLs[category.id] = artURL
                        coverArtistKeys[category.id] = seedKey
                        coverTimestamps[category.id] = Date().timeIntervalSince1970
                        saveCoverCache()
                        return
                    }
                }
            } catch {
                // Try next seed before falling back to vibrant gradient
            }
        }
    }

    func loadCategory(_ category: SearchBrowseCategory, force: Bool = false) async -> Payload? {
        if !force, let cached = payloads[category.id] {
            return cached
        }
        let yt = YouTubeMusicService.shared
        let seeds = prioritizedSeeds(for: category, count: 8)

        typealias SeedResult = (seed: String, artist: YouTubeArtistRef?, albums: [YouTubeCollectionItem], tracks: [PlayableTrack])
        var seedResults: [SeedResult] = []

        await withTaskGroup(of: SeedResult.self) { group in
            for seed in seeds {
                group.addTask {
                    async let allTask = try? yt.searchAll(query: seed)
                    async let albumsTask = yt.searchAlbums(query: seed, limit: 6)
                    let found = await allTask
                    let rawAlbums = await albumsTask
                    func normKey(_ s: String) -> String {
                        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                            .lowercased()
                            .filter { $0.isLetter || $0.isNumber }
                    }
                    func artistMatches(_ rawArtist: String, seed: String) -> Bool {
                        let sKey = normKey(seed)
                        guard !sKey.isEmpty else { return false }
                        let parts = rawArtist
                            .replacingOccurrences(of: " feat. ", with: ",")
                            .replacingOccurrences(of: " ft. ", with: ",")
                            .replacingOccurrences(of: " y ", with: ",")
                            .replacingOccurrences(of: " and ", with: ",")
                            .replacingOccurrences(of: " x ", with: ",")
                            .replacingOccurrences(of: " & ", with: ",")
                            .split(separator: ",")
                        return parts.contains { normKey(String($0)) == sKey }
                    }
                    let seedKey = normKey(seed)
                    let isFocusCategory = category.id == "focus"

                    let matchedArtist = found?.artists.first(where: {
                        normKey($0.name) == seedKey
                    }) ?? found?.artists.first(where: {
                        normKey($0.name).contains(seedKey) && !YouTubeMusicService.isSpamCompilation(title: $0.name, artist: $0.name)
                    })

                    let cleanTracks = (found?.tracks ?? []).filter { track in
                        guard artistMatches(track.artist, seed: seed) else { return false }
                        if !isFocusCategory {
                            let tLow = track.title.lowercased()
                            if tLow.contains("(instrumental)") || tLow.contains("[instrumental]") {
                                return false
                            }
                        }
                        return !YouTubeMusicService.isExplicitAIContent(title: track.title, artist: track.artist)
                            && !YouTubeMusicService.isSpamCompilation(title: track.title, artist: track.artist)
                    }

                    let cleanAlbums = rawAlbums.filter { alb in
                        guard let albArtist = alb.artist, !albArtist.isEmpty, artistMatches(albArtist, seed: seed) else {
                            return false
                        }
                        return !YouTubeMusicService.isExplicitAIContent(title: alb.title, artist: albArtist, subtitle: alb.subtitle)
                            && !YouTubeMusicService.isSpamCompilation(title: alb.title, artist: albArtist, subtitle: alb.subtitle)
                    }

                    return (
                        seed: seed,
                        artist: matchedArtist,
                        albums: Array(cleanAlbums.prefix(3)),
                        tracks: Array(cleanTracks.prefix(5))
                    )
                }
            }
            for await res in group {
                seedResults.append(res)
            }
        }

        // Preserve prioritized seed order
        let orderMap = Dictionary(uniqueKeysWithValues: seeds.enumerated().map { ($0.element, $0.offset) })
        seedResults.sort { (orderMap[$0.seed] ?? 99) < (orderMap[$1.seed] ?? 99) }

        var artists: [YouTubeArtistRef] = []
        var seenArtists = Set<String>()
        for r in seedResults {
            if let a = r.artist, seenArtists.insert(a.browseId ?? a.name.lowercased()).inserted {
                artists.append(a)
            }
        }

        // Interleave albums & tracks across the real artists for Apple Music-style variety
        var albums: [YouTubeCollectionItem] = []
        var seenAlbums = Set<String>()
        let maxAlb = seedResults.map { $0.albums.count }.max() ?? 0
        for idx in 0..<maxAlb {
            for r in seedResults where idx < r.albums.count {
                let alb = r.albums[idx]
                if seenAlbums.insert(alb.browseId).inserted {
                    albums.append(alb)
                }
            }
        }

        var tracks: [PlayableTrack] = []
        var seenTracks = Set<String>()
        let maxTrk = seedResults.map { $0.tracks.count }.max() ?? 0
        for idx in 0..<maxTrk {
            for r in seedResults where idx < r.tracks.count {
                let trk = r.tracks[idx]
                if seenTracks.insert(trk.id).inserted {
                    tracks.append(trk)
                }
            }
        }

        let payload = Payload(artists: artists, albums: Array(albums.prefix(14)), tracks: tracks)
        if !artists.isEmpty || !albums.isEmpty || !tracks.isEmpty {
            payloads[category.id] = payload
            if coverURLs[category.id] == nil,
               let artURL = payload.artists.first(where: { $0.avatarURL != nil })?.avatarURL
                ?? payload.albums.first(where: { $0.coverURL != nil })?.coverURL
                ?? tracks.compactMap({ $0.coverURL ?? $0.thumbURL }).first {
                coverURLs[category.id] = artURL
                coverTimestamps[category.id] = Date().timeIntervalSince1970
                saveCoverCache()
            }
        }
        return payload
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
        .settingsHeader(titleText)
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
        Text(subtitleText)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 18)
            .padding(.top, 2)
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
                                CachedCoverImage(url: album.coverURL, cornerRadius: 10)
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
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .circular))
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
                                CachedCoverImage(url: album.coverURL, cornerRadius: 8)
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
                ForEach(Array(tracks.prefix(25).enumerated()), id: \.offset) { index, track in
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
