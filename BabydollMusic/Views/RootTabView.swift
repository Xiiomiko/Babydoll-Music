import SwiftUI
import UIKit
import LNPopupUI

extension View {
    /// Kept as a no-op helper so child ScrollViews stay clean; iOS 26+ TabView minimizes natively when a track is loaded.
    func trackDockScroll() -> some View {
        self
    }
}


struct YouTubeAlbumRoute: Identifiable, Hashable {
    var id: String { browseId }
    let title: String
    let artist: String
    let subtitle: String
    let browseId: String
    let coverURL: URL?
}

@MainActor
final class AppNavigationRouter: ObservableObject {
    static let shared = AppNavigationRouter()
    @Published var pendingBabydollAlbum: CatalogNode? = nil
    @Published var pendingBabydollArtist: BabydollArtistEntry? = nil
    @Published var pendingYTArtist: YouTubeArtistRef? = nil
    @Published var pendingYTAlbum: YouTubeAlbumRoute? = nil
}

struct RootTabView: View {
    @EnvironmentObject private var userStore: UserStore
    @EnvironmentObject private var catalog: CatalogService
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var modeStore = AppModeStore.shared

    @ObservedObject private var router = AppNavigationRouter.shared
    @State private var selectedTab: Int = 0

    var body: some View {
        Group {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                nativeLiquidGlassTabView
            } else {
                legacyTabView
            }
            #else
            legacyTabView
            #endif
        }
        .popup(
            isBarPresented: Binding(
                get: { player.currentTrack != nil },
                set: { presented in
                    if !presented {
                        player.isNowPlayingPresented = false
                    }
                }
            ),
            isPopupOpen: $player.isNowPlayingPresented
        ) {
            NowPlayingPopupContent(
                onGoToAlbum: { track in
                    player.isNowPlayingPresented = false
                    if track.code == "yt" {
                        Task { @MainActor in
                            if let album = await YouTubeMusicService.shared.resolveAlbum(for: track) {
                                let route = YouTubeAlbumRoute(
                                    title: album.title,
                                    artist: track.artist,
                                    subtitle: album.subtitle,
                                    browseId: album.browseId,
                                    coverURL: album.coverURL ?? track.coverURL
                                )
                                selectedTab = 0
                                try? await Task.sleep(nanoseconds: 220_000_000)
                                router.pendingYTAlbum = route
                            }
                        }
                    } else {
                        let pool = catalog.albums + catalog.singlesAndEPs + catalog.collaborations
                        if let matched = findNode(matching: track.collectionTitle, in: pool) {
                            selectedTab = 0
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                                router.pendingBabydollAlbum = matched
                            }
                        }
                    }
                },
                onGoToArtist: {
                    let active = player.currentTrack
                    player.isNowPlayingPresented = false
                    if let active, active.code == "yt" {
                        let ref = YouTubeArtistRef(
                            id: active.id,
                            name: active.artist,
                            browseId: YouTubeMusicService.shared.cachedArtistBrowseId(for: active),
                            avatarURL: active.coverURL
                        )
                        selectedTab = 0
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                            router.pendingYTArtist = ref
                        }
                    } else {
                        let ariana = BabydollArtistEntry(
                            normalizedKey: "ariana grande",
                            name: "Ariana Grande",
                            isMainArtist: true,
                            tracks: catalog.allTracks,
                            fallbackCoverURL: nil
                        )
                        selectedTab = 0
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                            router.pendingBabydollArtist = ariana
                        }
                    }
                }
            )
            .environmentObject(player)
            .environmentObject(userStore)
        }
        .popupInteractionStyle(.drag)
        .popupBarProgressViewStyle(.none)
        .popupCloseButtonStyle(.none)
        .popupBarInheritsBottomBarMetrics(true)
        .popupBarMarqueeScrollEnabled(true)
        .tint(.white)

    }

    private func findNode(matching title: String, in nodes: [CatalogNode]) -> CatalogNode? {
        let needle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return nil }
        for node in nodes {
            if node.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == needle {
                return node
            }
            if let sections = node.sections, let found = findNode(matching: title, in: sections) {
                return found
            }
        }
        return nil
    }

    // MARK: - Native iOS 26+ Apple Music Liquid Glass Dock (exact iKoda pattern: RootView.swift:101-105, 136-139)
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private var nativeLiquidGlassTabView: some View {
        baseNativeTabView
            .tint(Color(red: 0.04, green: 0.52, blue: 1.0))
            .tabBarMinimizeBehavior(player.currentTrack != nil ? .onScrollDown : .never)
            .scrollEdgeEffectStyle(.soft, for: .all)
    }

    @available(iOS 26.0, *)
    private var baseNativeTabView: some View {
        TabView(selection: $selectedTab) {
            Tab(userStore.t("Inicio", "Home", "Início"), image: "TabHome", value: 0) {
                if modeStore.mode == .youtube {
                    YouTubeHomeView(
                        onOpenSettings: { selectedTab = 2 },
                        onOpenSearch: { selectedTab = 3 }
                    )
                } else {
                    HomeView(onOpenSettings: { selectedTab = 2 })
                }
            }

            Tab(userStore.t("Biblioteca", "Library", "Biblioteca"), image: "TabLibrary", value: 1) {
                LibraryView(onOpenSettings: { selectedTab = 2 })
            }

            Tab(userStore.t("Ajustes", "Settings", "Ajustes"), systemImage: "gearshape.fill", value: 2) {
                SettingsView()
            }

            Tab(userStore.t("Buscar", "Search", "Buscar"), systemImage: "magnifyingglass", value: 3, role: .search) {
                NavigationStack {
                    SearchView()
                }
            }
        }
    }
    #endif

    // MARK: - Fallback for iOS 17–25
    private var legacyTabView: some View {
        TabView(selection: $selectedTab) {
            Group {
                if modeStore.mode == .youtube {
                    YouTubeHomeView(
                        onOpenSettings: { selectedTab = 2 },
                        onOpenSearch: { selectedTab = 3 }
                    )
                } else {
                    HomeView(onOpenSettings: { selectedTab = 2 })
                }
            }
                .tabItem {
                    Label(userStore.t("Inicio", "Home", "Início"), image: "TabHome")
                }
                .tag(0)

            LibraryView(onOpenSettings: { selectedTab = 2 })
                .tabItem {
                    Label(userStore.t("Biblioteca", "Library", "Biblioteca"), image: "TabLibrary")
                }
                .tag(1)

            SettingsView()
                .tabItem {
                    Label(userStore.t("Ajustes", "Settings", "Ajustes"), systemImage: "gearshape.fill")
                }
                .tag(2)

            NavigationStack {
                SearchView()
            }
            .tabItem {
                Label(userStore.t("Buscar", "Search", "Buscar"), systemImage: "magnifyingglass")
            }
            .tag(3)
        }
        .tint(Color(red: 0.04, green: 0.52, blue: 1.0))
    }
}

