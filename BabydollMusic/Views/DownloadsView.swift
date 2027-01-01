import SwiftUI

// MARK: - Apple Music–style Downloads Section (separated per mode: YouTube Music vs Babydoll Music)

private func isDownloadedVideo(_ rec: DownloadedTrackRecord) -> Bool {
    rec.track.isMusicVideo || rec.fileName.lowercased().hasSuffix(".mp4")
}

struct DownloadsLibraryView: View {
    @EnvironmentObject private var userStore: UserStore
    @ObservedObject private var modeStore = AppModeStore.shared
    @ObservedObject private var downloader = YouTubeDirectDownloader.shared
    @State private var showClearConfirm = false

    private var modeTracks: [DownloadedTrackRecord] {
        downloader.downloadedTracks(for: modeStore.mode)
    }

    private var audioTracks: [DownloadedTrackRecord] {
        modeTracks.filter { !isDownloadedVideo($0) }
    }

    private var videoTracks: [DownloadedTrackRecord] {
        modeTracks.filter { isDownloadedVideo($0) }
    }

    private var playlistCount: Int {
        Set(modeTracks.compactMap { $0.playlistTitle }.filter { !$0.isEmpty }).count
    }

    private var artistCount: Int {
        Set(audioTracks.map { $0.track.artist.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }).count
    }

    private var albumCount: Int {
        Set(audioTracks.map { $0.albumGroupKey }).count
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                downloadsNavRow(
                    title: userStore.t("Playlists", "Playlists", "Playlists"),
                    icon: "music.note.list",
                    count: playlistCount,
                    destination: DownloadedPlaylistsView(),
                    showDivider: true
                )

                downloadsNavRow(
                    title: userStore.t("Artistas", "Artists", "Artistas"),
                    icon: "music.mic",
                    count: artistCount,
                    destination: DownloadedArtistsView(),
                    showDivider: true
                )

                downloadsNavRow(
                    title: userStore.t("Álbumes", "Albums", "Álbuns"),
                    icon: "square.stack",
                    count: albumCount,
                    destination: DownloadedAlbumsView(),
                    showDivider: true
                )

                downloadsNavRow(
                    title: userStore.t("Canciones", "Songs", "Músicas"),
                    icon: "music.note",
                    count: audioTracks.count,
                    destination: DownloadedSongsView(),
                    showDivider: true
                )

                downloadsNavRow(
                    title: userStore.t("Videos", "Videos", "Vídeos"),
                    icon: "play.rectangle",
                    count: videoTracks.count,
                    destination: DownloadedVideosView(),
                    showDivider: false
                )

                if modeTracks.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 40, weight: .light))
                            .foregroundStyle(.secondary)
                        Text(userStore.t("Aún no tienes descargas", "No Downloads Yet", "Você ainda não tem downloads"))
                            .font(.system(size: 17, weight: .semibold))
                        Text(
                            userStore.t(
                                "Las canciones, videos y álbumes que descargues en este modo aparecerán aquí para escucharlos sin conexión.",
                                "Songs, videos, and albums you download in this mode will appear here for offline listening.",
                                "As músicas, vídeos e álbuns baixados neste modo aparecerão aqui para ouvir offline."
                            )
                        )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 36)
                    }
                    .padding(.top, 56)
                } else {
                    Text(downloader.formattedTotalSize(for: modeStore.mode))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.top, 20)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 120)
        }
        .trackDockScroll()
        .navigationTitle(userStore.t("Descargas", "Downloads", "Downloads"))
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Toggle(isOn: $downloader.downloadLyricsEnabled) {
                        Label(
                            userStore.t(
                                "Descargar letras sincronizadas",
                                "Download Synced Lyrics",
                                "Baixar letras sincronizadas"
                            ),
                            systemImage: "quote.bubble"
                        )
                    }
                    if !modeTracks.isEmpty {
                        Divider()
                        Button(role: .destructive) {
                            showClearConfirm = true
                        } label: {
                            Label {
                                Text(userStore.t("Eliminar todo", "Delete All", "Excluir tudo"))
                            } icon: {
                                Image(systemName: "trash")
                                    .font(.system(size: 14, weight: .medium))
                            }
                            .foregroundStyle(.red)
                        }
                        .tint(.red)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .alert(
            userStore.t("¿Eliminar todas las descargas?", "Delete All Downloads?", "Excluir todos os downloads?"),
            isPresented: $showClearConfirm
        ) {
            Button(userStore.t("Eliminar todo", "Delete All", "Excluir tudo"), role: .destructive) {
                downloader.deleteAllDownloads(for: modeStore.mode)
            }
            Button(userStore.t("Cancelar", "Cancel", "Cancelar"), role: .cancel) {}
        } message: {
            Text(userStore.t(
                "Se borrarán todos los archivos descargados de este modo.",
                "All downloaded files in this mode will be removed.",
                "Todos os arquivos baixados neste modo serão removidos."
            ))
        }
    }

    private func downloadsNavRow<Dest: View>(
        title: String,
        icon: String,
        count: Int,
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
                    if count > 0 {
                        Text("\(count)")
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showDivider {
                Divider()
                    .padding(.leading, 61)
                    .padding(.trailing, 20)
            }
        }
    }
}

