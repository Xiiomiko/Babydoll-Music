import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct PlaylistFolder: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var parentID: UUID?
    var createdAt = Date()

    private static let key = "bm_playlist_folders"
    static func load() -> [PlaylistFolder] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([PlaylistFolder].self, from: data)) ?? []
    }
    static func save(_ folders: [PlaylistFolder]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(folders), forKey: key)
    }
}

enum PlaylistCoverStore {
    private static let cache = NSCache<NSString, UIImage>()
    private static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("PlaylistCovers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    static func image(_ file: String?) -> UIImage? {
        guard let file else { return nil }
        if let hit = cache.object(forKey: file as NSString) { return hit }
        guard let img = UIImage(contentsOfFile: directory.appendingPathComponent(file).path) else { return nil }
        cache.setObject(img, forKey: file as NSString)
        return img
    }
    /// Recorte cuadrado a 900 px antes de guardar.
    static func save(_ image: UIImage) -> String? {
        let side: CGFloat = 900
        let scale = side / max(min(image.size.width, image.size.height), 1)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let square = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
        let file = UUID().uuidString + ".jpg"
        guard let data = square.jpegData(compressionQuality: 0.85),
              (try? data.write(to: directory.appendingPathComponent(file))) != nil else { return nil }
        return file
    }
    static func delete(_ file: String?) {
        guard let file else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(file))
    }
    /// Color medio (oscurecido) para teñir el fondo del detalle.
    static func tint(of image: UIImage) -> Color? {
        guard let cg = image.cgImage else { return nil }
        var p = [UInt8](repeating: 0, count: 4)
        let drawn = p.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drawn else { return nil }
        let k = 0.55 / 255.0
        return Color(red: Double(p[0]) * k, green: Double(p[1]) * k, blue: Double(p[2]) * k)
    }
}

// MARK: - Portada

private struct PlaylistArtwork: View {
    @EnvironmentObject private var catalog: CatalogService
    let playlist: UserPlaylist
    var size: CGFloat
    var radius: CGFloat = 6

