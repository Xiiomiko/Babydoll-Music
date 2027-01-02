import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var userStore: UserStore
    @ObservedObject private var ytDownloader = YouTubeDirectDownloader.shared
    @EnvironmentObject private var catalog: CatalogService
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var eqManager = EqualizerManager.shared
    @ObservedObject private var modeStore = AppModeStore.shared
    @Environment(\.openURL) private var openURL

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var showRenameAlert = false
    @State private var draftName = ""
    @State private var cacheSizeText = ""
    @State private var showCacheCleared = false
    @State private var showFolderPicker = false
    @State private var folderPickerError: String? = nil

    private var sleepTimerBinding: Binding<Int> {
        Binding(
            get: { player.sleepTimerMinutes },
            set: { player.setSleepTimer(minutes: $0) }
        )
    }

    private var shuffleFilterSummary: String {
        if !userStore.shuffleFilter.enabled {
            return userStore.t("Desactivado", "Off", "Desativado")
        }
        let excluded = userStore.totalExcludedShuffleCount
        if excluded == 0 {
            return userStore.t("Todos incluidos", "All included", "Todos incluídos")
        }
        switch userStore.language {
        case .en: return "\(excluded) excluded"
        case .pt: return "\(excluded) " + (excluded == 1 ? "excluída" : "excluídas")
        case .es: return "\(excluded) " + (excluded == 1 ? "excluida" : "excluidas")
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                // 1. Profile hero (Apple Account style: circular avatar + pencil badge + centered name + subtle actions)
                Section {
                    VStack(spacing: 10) {
                        Group {
                            if userStore.profileImage != nil {
                                Menu {
                                    Button {
                                        showPhotoPicker = true
                                    } label: {
                                        Label(userStore.t("Cambiar foto", "Change photo", "Alterar foto"), systemImage: "photo")
                                    }
                                    Button(role: .destructive) {
                                        userStore.setProfilePhoto(nil)
                                    } label: {
                                        Label {
                                            Text(userStore.t("Quitar foto", "Remove photo", "Remover foto"))
                                        } icon: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 14, weight: .medium))
                                        }
                                        .foregroundStyle(.red)
                                    }
                                    .tint(.red)
                                } label: {
                                    avatarWithPencil
                                }
                                .buttonStyle(.plain)
                            } else {
                                Button {
                                    showPhotoPicker = true
                                } label: {
                                    avatarWithPencil
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .accessibilityLabel(userStore.t("Editar foto de perfil", "Edit profile photo", "Editar foto de perfil"))

                        Text(userStore.profileName.isEmpty ? userStore.t("Tu nombre", "Your name", "Seu nome") : userStore.profileName)
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.center)
                            .lineLimit(1)
                            .padding(.horizontal, 24)
                            .onTapGesture {
                                draftName = userStore.profileName
                                showRenameAlert = true
                            }

                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)
                    .padding(.bottom, 6)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 2, trailing: 0))
                    .listRowBackground(Color.clear)
                }

                // 1b. Fuente de música (Modo híbrido: Babydoll R2 / YouTube Music)
                Section {
                    Picker(userStore.t("Fuente", "Source", "Fonte"), selection: $modeStore.mode) {
                        ForEach(AppSourceMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text(userStore.t("Fuente de música", "Music Source", "Fonte de música"))
                } footer: {
                    Text(modeStore.mode == .youtube
                         ? userStore.t("Modo YouTube Music activo: solo se muestran canciones de YouTube sin mezclar tu bucket de Cloudflare.",
                                       "YouTube Music mode active: only YouTube songs are shown, isolated from your Cloudflare bucket.",
                                       "Modo YouTube Music ativo: apenas músicas do YouTube são exibidas.")
                         : userStore.t("Modo Babydoll activo: tu catálogo privado en Cloudflare R2.",
                                       "Babydoll mode active: your private Cloudflare R2 catalog.",
                                       "Modo Babydoll ativo: seu catálogo privado no Cloudflare R2."))
                }

                // 2. Reproducción — Crossfade (matches #view-settings section 2)
                Section {
                    Toggle("Crossfade", isOn: $userStore.crossfadeEnabled)
                        .tint(.green)

                    if userStore.crossfadeEnabled {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(userStore.t("Duración", "Duration", "Duração"))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(Int(userStore.crossfadeDuration)) " + (Int(userStore.crossfadeDuration) == 1 ? userStore.t("segundo", "second", "segundo") : userStore.t("segundos", "seconds", "segundos")))
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            HStack(spacing: 8) {
                                Text("1 s").font(.caption2).foregroundStyle(.secondary)
                                Slider(value: $userStore.crossfadeDuration, in: 1...12, step: 1)
                                    .tint(.green)
                                Text("12 s").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    NavigationLink {
                        EqualizerView()
                    } label: {
                        HStack {
                            Text(userStore.t("Ecualizador", "Equalizer", "Equalizador"))
                            Spacer()
                            Text(eqManager.isEnabled ? eqManager.activeDisplayName : userStore.t("Desactivado", "Off", "Desligado"))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(
                        userStore.t("Amplificador de volumen", "Volume Booster", "Reforço de volume"),
                        isOn: $eqManager.volumeBoostEnabled
                    )
                    .tint(.green)

                    if eqManager.volumeBoostEnabled {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(userStore.t("Refuerzo", "Boost", "Reforço"))
                                    .font(.subheadline)
                                Spacer()
                                Text("+\(String(format: "%.1f", eqManager.volumeBoostDB)) dB")
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            HStack(spacing: 10) {
                                Text("0 dB").font(.caption2).foregroundStyle(.secondary)
                                Slider(value: $eqManager.volumeBoostDB, in: 0...9, step: 0.5)
                                    .tint(.green)
                                Text("+9 dB").font(.caption2).foregroundStyle(.secondary)
                            }
                            Text(userStore.t(
                                "Usa limitador suave para subir el volumen de canciones bajitas sin distorsión brusca.",
                                "Uses a soft limiter to boost quiet tracks without harsh distortion.",
                                "Usa limitador suave para aumentar músicas baixas sem distorção brusca."
                            ))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text(userStore.t("Reproducción", "Playback", "Reprodução"))
                } footer: {
                    Text(userStore.t(
                        "El principio y el final de las canciones se funden suavemente durante el tiempo que elijas.",
                        "The start and end of songs blend smoothly over the duration you choose.",
                        "O início e o final das músicas se misturam suavemente pelo tempo escolhido."
                    ))
                }

                // 3. Playback options (matches #view-settings section 3: Sleep Timer, Shuffle Filter, Listening Stats)
                Section {
                    Toggle(
                        userStore.t("Reproducción automática", "Autoplay", "Reprodução automática"),
                        isOn: $userStore.autoplayEnabled
                    )
                    .tint(.green)

                    Picker(
                        userStore.t("Portadas animadas", "Animated artwork", "Capas animadas"),
                        selection: $userStore.animatedArtworkMode
                    ) {
                        Text(userStore.t("Apagado", "Off", "Desligado")).tag(AnimatedArtworkMode.off)
                        Text(userStore.t("Solo disponibles", "Available only", "Apenas disponíveis")).tag(AnimatedArtworkMode.availableOnly)
                        Text(userStore.t("Forzar expandida", "Force expanded", "Forçar expandida")).tag(AnimatedArtworkMode.forceExpanded)
                    }

                    Picker(
                        userStore.t("Temporizador de sueño", "Sleep Timer", "Timer de suspensão"),
                        selection: sleepTimerBinding
                    ) {
                        Text(userStore.t("Apagado", "Off", "Desligado")).tag(0)
                        Text(userStore.t("15 minutos", "15 minutes", "15 minutos")).tag(15)
                        Text(userStore.t("30 minutos", "30 minutes", "30 minutos")).tag(30)
                        Text(userStore.t("60 minutos", "60 minutes", "60 minutos")).tag(60)
                        Text(userStore.t("Al terminar la canción", "End of song", "Ao fim da música")).tag(-1)
                    }

                    NavigationLink {
                        ShuffleFilterView()
                    } label: {
                        HStack {
                            Text(userStore.t("Filtro aleatorio", "Shuffle Filter", "Filtro aleatório"))
                            Spacer()
                            Text(shuffleFilterSummary)
                                .foregroundStyle(.secondary)
                        }
                    }

                    NavigationLink {
                        ListeningStatsView()
                    } label: {
                        HStack {
                            Text(userStore.t("Estadísticas de escucha", "Listening Stats", "Estatísticas"))
                            Spacer()
                            if userStore.totalPlays > 0 {
                                Text("\(userStore.totalPlays)")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }

                // 4. Apariencia y general (matches #view-settings section 4)
                Section(userStore.t("Apariencia y general", "Appearance & General", "Aparência e geral")) {
                    Picker(userStore.t("Apariencia", "Appearance", "Aparência"), selection: $userStore.theme) {
                        Text(userStore.t("Sistema", "System", "Sistema")).tag(AppTheme.system)
                        Text(userStore.t("Oscuro", "Dark", "Escuro")).tag(AppTheme.dark)
                        Text(userStore.t("Claro", "Light", "Claro")).tag(AppTheme.light)
                    }

                    Picker(userStore.t("Idioma", "Language", "Idioma"), selection: $userStore.language) {
                        ForEach(AppLanguage.allCases) { lang in
                            Text(lang.displayName).tag(lang)
                        }
                    }

                    Button {
                        userStore.resetLanguageToSystem()
                    } label: {
                        Label(
                            userStore.t("Usar idioma del iPhone", "Use iPhone language", "Usar idioma do iPhone"),
                            systemImage: "globe"
                        )
                    }

                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label(
                            userStore.t("Abrir Ajustes de idioma de iOS", "Open iOS Language Settings", "Abrir Ajustes de idioma do iOS"),
                            systemImage: "gear"
                        )
                    }
                }

                // 5. Datos y caché
                Section(userStore.t("Datos y caché", "Data & Cache", "Dados e cache")) {
                    Button {
                        Task { await catalog.loadCatalog(forceRefresh: true) }
                    } label: {
                        HStack {
                            Label(
                                userStore.t("Actualizar catálogo", "Refresh Catalog", "Atualizar catálogo"),
                                systemImage: "arrow.clockwise"
                            )
                            Spacer()
                            if catalog.isLoading {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }

                    if userStore.totalNotRecommendedCount > 0 {
                        Button {
                            userStore.clearAllNotRecommended()
                        } label: {
                            HStack {
                                Label(
                                    userStore.t("Restablecer no recomendados", "Reset Hidden Recommendations", "Redefinir não recomendados"),
                                    systemImage: "hand.thumbsdown"
                                )
                                Spacer()
                                Text("\(userStore.totalNotRecommendedCount)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Button {
                        UIPasteboard.general.string = LockScreenArtworkDiagnostics.shared.report()
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    } label: {
                        Label {
                            Text(userStore.t("Copiar diagnóstico de carátula animada", "Copy Animated Artwork Diagnostic", "Copiar diagnóstico da capa animada"))
                        } icon: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 15, weight: .medium))
                        }
                    }

                    Button {
                        UIPasteboard.general.string = WidgetStore.diagnosticsReport()
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    } label: {
                        Label {
                            Text(userStore.t("Copiar diagnóstico del widget", "Copy Widget Diagnostic", "Copiar diagnóstico do widget"))
                        } icon: {
                            Image(systemName: "rectangle.3.group")
                                .font(.system(size: 15, weight: .medium))
                        }
                    }

                    Button(role: .destructive) {
                        ImageCache.shared.clearAll()
                        catalog.clearCache()
                        AudioCache.shared.clearAll()
                        Task {
                            await LockScreenAnimatedArtworkCache.shared.clearCache()
                            await AnimatedArtworkService.shared.clearCache()
                            updateCacheSize()
                            showCacheCleared = true
                        }
                    } label: {
                        HStack {
                            Label {
                                Text(userStore.t("Limpiar caché", "Clear Cache", "Limpar cache"))
                                    .foregroundStyle(.red)
                            } icon: {
                                Image(systemName: "trash")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(.red)
                            }
                            Spacer()
                            Text(cacheSizeText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tint(.red)
                }

                // 6. Descargas (separado de Comunidad)
                Section {
                    Button {
                        showFolderPicker = true
                    } label: {
                        HStack {
                            Label(
                                userStore.t("Carpeta de descargas", "Downloads Folder", "Pasta de downloads"),
                                systemImage: "folder"
                            )
                            Spacer()
                            Text(ytDownloader.savedFolderName ?? userStore.t("Elegir", "Choose", "Escolher"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Toggle(isOn: $ytDownloader.downloadLyricsEnabled) {
                        Label(
                            userStore.t(
                                "Descargar letras sincronizadas",
                                "Download Synced Lyrics",
                                "Baixar letras sincronizadas"
                            ),
                            systemImage: "quote.bubble"
                        )
                    }
                    .tint(.green)

                    Button {
                        ytDownloader.useAppDownloadsFolder()
                    } label: {
                        Label(
                            userStore.t(
                                "Usar carpeta de la app (En mi iPhone)",
                                "Use App Folder (On My iPhone)",
                                "Usar pasta do app (No meu iPhone)"
                            ),
                            systemImage: "iphone.and.arrow.forward.inward"
                        )
                    }

                    if ytDownloader.savedFolderName != nil {
                        Button(role: .destructive) {
                            ytDownloader.clearFolder()
                        } label: {
                            Label {
                                Text(userStore.t("Restablecer carpeta de descargas", "Reset Downloads Folder", "Redefinir pasta de downloads"))
                                    .foregroundStyle(.red)
                            } icon: {
                                Image(systemName: "folder.badge.minus")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(.red)
                            }
                        }
                        .tint(.red)
                    }
                } header: {
                    Text(userStore.t("Descargas", "Downloads", "Downloads"))
                }

                // 7. Comunidad
                Section {
                    Button {
                        openURL(AppConfig.channelURL)
                    } label: {
                        Label(userStore.t("Canal principal", "Main Channel", "Canal principal"), systemImage: "paperplane.fill")
                    }

                    Button {
                        openURL(AppConfig.supportURL)
                    } label: {
                        Label(userStore.t("Soporte en Telegram", "Telegram Support", "Suporte no Telegram"), systemImage: "questionmark.circle")
                    }
                } header: {
                    Text(userStore.t("Comunidad", "Community", "Comunidade"))
                }

                // 8. Acerca de
                Section {
                    HStack {
                        Text(userStore.t("Versión", "Version", "Versão"))
                        Spacer()
                        Text(AppConfig.appVersion)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text(userStore.t("Acerca de", "About", "Sobre"))
                }
            }
            .trackDockScroll()
            .settingsHeader(userStore.t("Ajustes", "Settings", "Ajustes"))
            .onAppear {
                updateCacheSize()
                userStore.refreshShuffleTree(from: catalog)
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        await MainActor.run {
                            userStore.setProfilePhoto(image)
                        }
                    }
                }
            }
            .alert(
                userStore.t("Caché limpiada", "Cache Cleared", "Cache limpo"),
                isPresented: $showCacheCleared
            ) {
                Button("OK", role: .cancel) {}
            }
            .photosPicker(isPresented: $showPhotoPicker, selection: $selectedPhotoItem, matching: .images)
            .fileImporter(
                isPresented: $showFolderPicker,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    if case .failure(let error) = ytDownloader.savePickedFolderURL(url) {
                        folderPickerError = error.localizedDescription
                    }
                case .failure(let error):
                    folderPickerError = error.localizedDescription
                }
            }
            .alert(
                userStore.t("No se pudo guardar la carpeta", "Couldn't Save Folder", "Não foi possível salvar a pasta"),
                isPresented: Binding(
                    get: { folderPickerError != nil },
                    set: { if !$0 { folderPickerError = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(folderPickerError ?? "")
            }
            .alert(
                userStore.t("Cambiar nombre", "Change Name", "Alterar nome"),
                isPresented: $showRenameAlert
            ) {
                TextField(userStore.t("Tu nombre", "Your name", "Seu nome"), text: $draftName)
                Button(userStore.t("Guardar", "Save", "Salvar")) {
                    let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        userStore.profileName = trimmed
                    }
                }
                Button(userStore.t("Cancelar", "Cancel", "Cancelar"), role: .cancel) {}
            }
        }
        .tint(.primary)
    }

    private var avatarWithPencil: some View {
        ZStack(alignment: .bottomTrailing) {
            ProfileAvatarView(
                image: userStore.profileImage,
                name: userStore.profileName,
                size: 96
            )

            ZStack {
                Circle()
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
                Image(systemName: "pencil")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.primary)
            }
            .frame(width: 28, height: 28)
            .overlay(
                Circle()
                    .strokeBorder(Color(uiColor: .systemGroupedBackground), lineWidth: 2.5)
            )
            .offset(x: 1, y: 1)
        }
    }

    private func updateCacheSize() {
        let total = ImageCache.shared.cacheSizeBytes()
            + catalog.diskCacheBytes()
            + AudioCache.shared.sizeBytes()
            + LockScreenAnimatedArtworkCache.diskCacheBytesSync()
        cacheSizeText = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }
}

// MARK: - Hierarchical Shuffle Filter Views (matches #view-shuffle-filter in index.html)

@MainActor
private enum ShuffleFilterFormatting {
    static func pluralSongs(_ n: Int, userStore: UserStore) -> String {
        switch userStore.language {
        case .en: return "\(n) " + (n == 1 ? "song" : "songs")
        case .pt: return "\(n) " + (n == 1 ? "música" : "músicas")
        case .es: return "\(n) " + (n == 1 ? "canción" : "canciones")
        }
    }

    static func pluralExcluded(_ n: Int, userStore: UserStore) -> String {
        switch userStore.language {
        case .en: return "\(n) excluded"
        case .pt: return "\(n) " + (n == 1 ? "excluída" : "excluídas")
        case .es: return "\(n) " + (n == 1 ? "excluida" : "excluidas")
        }
    }

    static func pluralAllowed(_ n: Int, userStore: UserStore) -> String {
        switch userStore.language {
        case .en: return "\(n) allowed"
        case .pt: return "\(n) " + (n == 1 ? "permitida" : "permitidas")
        case .es: return "\(n) " + (n == 1 ? "permitida" : "permitidas")
        }
    }
}

struct ShuffleFilterView: View {
    @EnvironmentObject private var userStore: UserStore
    @EnvironmentObject private var catalog: CatalogService

    @State private var query = ""
    @State private var toastMessage: String?

    private var tree: ShuffleFilterTree { userStore.shuffleTree }
    private var isMasterOn: Bool { userStore.shuffleFilter.enabled }
    private var hasOverrides: Bool { userStore.hasShuffleFilterOverrides }

    private var masterFooter: String {
        if isMasterOn {
            return userStore.t(
                "Desactívalo cuando quieras escuchar todo el catálogo en aleatorio sin perder tu selección. Las playlists y las canciones que elijas manualmente siempre se reproducen.",
                "Turn this off anytime to play your entire catalog in shuffle without losing your selections. Playlists and songs you pick manually always play.",
                "Desative quando quiser ouvir todo o catálogo no aleatório sem perder sua seleção. Playlists e músicas escolhidas manualmente sempre tocam."
            )
        } else {
            return userStore.t(
                "El filtro está en pausa. Tu selección sigue guardada y volverá a aplicarse cuando lo actives.",
                "Filter is paused. Your saved selections remain stored and will apply again when you turn this on.",
                "O filtro está pausado. Sua seleção continua salva e voltará a valer quando você ativar."
            )
        }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var matchedNodes: [ShuffleFilterNode] {
        guard !trimmedQuery.isEmpty else { return [] }
        return Array(tree.orderedNodes.filter {
            $0.title.lowercased().contains(trimmedQuery)
        }.prefix(60))
    }

    private var matchedTracks: [ShuffleFilterTrack] {
        guard !trimmedQuery.isEmpty else { return [] }
        return Array(tree.orderedTracks.filter {
            $0.title.lowercased().contains(trimmedQuery)
        }.prefix(80))
    }

    var body: some View {
        List {
            // 1. Master toggle + footer
            Section {
                Toggle(
                    userStore.t("Activar filtro", "Enable filter", "Ativar filtro"),
                    isOn: $userStore.shuffleFilter.enabled
                )
                .tint(.green)
            } footer: {
                Text(masterFooter)
            }

            // 2. Tree or Search results
            Group {
                if trimmedQuery.isEmpty {
                    let albums = tree.roots.filter { $0.kind == .album }
                    let singles = tree.roots.filter { $0.kind == .single }
                    let collabs = tree.roots.filter { $0.kind == .collab }

                    if !albums.isEmpty {
                        Section(userStore.t("Álbumes", "Albums", "Álbuns")) {
                            ForEach(albums) { node in
                                ShuffleFilterNodeRow(node: node, isSectionIcon: false)
                            }
                        }
                    }

                    if !singles.isEmpty {
                        Section(userStore.t("Singles y EPs", "Singles & EPs", "Singles e EPs")) {
                            ForEach(singles) { node in
                                ShuffleFilterNodeRow(node: node, isSectionIcon: false)
                            }
                        }
                    }

                    if !collabs.isEmpty {
                        Section(userStore.t("Colaboraciones", "Collaborations", "Colaborações")) {
                            ForEach(collabs) { node in
                                ShuffleFilterNodeRow(node: node, isSectionIcon: false)
                            }
                        }
                    }

                    if tree.roots.isEmpty {
                        Section {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text(userStore.t("Cargando catálogo...", "Loading catalog...", "Carregando catálogo..."))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } else {
                    if matchedNodes.isEmpty && matchedTracks.isEmpty {
                        Section {
                            ContentUnavailableView(
                                userStore.t("Sin resultados", "No matches found", "Sem resultados"),
                                systemImage: "magnifyingglass"
                            )
                            .listRowBackground(Color.clear)
                        }
                    } else {
                        if !matchedNodes.isEmpty {
                            Section(
                                userStore.t("Álbumes", "Albums", "Álbuns") + " / " +
                                userStore.t("Secciones", "Sections", "Seções")
                            ) {
                                ForEach(matchedNodes) { node in
                                    ShuffleFilterNodeRow(node: node, isSectionIcon: node.kind == .section)
                                }
                            }
                        }
                        if !matchedTracks.isEmpty {
                            Section(userStore.t("Canciones", "Songs", "Músicas")) {
                                ForEach(matchedTracks) { track in
                                    ShuffleFilterTrackRow(track: track)
                                }
                            }
                        }
                    }
                }

                if hasOverrides {
                    Section {
                        Button(role: .destructive) {
                            resetAll()
                        } label: {
                            HStack {
                                Spacer()
                                Text(userStore.t("Restablecer todo", "Reset all exclusions", "Redefinir tudo"))
                                    .fontWeight(.medium)
                                Spacer()
                            }
                        }
                    }
                }
            }
            .opacity(isMasterOn ? 1.0 : 0.45)
        }
        .listStyle(.insetGrouped)
        .navigationTitle(userStore.t("Filtro aleatorio", "Shuffle Filter", "Filtro aleatório"))
        .navigationBarTitleDisplayMode(.large)
        .searchable(
            text: $query,
            prompt: userStore.t(
                "Buscar álbum, sección o canción...",
                "Search albums, sections or songs...",
                "Buscar álbum, seção ou música..."
            )
        )
        .toolbar {
            if hasOverrides {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        resetAll()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .accessibilityLabel(userStore.t("Restablecer todo", "Reset all exclusions", "Redefinir tudo"))
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let toastMessage {
                Text(toastMessage)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.82), in: Capsule())
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: toastMessage)
        .onAppear {
            userStore.refreshShuffleTree(from: catalog)
        }
    }

    private func resetAll() {
        userStore.resetShuffleFilters()
        toastMessage = userStore.t(
            "Todas las canciones vuelven a sonar en aleatorio",
            "All songs included in shuffle again",
            "Todas as músicas voltaram ao aleatório"
        )
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            await MainActor.run {
                toastMessage = nil
            }
        }
    }
}

struct ShuffleFilterNodeView: View {
    @EnvironmentObject private var userStore: UserStore
    let node: ShuffleFilterNode

    private var stats: ShuffleFilterNodeStats {
        userStore.statsForShuffleNode(node)
    }

    private var nodeSwitchBinding: Binding<Bool> {
        Binding(
            get: { userStore.statsForShuffleNode(node).switchOn },
            set: { _ in userStore.toggleShuffleNode(node.key) }
        )
    }

    private var headerDescription: String {
        switch stats.mode {
        case .none:
            return userStore.t("Excluido", "Excluded", "Excluído") + " · " + ShuffleFilterFormatting.pluralSongs(stats.total, userStore: userStore)
        case .partial:
            return ShuffleFilterFormatting.pluralAllowed(stats.allowed, userStore: userStore) + " · " + ShuffleFilterFormatting.pluralExcluded(stats.excluded, userStore: userStore)
        case .all:
            return ShuffleFilterFormatting.pluralSongs(stats.total, userStore: userStore)
        }
    }

    var body: some View {
        List {
            // Node header card
            Section {
                HStack(spacing: 12) {
                    if let url = node.coverURL {
                        CachedCoverImage(url: url, cornerRadius: 6)
                            .frame(width: 54, height: 54)
                            .opacity(stats.switchOn ? 1.0 : 0.45)
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.blue.opacity(0.14))
                            Image(systemName: "folder.fill")
                                .font(.system(size: 24))
                                .foregroundStyle(.blue)
                        }
                        .frame(width: 54, height: 54)
                        .opacity(stats.switchOn ? 1.0 : 0.45)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(node.title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text(headerDescription)
                            .font(.caption)
                            .foregroundStyle(stats.mode == .none ? .red : (stats.mode == .partial ? .orange : .secondary))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    Toggle("", isOn: nodeSwitchBinding)
                        .labelsHidden()
                        .tint(.green)
                }
                .padding(.vertical, 4)
            }

            if !node.children.isEmpty {
                Section(userStore.t("Secciones", "Sections", "Seções")) {
                    ForEach(node.children) { child in
                        ShuffleFilterNodeRow(node: child, isSectionIcon: true)
                    }
                }
            }

            if !node.tracks.isEmpty {
                Section(userStore.t("Canciones", "Songs", "Músicas")) {
                    ForEach(node.tracks) { track in
                        ShuffleFilterTrackRow(track: track)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .opacity(userStore.shuffleFilter.enabled ? 1.0 : 0.45)
        .navigationTitle(node.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ShuffleFilterNodeRow: View {
    @EnvironmentObject private var userStore: UserStore
    let node: ShuffleFilterNode
    let isSectionIcon: Bool

    private var stats: ShuffleFilterNodeStats {
        userStore.statsForShuffleNode(node)
    }

    private var switchBinding: Binding<Bool> {
        Binding(
            get: { userStore.statsForShuffleNode(node).switchOn },
            set: { _ in userStore.toggleShuffleNode(node.key) }
        )
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let url = node.coverURL, !isSectionIcon {
            CachedCoverImage(url: url, cornerRadius: 6)
                .frame(width: 44, height: 44)
        } else if isSectionIcon {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.blue.opacity(0.14))
                Image(systemName: "folder.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(.blue)
            }
            .frame(width: 44, height: 44)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.secondary.opacity(0.14))
                Image(systemName: "opticaldisc.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 44, height: 44)
        }
    }

    @ViewBuilder
    private var subtitleView: some View {
        switch stats.mode {
        case .none:
            HStack(spacing: 5) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 7, height: 7)
                Text(userStore.t("Excluido", "Excluded", "Excluído"))
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        case .partial:
            let detail = stats.allowed <= stats.excluded
                ? ShuffleFilterFormatting.pluralAllowed(stats.allowed, userStore: userStore)
                : ShuffleFilterFormatting.pluralExcluded(stats.excluded, userStore: userStore)
            HStack(spacing: 5) {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 7, height: 7)
                Text(userStore.t("Parcial", "Partial", "Parcial") + " · " + detail)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        case .all:
            Text(ShuffleFilterFormatting.pluralSongs(stats.total, userStore: userStore))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            if node.hasDrill {
                NavigationLink {
                    ShuffleFilterNodeView(node: node)
                } label: {
                    HStack(spacing: 12) {
                        thumbnail
                            .opacity(stats.switchOn ? 1.0 : 0.45)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(node.title)
                                .font(.body.weight(.medium))
                                .foregroundStyle(stats.switchOn ? .primary : .secondary)
                                .lineLimit(1)
                            subtitleView
                        }
                    }
                }
            } else {
                Button {
                    userStore.toggleShuffleNode(node.key)
                } label: {
                    HStack(spacing: 12) {
                        thumbnail
                            .opacity(stats.switchOn ? 1.0 : 0.45)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(node.title)
                                .font(.body.weight(.medium))
                                .foregroundStyle(stats.switchOn ? .primary : .secondary)
                                .lineLimit(1)
                            subtitleView
                        }
                        Spacer(minLength: 4)
                    }
                }
                .buttonStyle(.plain)
            }

            Toggle("", isOn: switchBinding)
                .labelsHidden()
                .tint(.green)
                .fixedSize()
        }
        .padding(.vertical, 2)
    }
}

private struct ShuffleFilterTrackRow: View {
    @EnvironmentObject private var userStore: UserStore
    let track: ShuffleFilterTrack

    private var isOn: Bool {
        userStore.evalShuffleChain(track.chain, trackKey: track.key, ignoreMaster: true)
    }

    private var switchBinding: Binding<Bool> {
        Binding(
            get: { userStore.evalShuffleChain(track.chain, trackKey: track.key, ignoreMaster: true) },
            set: { _ in userStore.toggleShuffleTrack(code: track.code, pos: track.pos) }
        )
    }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                userStore.toggleShuffleTrack(code: track.code, pos: track.pos)
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.secondary.opacity(0.14))
                        Image(systemName: "music.note")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(isOn ? .primary : .secondary)
                    }
                    .frame(width: 38, height: 38)
                    .opacity(isOn ? 1.0 : 0.45)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.body)
                            .foregroundStyle(isOn ? .primary : .secondary)
                            .lineLimit(1)
                        if isOn {
                            Text("#\(track.pos)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(Color.red)
                                    .frame(width: 7, height: 7)
                                Text(userStore.t("Excluido", "Excluded", "Excluído"))
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                    Spacer(minLength: 4)
                }
            }
            .buttonStyle(.plain)

            Toggle("", isOn: switchBinding)
                .labelsHidden()
                .tint(.green)
                .fixedSize()
        }
        .padding(.vertical, 1)
    }
}

struct ListeningStatsView: View {
    @EnvironmentObject private var userStore: UserStore
    @EnvironmentObject private var catalog: CatalogService
    @EnvironmentObject private var player: AudioPlayerManager
    @StateObject private var historyStore = ListeningHistoryStore.shared

    private enum TopTab: String, CaseIterable, Identifiable {
        case tracks, artists, albums
        var id: String { rawValue }
    }

    @State private var selectedRange: ListeningTimeRange = .allTime
    @State private var selectedTab: TopTab = .tracks
    @State private var showResetConfirm = false
    @State private var showImporter = false
    @State private var importResultMessage: String?
    @State private var showImportResult = false
    @State private var exportURL: URL?
    @State private var showShareSheet = false

    private var stats: ListeningStatsSnapshot {
        _ = historyStore.revision
        return historyStore.computeStats(range: selectedRange)
    }

    private var hasAnyData: Bool {
        stats.totalPlays > 0 || !stats.topTracks.isEmpty || userStore.totalPlays > 0
    }

    private var formattedTotalTime: String {
        if stats.totalMinutes >= 120 {
            return String(format: "%.1f h", stats.totalHours)
        }
        return "\(stats.totalMinutes) min"
    }

    private var displayedItems: [RankedListeningItem] {
        switch selectedTab {
        case .tracks: return stats.topTracks
        case .artists: return stats.topArtists
        case .albums: return stats.topAlbums
        }
    }

    var body: some View {
        List {
            // Selector de periodo (como Spotify / Apple Music Replay)
            Section {
                Picker(userStore.t("Periodo", "Range", "Período"), selection: $selectedRange) {
                    ForEach(ListeningTimeRange.allCases) { range in
                        Text(range.shortTitle(t: userStore.t)).tag(range)
                    }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                .listRowBackground(Color.clear)
            }

            // KPIs principales
            Section {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    statBox(
                        value: "\(stats.totalPlays > 0 ? stats.totalPlays : userStore.totalPlays)",
                        label: userStore.t("Reproducciones", "Plays", "Reproduções")
                    )
                    statBox(
                        value: formattedTotalTime,
                        label: userStore.t("Tiempo", "Time", "Tempo")
                    )
                    statBox(
                        value: "\(stats.uniqueArtists)",
                        label: userStore.t("Artistas", "Artists", "Artistas")
                    )
                    statBox(
                        value: "\(stats.currentStreakDays)d",
                        label: userStore.t("Racha", "Streak", "Sequência")
                    )
                    statBox(
                        value: "\(Int((stats.completionRate * 100).rounded()))%",
                        label: userStore.t("Completadas", "Completed", "Completas")
                    )
                    statBox(
                        value: stats.peakTimeSlotLabel,
                        label: userStore.t("Franja top", "Peak Time", "Horário top")
                    )
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                .listRowBackground(Color.clear)
            }

            // Importar / Exportar historial
            Section {
                Button {
                    showImporter = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.blue)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(userStore.t("Importar historial", "Import History", "Importar histórico"))
                                .foregroundStyle(.primary)
                            Text(userStore.t(
                                "Spotify (JSON/ZIP), Apple Music (CSV/ZIP) o Babydoll",
                                "Spotify (JSON/ZIP), Apple Music (CSV/ZIP) or Babydoll",
                                "Spotify (JSON/ZIP), Apple Music (CSV/ZIP) ou Babydoll"
                            ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if historyStore.isImporting {
                            ProgressView()
                        }
                    }
                }
                .disabled(historyStore.isImporting)

                Button {
                    if let url = historyStore.writeTempExportFile(format: "json") {
                        exportURL = url
                        showShareSheet = true
                    }
                } label: {
                    Label(
                        userStore.t("Exportar historial (JSON portable)", "Export History (Portable JSON)", "Exportar histórico (JSON)"),
                        systemImage: "square.and.arrow.up"
                    )
                }
                .disabled(historyStore.events.isEmpty)

                Button {
                    if let url = historyStore.writeTempExportFile(format: "csv") {
                        exportURL = url
                        showShareSheet = true
                    }
                } label: {
                    Label(
                        userStore.t("Exportar historial (CSV)", "Export History (CSV)", "Exportar histórico (CSV)"),
                        systemImage: "tablecells"
                    )
                }
                .disabled(historyStore.events.isEmpty)
            } header: {
                Text(userStore.t("Historial portátil", "Portable History", "Histórico portátil"))
            } footer: {
                Text(userStore.t(
                    "Los datos se guardan en tu iPhone con tiempo real escuchado (regla de 30s / 50%) y sin duplicados al reimportar. Puedes exportar el JSON para respaldarlo o moverlo a otra app en el futuro.",
                    "Data is stored on your iPhone using real listening time (30s / 50% rule) with deduplication. Export the JSON anytime to back up or move it to another app.",
                    "Os dados são salvos no iPhone com tempo real ouvido e sem duplicatas ao reimportar."
                ))
            }

            // Desglose por origen
            if !stats.sourceCounts.isEmpty {
                Section(userStore.t("Por origen", "By Source", "Por origem")) {
                    ForEach(ListeningSource.allCases, id: \.self) { src in
                        if let count = stats.sourceCounts[src], count > 0 {
                            HStack {
                                Text(src.displayName)
                                Spacer()
                                Text("\(count)")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
            }

            // Rankings: Canciones / Artistas / Álbumes
            if !hasAnyData {
                Section {
                    ContentUnavailableView(
                        userStore.t("Aún no hay estadísticas", "No Stats Yet", "Sem estatísticas ainda"),
                        systemImage: "chart.bar",
                        description: Text(userStore.t(
                            "Reproduce canciones o importa tu historial de Spotify / Apple Music para ver tu resumen aquí.",
                            "Play songs or import your Spotify / Apple Music history to see your recap here.",
                            "Ouça músicas ou importe seu histórico para ver seu resumo aqui."
                        ))
                    )
                    .listRowBackground(Color.clear)
                }
            } else {
                Section {
                    Picker("", selection: $selectedTab) {
                        Text(userStore.t("Canciones", "Songs", "Músicas")).tag(TopTab.tracks)
                        Text(userStore.t("Artistas", "Artists", "Artistas")).tag(TopTab.artists)
                        Text(userStore.t("Álbumes", "Albums", "Álbuns")).tag(TopTab.albums)
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    .listRowBackground(Color.clear)

                    ForEach(Array(displayedItems.enumerated()), id: \.element.id) { idx, entry in
                        let rowContent = HStack(spacing: 12) {
                            Text("\(idx + 1)")
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 24)
                            if let raw = entry.coverURLString, let url = URL(string: raw) {
                                CachedCoverImage(url: url, cornerRadius: selectedTab == .artists ? 22 : 6)
                                    .frame(width: 44, height: 44)
                            } else {
                                RoundedRectangle(cornerRadius: selectedTab == .artists ? 22 : 6, style: .continuous)
                                    .fill(Color.secondary.opacity(0.16))
                                    .frame(width: 44, height: 44)
                                    .overlay {
                                        Image(systemName: selectedTab == .artists ? "person.fill" : (selectedTab == .albums ? "square.stack.fill" : "music.note"))
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if !entry.subtitle.isEmpty {
                                    Text(entry.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 1) {
                                Text("\(entry.plays)")
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.primary)
                                Text("\(entry.msPlayed / 60_000) min")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)

                        if selectedTab == .tracks,
                           let tid = entry.trackID,
                           let catalogTrack = catalog.tracksByID[tid] {
                            Button {
                                player.play(track: catalogTrack, in: [catalogTrack])
                            } label: {
                                rowContent
                            }
                        } else {
                            rowContent
                        }
                    }
                } header: {
                    Text(userStore.t("Top del periodo", "Top of Period", "Top do período"))
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(userStore.t("Estadísticas", "Stats", "Estatísticas"))
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) {
                    showResetConfirm = true
                } label: {
                    Text(userStore.t("Limpiar", "Clear", "Limpar"))
                }
                .disabled(historyStore.events.isEmpty && userStore.totalPlays == 0)
            }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.json, .commaSeparatedText, .zip],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                Task {
                    let summary = await historyStore.importFiles(urls: urls)
                    let sources = summary.detectedSources.sorted().joined(separator: ", ")
                    var lines: [String] = [
                        userStore.t(
                            "Importadas: \(summary.importedCount)",
                            "Imported: \(summary.importedCount)",
                            "Importadas: \(summary.importedCount)"
                        )
                    ]
                    if summary.duplicateCount > 0 {
                        lines.append(userStore.t(
                            "Duplicadas omitidas: \(summary.duplicateCount)",
                            "Duplicates skipped: \(summary.duplicateCount)",
                            "Duplicadas ignoradas: \(summary.duplicateCount)"
                        ))
                    }
                    if !sources.isEmpty {
                        lines.append(userStore.t("Origen: \(sources)", "Source: \(sources)", "Origem: \(sources)"))
                    }
                    if let firstErr = summary.errors.first {
                        lines.append(firstErr)
                    }
                    importResultMessage = lines.joined(separator: "\n")
                    showImportResult = true
                }
            case .failure(let error):
                importResultMessage = error.localizedDescription
                showImportResult = true
            }
        }
        .sheet(isPresented: $showShareSheet) {
            if let url = exportURL {
                ShareLink(item: url) {
                    Label(userStore.t("Compartir archivo", "Share File", "Compartilhar arquivo"), systemImage: "square.and.arrow.up")
                }
                .presentationDetents([.height(140)])
                .padding()
            }
        }
        .alert(
            userStore.t("Importación finalizada", "Import Complete", "Importação concluída"),
            isPresented: $showImportResult
        ) {
            Button(userStore.t("Listo", "Done", "Pronto"), role: .cancel) {}
        } message: {
            Text(importResultMessage ?? "")
        }
        .confirmationDialog(
            userStore.t("¿Borrar todo el historial y estadísticas?", "Clear all history and stats?", "Limpar histórico e estatísticas?"),
            isPresented: $showResetConfirm,
            titleVisibility: .visible
        ) {
            Button(userStore.t("Borrar", "Clear", "Limpar"), role: .destructive) {
                historyStore.resetAllHistory()
                userStore.resetListeningStats()
            }
            Button(userStore.t("Cancelar", "Cancel", "Cancelar"), role: .cancel) {}
        }
    }

    private func statBox(value: String, label: String) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(size: 24, weight: .bold).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.62)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