// MARK: - Downloaded Artwork Thumbnail (100% offline capable)
private struct OfflineTrackArtwork: View {
    let record: DownloadedTrackRecord
    let width: CGFloat
    let height: CGFloat
    var cornerRadius: CGFloat = 8

    init(record: DownloadedTrackRecord, size: CGFloat, cornerRadius: CGFloat = 8) {
        self.record = record
        self.width = size
        self.height = size
        self.cornerRadius = cornerRadius
    }

    init(record: DownloadedTrackRecord, width: CGFloat, height: CGFloat, cornerRadius: CGFloat = 8) {
        self.record = record
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius
    }

    var body: some View {
        if let localURL = YouTubeDirectDownloader.shared.localCoverURL(for: record.id),
           let uiImg = UIImage(contentsOfFile: localURL.path) {
            Image(uiImage: uiImg)
                .resizable()
                .scaledToFill()
                .frame(width: width, height: height)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .circular))
        } else {
            CachedCoverImage(url: record.track.thumbURL ?? record.track.coverURL, cornerRadius: cornerRadius)
                .frame(width: width, height: height)
        }
    }
}

// MARK: - Downloaded Songs (audio only — videos live in DownloadedVideosView)
struct DownloadedSongsView: View {
    @EnvironmentObject private var userStore: UserStore
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var modeStore = AppModeStore.shared
    @ObservedObject private var downloader = YouTubeDirectDownloader.shared
    @State private var query = ""

    var titleOverride: String? = nil
    var recordsOverride: [DownloadedTrackRecord]? = nil

    private var records: [DownloadedTrackRecord] {
        let modeAll = downloader.downloadedTracks(for: modeStore.mode)
        let activeIDs = Set(modeAll.map(\.id))
        let base: [DownloadedTrackRecord]
        if let recordsOverride {
            base = recordsOverride.filter { activeIDs.contains($0.id) }
        } else {
            base = modeAll.filter { !isDownloadedVideo($0) }
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.track.title.localizedCaseInsensitiveContains(q)
                || $0.track.artist.localizedCaseInsensitiveContains(q)
                || $0.track.collectionTitle.localizedCaseInsensitiveContains(q)
        }
    }

    private var tracks: [PlayableTrack] {
        records.map(\.track)
    }