    var body: some View {
        Group {
            if let img = PlaylistCoverStore.image(playlist.coverFile) {
                Image(uiImage: img).resizable().scaledToFill()
            } else if let track = playlist.trackIDs.lazy.compactMap({ catalog.tracksByID[$0] }).first {
                CachedCoverImage(url: track.coverURL ?? track.thumbURL, cornerRadius: radius)
                    .id(track.id)
            } else {
                PlaylistPlaceholder(icon: "music.note.list", size: size)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

private struct PlaylistPlaceholder: View {
    let icon: String
    let size: CGFloat
    var body: some View {
        ZStack {
            Color(uiColor: .secondarySystemBackground)
            Image(systemName: icon)
                .font(.system(size: size * 0.36))
                .foregroundStyle(.tertiary)
        }
    }
}

private struct FolderArtwork: View {
    @EnvironmentObject private var userStore: UserStore
    let folder: PlaylistFolder
    var size: CGFloat

    var body: some View {
        let inside = Array(userStore.playlists.filter { $0.folderID == folder.id }.prefix(4))
        ZStack(alignment: .topLeading) {
            PlaylistPlaceholder(icon: inside.isEmpty ? "folder" : "", size: size)
            LazyVGrid(columns: [GridItem(.fixed(size / 2), spacing: 0), GridItem(.fixed(size / 2), spacing: 0)], spacing: 0) {
                ForEach(inside) { PlaylistArtwork(playlist: $0, size: size / 2, radius: 0) }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

private struct PillButtons: View {
    @EnvironmentObject private var userStore: UserStore
    let play: () -> Void
    let shuffle: () -> Void
    var body: some View {
        HStack(spacing: 14) {
            pill(userStore.t("Reproducir", "Play", "Tocar"), "play.fill", play)
            pill(userStore.t("Aleatorio", "Shuffle", "Aleatório"), "shuffle", shuffle)
        }
    }
    private func pill(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(Color.primary.opacity(0.11), in: Capsule())
        }
        .buttonStyle(.borderless)
    }
}

// MARK: - Lista de playlists y carpetas

struct PlaylistsListView: View {
    @EnvironmentObject private var userStore: UserStore
    @EnvironmentObject private var catalog: CatalogService
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var modeStore = AppModeStore.shared
    @ObservedObject private var yt = YouTubeMusicService.shared
    @AppStorage("bm.pl.grid") private var isGrid = false
    @AppStorage("bm.pl.sort") private var sort = 4
    @State private var onlyFavorites = false
    @State private var showNew = false
    @State private var showNewFolder = false
    @State private var folderName = ""
    @State private var editing: UserPlaylist?
    @State private var playlistPendingDelete: UserPlaylist?
    @State private var moving: UserPlaylist?
    @State private var renaming: PlaylistFolder?

    private let folderID: UUID?

    init(folderID: UUID? = nil) {
        self.folderID = folderID
    }

    private var folders: [PlaylistFolder] {
        guard !onlyFavorites else { return [] }
        let list = userStore.folders.filter { $0.parentID == folderID }
        if sort == 0 { return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
        return list.sorted { $0.createdAt > $1.createdAt }
    }

    private var playlists: [UserPlaylist] {
        let list = userStore.playlists.filter {
            onlyFavorites ? $0.isFavorite == true : $0.folderID == folderID
        }
        switch sort {
        case 0: return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case 1: return list.sorted { $0.createdAt > $1.createdAt }
        case 2: return list.sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
        case 3: return list.sorted { ($0.updatedAt ?? $0.createdAt) > ($1.updatedAt ?? $1.createdAt) }
        default: return list
        }
    }

    private var title: String {
        userStore.folders.first { $0.id == folderID }?.name ?? "Playlists"
    }

    private var folderTracks: [PlayableTrack] {
        playlists.flatMap(\.trackIDs).compactMap { catalog.tracksByID[$0] }
    }

    var body: some View {
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.large)
            .toolbar { toolbarItems }
            .overlay(alignment: .bottom) { toast }
            .sheet(isPresented: $showNew) { PlaylistEditorSheet(folderID: folderID) }
            .sheet(item: $editing) { PlaylistEditorSheet(existing: $0) }
        .confirmationDialog(
            userStore.t("¿Eliminar playlist de la biblioteca?", "Delete playlist from Library?", "Apagar playlist da biblioteca?"),
            isPresented: Binding(
                get: { playlistPendingDelete != nil },
                set: { if !$0 { playlistPendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(userStore.t("Eliminar de la biblioteca", "Delete from Library", "Apagar da biblioteca"), role: .destructive) {
                if let target = playlistPendingDelete {
                    userStore.deletePlaylist(id: target.id)
                }
                playlistPendingDelete = nil
            }
            Button(userStore.t("Cancelar", "Cancel", "Cancelar"), role: .cancel) {
                playlistPendingDelete = nil
            }
        }
            .sheet(item: $moving) { MoveToFolderSheet(playlist: $0) }
            .alert(userStore.t("Nueva carpeta", "New Folder", "Nova pasta"), isPresented: $showNewFolder) {
                TextField(userStore.t("Nombre de carpeta", "Folder name", "Nome da pasta"), text: $folderName)
                Button(userStore.t("Cancelar", "Cancel", "Cancelar"), role: .cancel) {}
                Button(userStore.t("Crear", "Create", "Criar")) { userStore.createFolder(folderName, in: folderID) }
            } message: {
                Text(userStore.t("Ingresa un nombre para la carpeta.", "Enter a name for this folder.", "Digite um nome para a pasta."))
            }
            .alert(userStore.t("Renombrar carpeta", "Rename Folder", "Renomear pasta"),
                   isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField(userStore.t("Nombre", "Name", "Nome"), text: $folderName)
                Button(userStore.t("Cancelar", "Cancel", "Cancelar"), role: .cancel) {}
                Button(userStore.t("Guardar", "Save", "Salvar")) {
                    let name = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty, let i = userStore.folders.firstIndex(where: { $0.id == renaming?.id }) {
                        userStore.folders[i].name = name
                    }
                }
            }
    }

    private var favoriteSongsCount: Int {
        if modeStore.mode == .youtube {
            return yt.recentTracks.filter { userStore.isFavorite($0.id) }.count
        }
        return userStore.favoriteIDs.count
    }

    @ViewBuilder private var favoriteSongsDestination: some View {
        if modeStore.mode == .youtube {
            YouTubeLibraryFavoritesView()
        } else {
            FavoritesListView()
        }
    }

    @ViewBuilder private var content: some View {
        if folderID != nil && folders.isEmpty && playlists.isEmpty {
            VStack(spacing: 14) {
                Image(systemName: "music.note.list").font(.system(size: 46))
                Text(folderID == nil
                     ? userStore.t("Aquí se mostrarán las playlists que crees.", "Playlists you create will appear here.", "As playlists que você criar aparecerão aqui.")
                     : userStore.t("Aquí se mostrarán las playlists que agregues a esta carpeta.", "Playlists you add to this folder will appear here.", "As playlists adicionadas a esta pasta aparecerão aqui."))
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 44)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isGrid {
            ScrollView {
                if folderID != nil, !folderTracks.isEmpty { pills.padding(.horizontal, 20) }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible())], spacing: 20) {
                    if folderID == nil {
                        NavigationLink {
                            favoriteSongsDestination
                        } label: {
                            cell(userStore.t("Canciones favoritas", "Favourite Songs", "Músicas favoritas")) {
                                FavouriteSongsArtwork(size: 164, radius: 12)
                            }
                        }
                    }
                    ForEach(folders) { folder in
                        NavigationLink { PlaylistsListView(folderID: folder.id) } label: {
                            cell(folder.name) { FolderArtwork(folder: folder, size: 164) }
                        }
                        .contextMenu { folderMenu(folder) }
                    }
                    ForEach(playlists) { playlist in
                        NavigationLink { PlaylistDetailView(playlistID: playlist.id) } label: {
                            cell(playlist.name) { PlaylistArtwork(playlist: playlist, size: 164) }
                        }
                        .contextMenu { playlistMenu(playlist) }
                    }
                }
                .buttonStyle(.plain)
                .padding(20)
            }
        } else {
            List {
                if folderID == nil {
                    NavigationLink {
                        favoriteSongsDestination
                    } label: {
                        let favCount = favoriteSongsCount
                        row(
                            userStore.t("Canciones favoritas", "Favourite Songs", "Músicas favoritas"),
                            favCount == 1
                                ? userStore.t("1 canción", "1 song", "1 música")
                                : userStore.t("\(favCount) canciones", "\(favCount) songs", "\(favCount) músicas")
                        ) {
                            FavouriteSongsArtwork(size: 64, radius: 10)
                        }
                    }
                }
                if folderID != nil, !folderTracks.isEmpty {
                    pills.listRowSeparator(.hidden)
                }
                ForEach(folders) { folder in
                    NavigationLink { PlaylistsListView(folderID: folder.id) } label: {
                        let count = userStore.playlists.filter { $0.folderID == folder.id }.count
                        row(folder.name, "\(count) playlist\(count == 1 ? "" : "s")") { FolderArtwork(folder: folder, size: 64) }
                    }
                    .contextMenu { folderMenu(folder) }
                }
                ForEach(playlists) { playlist in
                    NavigationLink { PlaylistDetailView(playlistID: playlist.id) } label: {
                        row(playlist.name, nil) { PlaylistArtwork(playlist: playlist, size: 64) }
                    }
                    .contextMenu {
                        playlistMenu(playlist)
                    } preview: {
                        row(playlist.name, nil) { PlaylistArtwork(playlist: playlist, size: 80) }
                            .padding(14)
                            .frame(width: 260, alignment: .leading)
                            .environmentObject(catalog)
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    private var pills: some View {
        PillButtons(
            play: { if let first = folderTracks.first { player.play(track: first, in: folderTracks) } },
            shuffle: { player.playShuffled(list: folderTracks, applyShuffleFilter: false) }
        )
    }

    private func row<Art: View>(_ name: String, _ subtitle: String?, @ViewBuilder art: () -> Art) -> some View {
        HStack(spacing: 14) {
            art()
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 16)).lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(.system(size: 14)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func cell<Art: View>(_ name: String, @ViewBuilder art: () -> Art) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            art()
            Text(name).font(.system(size: 14)).lineLimit(1)
        }
        .frame(width: 164, alignment: .leading)
    }

    @ViewBuilder private func folderMenu(_ folder: PlaylistFolder) -> some View {
        Button {
            folderName = folder.name
            renaming = folder
        } label: { Label(userStore.t("Renombrar", "Rename", "Renomear"), systemImage: "pencil") }
        Button(role: .destructive) { userStore.deleteFolder(folder) } label: {
            Label {
                Text(userStore.t("Eliminar carpeta", "Delete Folder", "Excluir pasta"))
            } icon: {
                Image(systemName: "trash")
                    .font(.system(size: 14, weight: .medium))
            }
            .foregroundStyle(.red)
        }
        .tint(.red)
    }

    @ViewBuilder private func playlistMenu(_ playlist: UserPlaylist) -> some View {
        let tracks = playlist.trackIDs.compactMap { catalog.tracksByID[$0] }
        Button { userStore.updatePlaylist(playlist.id) { $0.isFavorite = !($0.isFavorite ?? false) } } label: {
            Label(playlist.isFavorite == true
                  ? userStore.t("Quitar de Favoritos", "Undo Favorite", "Remover dos Favoritos")
                  : userStore.t("Agregar a Favoritos", "Favorite", "Adicionar aos Favoritos"),
                  systemImage: playlist.isFavorite == true ? "star.slash" : "star")
        }
        Section {
            Button {
                guard let first = tracks.first else { return }
                userStore.updatePlaylist(playlist.id) { $0.lastPlayedAt = Date() }
                player.play(track: first, in: tracks, source: playlist.name)
            } label: { Label(userStore.t("Reproducir", "Play", "Tocar"), systemImage: "play") }
            Button {
                userStore.updatePlaylist(playlist.id) { $0.lastPlayedAt = Date() }
                player.playShuffled(list: tracks, applyShuffleFilter: false, source: playlist.name)
            } label: { Label(userStore.t("Aleatorio", "Shuffle", "Aleatório"), systemImage: "shuffle") }
        }
        .disabled(tracks.isEmpty)
        Menu {
            ForEach(userStore.playlists.filter { $0.id != playlist.id }) { other in
                Button(other.name) { playlist.trackIDs.forEach { userStore.addTrack($0, to: other.id) } }
            }
        } label: { Label(userStore.t("Agregar a playlist", "Add to Playlist", "Adicionar à playlist"), systemImage: "text.badge.plus") }
        Section {
            Button { editing = playlist } label: { Label(userStore.t("Editar", "Edit", "Editar"), systemImage: "pencil") }
            Button { moving = playlist } label: { Label(userStore.t("Mover a carpeta", "Move to Folder", "Mover para pasta"), systemImage: "folder") }
        }
        Button(role: .destructive) { playlistPendingDelete = playlist } label: {
            Label {
                Text(userStore.t("Eliminar de la biblioteca", "Delete from Library", "Apagar da biblioteca"))
            } icon: {
                Image(systemName: "trash")
                    .font(.system(size: 14, weight: .medium))
            }
            .foregroundStyle(.red)
        }
        .tint(.red)
    }

    @ToolbarContentBuilder private var toolbarItems: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Menu {
                Button { showNew = true } label: {
                    Label(userStore.t("Crear nueva playlist", "New Playlist", "Nova playlist"), systemImage: "text.badge.plus")
                }
                Button {
                    folderName = ""
                    showNewFolder = true
                } label: {
                    Label(userStore.t("Crear nueva carpeta", "New Folder", "Nova pasta"), systemImage: "folder.badge.plus")
                }
            } label: { Image(systemName: "plus") }
            Menu {
                Picker("", selection: $isGrid) {
                    Label(userStore.t("Cuadrícula", "Grid", "Grade"), systemImage: "square.grid.2x2").tag(true)
                    Label(userStore.t("Lista", "List", "Lista"), systemImage: "list.bullet").tag(false)
                }
                Picker("", selection: $sort) {
                    Text(userStore.t("Título", "Title", "Título")).tag(0)
                    Text(userStore.t("Fecha de adición", "Date Added", "Data de adição")).tag(1)
                    Text(userStore.t("Última reproducción", "Last Played", "Última reprodução")).tag(2)
                    Text(userStore.t("Fecha de actualización", "Date Updated", "Data de atualização")).tag(3)
                    Text(userStore.t("Tipo de playlist", "Playlist Type", "Tipo de playlist")).tag(4)
                }
            } label: { Image(systemName: "line.3.horizontal.decrease") }
        }
        if folderID == nil {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
            #endif
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("", selection: $onlyFavorites) {
                        Label(userStore.t("Todas las playlists", "All Playlists", "Todas as playlists"), systemImage: "music.note.list").tag(false)
                        Label(userStore.t("Favoritos", "Favorites", "Favoritos"), systemImage: "star").tag(true)
                    }
                } label: { Image(systemName: "ellipsis") }
            }
        }
    }

    @ViewBuilder private var toast: some View {
        if let name = userStore.playlistToast {
            HStack(spacing: 10) {
                Image(systemName: "folder")
                VStack(alignment: .leading, spacing: 0) {
                    Text(userStore.t("Se transfirió a", "Moved to", "Movido para")).font(.system(size: 12)).foregroundStyle(.secondary)
                    Text(name).font(.system(size: 14, weight: .semibold))
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.bottom, 14)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                withAnimation { userStore.playlistToast = nil }
            }
        }
    }
}

// MARK: - Nueva playlist / Editar

struct PlaylistEditorSheet: View {
    @EnvironmentObject private var userStore: UserStore
    @Environment(\.dismiss) private var dismiss

    private let existing: UserPlaylist?
    private let folderID: UUID?
    @State private var name: String
    @State private var image: UIImage?
    @State private var imageChanged = false
    @State private var showPhotos = false
    @State private var showCamera = false
    @State private var showFiles = false
    @State private var photoItem: PhotosPickerItem?
    @FocusState private var focused: Bool

    init(existing: UserPlaylist? = nil, folderID: UUID? = nil) {
        self.existing = existing
        self.folderID = folderID
        _name = State(initialValue: existing?.name ?? "")
        _image = State(initialValue: PlaylistCoverStore.image(existing?.coverFile))
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 34) {
                cover
                VStack(spacing: 12) {
                    TextField(userStore.t("Título de playlist", "Playlist Title", "Título da playlist"), text: $name)
                        .font(.system(size: 20, weight: .bold))
                        .multilineTextAlignment(.center)
                        .tint(.blue)
                        .focused($focused)
                    Divider()
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .navigationTitle(existing == nil
                             ? userStore.t("Nueva playlist", "New Playlist", "Nova playlist")
                             : userStore.t("Editar playlist", "Edit Playlist", "Editar playlist"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { focused = false; dismiss() } label: { Image(systemName: "xmark") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: save) { Image(systemName: "checkmark") }
                        .buttonStyle(.borderedProminent)
                        .tint(.blue)
                        .disabled(trimmed.isEmpty)
                }
            }
        }
        .photosPicker(isPresented: $showPhotos, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let img = UIImage(data: data) {
                    await MainActor.run { setImage(img) }
                }
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { setImage($0) }.ignoresSafeArea()
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url), let img = UIImage(data: data) { setImage(img) }
        }
    }

    private var cover: some View {
        Menu {
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { showCamera = true } label: { Label(userStore.t("Tomar foto", "Take Photo", "Tirar foto"), systemImage: "camera") }
            }
            Button { showPhotos = true } label: { Label(userStore.t("Seleccionar foto", "Choose Photo", "Escolher foto"), systemImage: "photo.on.rectangle") }
            Button { showFiles = true } label: { Label(userStore.t("Seleccionar archivo", "Choose File", "Escolher arquivo"), systemImage: "folder") }
        } label: {
            ZStack {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Color(uiColor: .tertiarySystemBackground)
                }
                Image(systemName: "photo")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.black)
                    .frame(width: 58, height: 58)
                    .background(.white, in: Circle())
            }
            .frame(width: 180, height: 180)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func setImage(_ img: UIImage) {
        image = img
        imageChanged = true
    }

    private func save() {
        let file = imageChanged ? image.flatMap { PlaylistCoverStore.save($0) } : nil
        if let existing {
            userStore.updatePlaylist(existing.id) {
                $0.name = trimmed
                $0.updatedAt = Date()
                if let file {
                    PlaylistCoverStore.delete($0.coverFile)
                    $0.coverFile = file
                }
            }
        } else {
            var playlist = UserPlaylist(name: trimmed)
            playlist.folderID = folderID
            playlist.coverFile = file
            playlist.updatedAt = Date()
            userStore.playlists.insert(playlist, at: 0)
        }
        focused = false
        dismiss()
    }
}

private struct CameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.allowsEditing = true
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = (info[.editedImage] ?? info[.originalImage]) as? UIImage { parent.onImage(img) }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

// MARK: - Mover a carpeta

private struct MoveToFolderSheet: View {
    @EnvironmentObject private var userStore: UserStore
    @EnvironmentObject private var catalog: CatalogService
    @Environment(\.dismiss) private var dismiss

    let playlist: UserPlaylist
    @State private var current: UUID?
    @State private var query = ""
    @State private var showNewFolder = false
    @State private var folderName = ""

    private func matches(_ name: String) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query)
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(userStore.folders.filter { $0.parentID == current && matches($0.name) }) { folder in
                    Button { current = folder.id } label: {
                        HStack(spacing: 14) {
                            FolderArtwork(folder: folder, size: 48)
                            Text(folder.name)
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }
                    }
                    .foregroundStyle(.primary)
                }
                ForEach(userStore.playlists.filter { $0.folderID == current && matches($0.name) }) { item in
                    HStack(spacing: 14) {
                        PlaylistArtwork(playlist: item, size: 48)
                        Text(item.name)
                    }
                    .opacity(0.4)
                }
            }
            .listStyle(.plain)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic),
                        prompt: userStore.t("Buscar en playlists", "Search Playlists", "Buscar em playlists"))
            .navigationTitle(userStore.folders.first { $0.id == current }?.name
                             ?? userStore.t("Todas las playlists", "All Playlists", "Todas as playlists"))
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .top) {
                Text(userStore.t("Transferir “\(playlist.name)” a", "Move “\(playlist.name)” to", "Mover “\(playlist.name)” para"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        if current == nil { dismiss() }
                        else { current = userStore.folders.first { $0.id == current }?.parentID }
                    } label: { Image(systemName: current == nil ? "xmark" : "chevron.left") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        userStore.updatePlaylist(playlist.id) { $0.folderID = current }
                        let name = userStore.folders.first { $0.id == current }?.name ?? "Playlists"
                        withAnimation { userStore.playlistToast = name }
                        dismiss()
                    } label: { Image(systemName: "checkmark") }
                        .disabled(current == playlist.folderID)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        folderName = ""
                        showNewFolder = true
                    } label: { Image(systemName: "plus") }
                }
            }
            .alert(userStore.t("Nueva carpeta", "New Folder", "Nova pasta"), isPresented: $showNewFolder) {
                TextField(userStore.t("Nombre de carpeta", "Folder name", "Nome da pasta"), text: $folderName)
                Button(userStore.t("Cancelar", "Cancel", "Cancelar"), role: .cancel) {}
                Button(userStore.t("Crear", "Create", "Criar")) { userStore.createFolder(folderName, in: current) }
            }
        }
        .onAppear { current = nil }
    }
}