/// Real LNPopupUI content wrapper providing native `LNPopupController` interaction_automatic
/// animation AND native `_LNPopupTitlesPagingController` horizontal swipe via `.popupItems(...)`.
private struct NowPlayingPopupContent: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var userStore: UserStore
    @Environment(\.popupBarPlacement) private var popupBarPlacement

    var onGoToAlbum: (PlayableTrack) -> Void
    var onGoToArtist: () -> Void

    @State private var artworkImages: [String: UIImage] = [:]

    private var selectedIndexBinding: Binding<Int> {
        Binding(
            get: {
                guard !player.queue.isEmpty else { return 0 }
                return min(max(0, player.currentIndex), player.queue.count - 1)
            },
            set: { newIndex in
                guard newIndex >= 0, newIndex < player.queue.count, newIndex != player.currentIndex else { return }
                player.jumpToQueueIndex(newIndex)
            }
        )
    }

    private func artworkImage(for track: PlayableTrack) -> PopupItemImage {
        let key = track.id
        if let cached = artworkImages[key] {
            return PopupItemImage(Image(uiImage: cached), resizable: true, aspectRatio: 1.0, contentMode: .fill)
        }
        if let url = track.thumbURL ?? track.coverURL, let mem = ImageCache.shared.image(for: url) {
            return PopupItemImage(Image(uiImage: mem), resizable: true, aspectRatio: 1.0, contentMode: .fill)
        }
        let fallback = UIImage(systemName: "music.note") ?? UIImage()
        return PopupItemImage(Image(uiImage: fallback), resizable: true, aspectRatio: 1.0, contentMode: .fit)
    }

    private func makePopupItem(id: Int, track: PlayableTrack) -> PopupItem<Int> {
        PopupItem(
            id: id,
            verbatimTitle: track.title,
            verbatimSubtitle: track.artist,
            image: artworkImage(for: track)
        ) {
            ToolbarItem(placement: .popupBar) {
                HStack(spacing: 14) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        player.togglePlayPause()
                    } label: {
                        if player.isBuffering {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .contentTransition(.symbolEffect(.replace))
                                .scaleEffect(0.86)
                        }
                    }
                    .frame(minWidth: popupBarPlacement == .inline ? nil : 30)

                    if popupBarPlacement != .inline {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            player.nextTrack(userInitiated: true)
                        } label: {
                            Image(systemName: "forward.fill")
                                .scaleEffect(0.86)
                        }
                        .frame(minWidth: 30)
                    }
                }
                .foregroundStyle(.white)
                .tint(.white)
                .animation(.spring(duration: 0.12), value: popupBarPlacement)
            }
        }
    }

    private var preloadTaskID: String {
        let count = player.queue.count
        let idx = player.currentIndex
        let curr = player.currentTrack?.id ?? ""
        return "\(count)|\(idx)|\(curr)"
    }

    var body: some View {
        NowPlayingView(
            isPresented: player.isNowPlayingPresented,
            safeTop: 54,
            safeBottom: 34,
            onDragChanged: nil,
            onDragEnded: nil,
            onDismiss: {
                player.isNowPlayingPresented = false
            },
            onGoToAlbum: onGoToAlbum,
            onGoToArtist: onGoToArtist
        )
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .popupItems(selection: selectedIndexBinding) {
            if !player.queue.isEmpty {
                for (idx, track) in player.queue.enumerated() {
                    makePopupItem(id: idx, track: track)
                }
            } else if let current = player.currentTrack {
                makePopupItem(id: 0, track: current)
            }
        }
        .task(id: preloadTaskID) {
            guard !player.queue.isEmpty else { return }
            let indices = [player.currentIndex - 1, player.currentIndex, player.currentIndex + 1]
                .filter { $0 >= 0 && $0 < player.queue.count }
            for i in indices {
                let track = player.queue[i]
                if artworkImages[track.id] != nil { continue }
                let candidates = [track.thumbURL, track.coverURL].compactMap { $0 }
                guard !candidates.isEmpty else { continue }
                if let cached = candidates.compactMap({ ImageCache.shared.image(for: $0) }).first {
                    artworkImages[track.id] = cached
                } else if let loaded = await ImageCache.shared.loadFirstAvailable(urls: candidates) {
                    if !Task.isCancelled {
                        artworkImages[track.id] = loaded
                    }
                }
            }
        }
    }
}