    var body: some View {
        List {
            if !records.isEmpty {
                HStack(spacing: 12) {
                    Button {
                        if let first = tracks.first {
                            player.play(track: first, in: tracks, source: userStore.t("Descargas", "Downloads", "Downloads"))
                        }
                    } label: {
                        Label(userStore.t("Reproducir", "Play", "Tocar"), systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        player.playShuffled(list: tracks, applyShuffleFilter: false, source: userStore.t("Descargas", "Downloads", "Downloads"))
                    } label: {
                        Label(userStore.t("Aleatorio", "Shuffle", "Aleatório"), systemImage: "shuffle")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                ContentUnavailableView(
                    userStore.t("Sin canciones descargadas", "No Downloaded Songs", "Sem músicas baixadas"),
                    systemImage: "music.note"
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            ForEach(records) { rec in
                Button {
                    player.play(track: rec.track, in: tracks, source: userStore.t("Descargas", "Downloads", "Downloads"))
                } label: {
                    HStack(spacing: 12) {
                        OfflineTrackArtwork(record: rec, size: 48, cornerRadius: 8)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rec.track.title)
                                .font(.body)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(rec.track.artist)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        Text(formatSize(rec.fileSizeBytes))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        downloader.deleteDownload(trackID: rec.id)
                    } label: {
                        Label {
                            Text(userStore.t("Eliminar", "Delete", "Excluir"))
                        } icon: {
                            Image(systemName: "trash")
                        }
                    }
                }
                .contextMenu {
                    Button(role: .destructive) {
                        downloader.deleteDownload(trackID: rec.id)
                    } label: {
                        Label {
                            Text(userStore.t("Eliminar descarga", "Remove Download", "Remover download"))
                        } icon: {
                            Image(systemName: "trash")
                                .font(.system(size: 14, weight: .medium))
                        }
                        .foregroundStyle(.red)
                    }
                    .tint(.red)
                }
            }
        }
        .listStyle(.plain)
        .trackDockScroll()
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: userStore.t("Filtrar canciones", "Filter songs", "Filtrar músicas")
        )
        .navigationTitle(titleOverride ?? userStore.t("Canciones", "Songs", "Músicas"))
        .navigationBarTitleDisplayMode(.large)
    }

    private func formatSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - Downloaded Videos (dedicated Apple-style Videos section)
struct DownloadedVideosView: View {
    @EnvironmentObject private var userStore: UserStore
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var modeStore = AppModeStore.shared
    @ObservedObject private var downloader = YouTubeDirectDownloader.shared
    @State private var query = ""

    private var records: [DownloadedTrackRecord] {
        let base = downloader.downloadedTracks(for: modeStore.mode).filter { isDownloadedVideo($0) }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.track.title.localizedCaseInsensitiveContains(q)
                || $0.track.artist.localizedCaseInsensitiveContains(q)
                || $0.track.collectionTitle.localizedCaseInsensitiveContains(q)
        }
    }

    private var tracks: [PlayableTrack] {
        records.map(\.track)
    }

    var body: some View {
        List {
            if records.isEmpty {
                ContentUnavailableView(
                    userStore.t("Sin videos descargados", "No Downloaded Videos", "Sem vídeos baixados"),
                    systemImage: "play.rectangle"
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                ForEach(records) { rec in
                    Button {
                        player.play(track: rec.track, in: tracks, source: userStore.t("Descargas", "Downloads", "Downloads"))
                    } label: {
                        HStack(spacing: 12) {
                            OfflineTrackArtwork(record: rec, width: 86, height: 48, cornerRadius: 6)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rec.track.title)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text(rec.track.artist)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            Text(formatSize(rec.fileSizeBytes))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            downloader.deleteDownload(trackID: rec.id)
                        } label: {
                            Label {
                                Text(userStore.t("Eliminar", "Delete", "Excluir"))
                            } icon: {
                                Image(systemName: "trash")
                            }
                        }
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            downloader.deleteDownload(trackID: rec.id)
                        } label: {
                            Label {
                                Text(userStore.t("Eliminar video", "Remove Video", "Remover vídeo"))
                            } icon: {
                                Image(systemName: "trash")
                                    .font(.system(size: 14, weight: .medium))
                            }
                            .foregroundStyle(.red)
                        }
                        .tint(.red)
                    }
                }
            }
        }
        .listStyle(.plain)
        .trackDockScroll()
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: userStore.t("Filtrar videos", "Filter videos", "Filtrar vídeos")
        )
        .navigationTitle(userStore.t("Videos", "Videos", "Vídeos"))
        .navigationBarTitleDisplayMode(.large)
    }

    private func formatSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - Downloaded Albums (audio only)
struct DownloadedAlbumsView: View {
    @EnvironmentObject private var userStore: UserStore
    @ObservedObject private var modeStore = AppModeStore.shared
    @ObservedObject private var downloader = YouTubeDirectDownloader.shared
    @State private var query = ""

    private struct AlbumGroup: Identifiable {
        let id: String
        let title: String
        let artist: String
        let records: [DownloadedTrackRecord]
    }

    private var groups: [AlbumGroup] {
        let audio = downloader.downloadedTracks(for: modeStore.mode).filter { !isDownloadedVideo($0) }
        let dict = Dictionary(grouping: audio) { $0.albumGroupKey }
        let all = dict.map { key, recs in
            let sorted = recs.sorted {
                if $0.track.rawPos != $1.track.rawPos && $0.track.rawPos > 0 && $1.track.rawPos > 0 {
                    return $0.track.rawPos < $1.track.rawPos
                }
                return $0.downloadedAt < $1.downloadedAt
            }
            let first = sorted.first!
            let title = first.track.collectionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            return AlbumGroup(
                id: key,
                title: title.isEmpty ? first.track.title : title,
                artist: first.track.artist,
                records: sorted
            )
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return all }
        return all.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.artist.localizedCaseInsensitiveContains(q)
        }
    }

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        ScrollView(showsIndicators: false) {
            if groups.isEmpty {
                ContentUnavailableView(
                    userStore.t("Sin álbumes descargados", "No Downloaded Albums", "Sem álbuns baixados"),
                    systemImage: "square.stack"
                )
                .padding(.top, 80)
            } else {
                LazyVGrid(columns: columns, spacing: 20) {
                    ForEach(groups) { group in
                        NavigationLink {
                            DownloadedSongsView(titleOverride: group.title, recordsOverride: group.records)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                if let first = group.records.first {
                                    OfflineTrackArtwork(record: first, size: 168, cornerRadius: 12)
                                        .frame(maxWidth: .infinity)
                                        .aspectRatio(1, contentMode: .fit)
                                        .clipped()
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .circular))
                                }
                                Text(group.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(group.artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                downloader.deleteDownloads(trackIDs: group.records.map(\.id))
                            } label: {
                                Label {
                                    Text(userStore.t("Eliminar álbum", "Remove Album", "Remover álbum"))
                                } icon: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 14, weight: .medium))
                                }
                                .foregroundStyle(.red)
                            }
                            .tint(.red)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 120)
            }
        }
        .trackDockScroll()
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: userStore.t("Filtrar álbumes", "Filter albums", "Filtrar álbuns")
        )
        .navigationTitle(userStore.t("Álbumes", "Albums", "Álbuns"))
        .navigationBarTitleDisplayMode(.large)
    }
}