// MARK: - Detalle

struct PlaylistDetailView: View {
    @EnvironmentObject private var catalog: CatalogService
    @EnvironmentObject private var userStore: UserStore
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss

    private let playlistID: UUID
    @State private var showEditor = false
    @State private var confirmDeletePlaylist = false
    @State private var showAddMusic = false
    @State private var tint: Color?

    init(playlistID: UUID) {
        self.playlistID = playlistID
    }

    private var playlist: UserPlaylist? { userStore.playlists.first { $0.id == playlistID } }
    private var tracks: [PlayableTrack] { playlist?.trackIDs.compactMap { catalog.tracksByID[$0] } ?? [] }

    var body: some View {
        List {
            if let playlist {
                header(playlist)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                ForEach(tracks) { track in
                    TrackRowView(
                        track: track,
                        showArtwork: true,
                        onRemoveFromPlaylist: { userStore.removeTrack(track.id, from: playlistID) },
                        onTap: { play(from: track) }
                    )
                    .listRowBackground(Color.clear)
                    .swipeActions {
                        Button(role: .destructive) { userStore.removeTrack(track.id, from: playlistID) } label: {
                            Image(systemName: "trash")
                        }
                    }
                }
                Button { showAddMusic = true } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "plus")
                            .font(.system(size: 20))
                            .frame(width: 48, height: 48)
                            .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                        Text(userStore.t("Agregar música", "Add Music", "Adicionar música"))
                    }
                    .foregroundStyle(.primary)
                }
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background((tint ?? Color(uiColor: .systemBackground)).ignoresSafeArea())
        .environment(\.colorScheme, tint == nil ? systemScheme : .dark)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { showEditor = true } label: { Label(userStore.t("Editar", "Edit", "Editar"), systemImage: "pencil") }
                    Button(role: .destructive) {
                        confirmDeletePlaylist = true
                    } label: {
                        Label {
                            Text(userStore.t("Eliminar de la biblioteca", "Delete from Library", "Apagar da biblioteca"))
                        } icon: {
                            Image(systemName: "trash")
                                .font(.system(size: 14, weight: .medium))
                        }
                        .foregroundStyle(.red)
                    }
                    .tint(.red)
                } label: { Image(systemName: "ellipsis") }
            }
        }
        .task(id: "\(playlist?.coverFile ?? "")|\(tracks.first?.id ?? "")") { await loadTint() }
        .sheet(isPresented: $showEditor) { PlaylistEditorSheet(existing: playlist) }
        .sheet(isPresented: $showAddMusic) { AddMusicSheet(playlistID: playlistID) }
        .confirmationDialog(
            userStore.t("¿Eliminar playlist de la biblioteca?", "Delete playlist from Library?", "Apagar playlist da biblioteca?"),
            isPresented: $confirmDeletePlaylist,
            titleVisibility: .visible
        ) {
            Button(userStore.t("Eliminar de la biblioteca", "Delete from Library", "Apagar da biblioteca"), role: .destructive) {
                userStore.deletePlaylist(id: playlistID)
                dismiss()
            }
            Button(userStore.t("Cancelar", "Cancel", "Cancelar"), role: .cancel) {}
        }
    }

    @Environment(\.colorScheme) private var systemScheme

    private func header(_ playlist: UserPlaylist) -> some View {
        VStack(spacing: 6) {
            PlaylistArtwork(playlist: playlist, size: 260, radius: 10)
                .shadow(color: .black.opacity(0.3), radius: 16, y: 8)
                .padding(.bottom, 14)
            Text(playlist.name)
                .font(.system(size: 21, weight: .bold))
                .multilineTextAlignment(.center)
            Text(subtitle(playlist))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            if !tracks.isEmpty {
                PillButtons(
                    play: { if let first = tracks.first { play(from: first) } },
                    shuffle: {
                        userStore.updatePlaylist(playlistID) { $0.lastPlayedAt = Date() }
                        player.playShuffled(list: tracks, applyShuffleFilter: false, source: playlist?.name)
                    }
                )
                .padding(.top, 12)
            }
        }
    }

    private func subtitle(_ playlist: UserPlaylist) -> String {
        if let date = playlist.updatedAt, Date().timeIntervalSince(date) < 7 * 86_400 {
            return userStore.t("Actualizada recientemente", "Recently Updated", "Atualizada recentemente")
        }
        return "\(tracks.count) " + userStore.t("canciones", "songs", "músicas")
    }

    private func play(from track: PlayableTrack) {
        userStore.updatePlaylist(playlistID) { $0.lastPlayedAt = Date() }
        player.play(track: track, in: tracks, source: playlist?.name)
    }

    private func loadTint() async {
        var image = PlaylistCoverStore.image(playlist?.coverFile)
        if image == nil, let url = tracks.first?.coverURL ?? tracks.first?.thumbURL {
            image = await ImageCache.shared.load(url: url)
        }
        tint = image.flatMap { PlaylistCoverStore.tint(of: $0) }
    }
}