// MARK: - Downloaded Artists (audio only)
struct DownloadedArtistsView: View {
    @EnvironmentObject private var userStore: UserStore
    @ObservedObject private var modeStore = AppModeStore.shared
    @ObservedObject private var downloader = YouTubeDirectDownloader.shared
    @State private var query = ""

    private struct ArtistGroup: Identifiable {
        let id: String
        let name: String
        let records: [DownloadedTrackRecord]
    }

    private var groups: [ArtistGroup] {
        let audio = downloader.downloadedTracks(for: modeStore.mode).filter { !isDownloadedVideo($0) }
        let dict = Dictionary(grouping: audio) {
            $0.track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let all = dict.compactMap { key, recs in
            let name = key.isEmpty ? userStore.t("Artista desconocido", "Unknown Artist", "Artista desconhecido") : key
            return ArtistGroup(id: name, name: name, records: recs)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        List {
            if groups.isEmpty {
                ContentUnavailableView(
                    userStore.t("Sin artistas descargados", "No Downloaded Artists", "Sem artistas baixados"),
                    systemImage: "music.mic"
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                ForEach(groups) { group in
                    NavigationLink {
                        DownloadedSongsView(titleOverride: group.name, recordsOverride: group.records)
                    } label: {
                        HStack(spacing: 12) {
                            if let first = group.records.first {
                                OfflineTrackArtwork(record: first, size: 44, cornerRadius: 22)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.name)
                                    .font(.body)
                                Text("\(group.records.count) " + (group.records.count == 1 ? userStore.t("descarga", "download", "download") : userStore.t("descargas", "downloads", "downloads")))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            downloader.deleteDownloads(trackIDs: group.records.map(\.id))
                        } label: {
                            Label {
                                Text(userStore.t("Eliminar", "Delete", "Excluir"))
                            } icon: {
                                Image(systemName: "trash")
                            }
                        }
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            downloader.deleteDownloads(trackIDs: group.records.map(\.id))
                        } label: {
                            Label {
                                Text(userStore.t("Eliminar descargas", "Remove Downloads", "Remover downloads"))
                            } icon: {
                                Image(systemName: "trash")
                                    .font(.system(size: 14, weight: .medium))
                            }
                            .foregroundStyle(.red)
                        }
                        .tint(.red)
                    }
                }
            }
        }
        .listStyle(.plain)
        .trackDockScroll()
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: userStore.t("Filtrar artistas", "Filter artists", "Filtrar artistas")
        )
        .navigationTitle(userStore.t("Artistas", "Artists", "Artistas"))
        .navigationBarTitleDisplayMode(.large)
    }
}

// MARK: - Downloaded Playlists
struct DownloadedPlaylistsView: View {
    @EnvironmentObject private var userStore: UserStore
    @ObservedObject private var modeStore = AppModeStore.shared
    @ObservedObject private var downloader = YouTubeDirectDownloader.shared
    @State private var query = ""

    private struct PlaylistGroup: Identifiable {
        let id: String
        let title: String
        let records: [DownloadedTrackRecord]
    }

    private var groups: [PlaylistGroup] {
        let withPlaylist = downloader.downloadedTracks(for: modeStore.mode).filter {
            !($0.playlistTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        let dict = Dictionary(grouping: withPlaylist) { $0.playlistTitle ?? "" }
        let all = dict.map { title, recs in
            PlaylistGroup(id: title, title: title, records: recs)
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return all }
        return all.filter { $0.title.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        List {
            if groups.isEmpty {
                ContentUnavailableView(
                    userStore.t("Sin playlists descargadas", "No Downloaded Playlists", "Sem playlists baixadas"),
                    systemImage: "music.note.list"
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                ForEach(groups) { group in
                    NavigationLink {
                        DownloadedSongsView(titleOverride: group.title, recordsOverride: group.records)
                    } label: {
                        HStack(spacing: 12) {
                            if let first = group.records.first {
                                OfflineTrackArtwork(record: first, size: 48, cornerRadius: 8)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.title)
                                    .font(.body)
                                Text("\(group.records.count) " + (group.records.count == 1 ? userStore.t("pista", "track", "faixa") : userStore.t("pistas", "tracks", "faixas")))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            downloader.deleteDownloads(trackIDs: group.records.map(\.id))
                        } label: {
                            Label {
                                Text(userStore.t("Eliminar", "Delete", "Excluir"))
                            } icon: {
                                Image(systemName: "trash")
                            }
                        }
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            downloader.deleteDownloads(trackIDs: group.records.map(\.id))
                        } label: {
                            Label {
                                Text(userStore.t("Eliminar playlist", "Remove Playlist", "Remover playlist"))
                            } icon: {
                                Image(systemName: "trash")
                                    .font(.system(size: 14, weight: .medium))
                            }
                            .foregroundStyle(.red)
                        }
                        .tint(.red)
                    }
                }
            }
        }
        .listStyle(.plain)
        .trackDockScroll()
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: userStore.t("Filtrar playlists", "Filter playlists", "Filtrar playlists")
        )
        .navigationTitle(userStore.t("Playlists", "Playlists", "Playlists"))
        .navigationBarTitleDisplayMode(.large)
    }
}