private struct AddMusicSheet: View {
    @EnvironmentObject private var catalog: CatalogService
    @EnvironmentObject private var userStore: UserStore
    @Environment(\.dismiss) private var dismiss

    let playlistID: UUID
    @State private var query = ""

    private var results: [PlayableTrack] {
        guard !query.isEmpty else { return catalog.allTracks }
        return catalog.allTracks.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.artist.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        let added = Set(userStore.playlists.first { $0.id == playlistID }?.trackIDs ?? [])
        NavigationStack {
            List(results) { track in
                Button { userStore.addTrack(track.id, to: playlistID) } label: {
                    HStack(spacing: 12) {
                        CachedCoverImage(url: track.thumbURL ?? track.coverURL, cornerRadius: 5)
                            .frame(width: 44, height: 44)
                        VStack(alignment: .leading) {
                            Text(track.title).lineLimit(1)
                            Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: added.contains(track.id) ? "checkmark" : "plus")
                    }
                }
                .foregroundStyle(.primary)
            }
            .listStyle(.plain)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic))
            .navigationTitle(userStore.t("Agregar música", "Add Music", "Adicionar música"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Image(systemName: "checkmark") }
                }
            }
        }
    }
}


// MARK: - Apple Music–style Red Star Artwork for Canciones favoritas
private struct FavouriteSongsArtwork: View {
    let size: CGFloat
    var radius: CGFloat = 10

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Color.white)
            Image(systemName: "star.fill")
                .font(.system(size: size * 0.52, weight: .bold))
                .foregroundStyle(Color(red: 0.99, green: 0.14, blue: 0.25))
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.12), radius: 4, x: 0, y: 2)
    }
}
