import UIKit
import SwiftUI

enum OrientationLock {
    static var mask: UIInterfaceOrientationMask = .portrait

    static func allowLandscape() {
        mask = .allButUpsideDown
        refreshTopViewController()
    }

    static func lockPortrait() {
        mask = .portrait
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            if #available(iOS 16.0, *) {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
            }
        }
        refreshTopViewController()
    }

    private static func refreshTopViewController() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        for window in scene.windows {
            if #available(iOS 16.0, *) {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            } else {
                UIViewController.attemptRotationToDeviceOrientation()
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationLock.mask
    }
}

@main
struct BabydollMusicApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var userStore = UserStore()
    @StateObject private var catalogService = CatalogService()
    @StateObject private var player: AudioPlayerManager

    init() {
        let manager = AudioPlayerManager()
        _player = StateObject(wrappedValue: manager)
        WidgetBridge.handler = { action in
            if action.hasPrefix("jump:"), let index = Int(action.dropFirst(5)) {
                manager.jumpToQueueIndex(index)
                manager.publishWidgetNow()
                return
            }
            switch action {
            case "next": manager.nextTrack()
            case "previous": manager.previousTrack()
            default: manager.togglePlayPause()
            }
            manager.publishWidgetNow()
        }
    }

    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(userStore)
                .environmentObject(catalogService)
                .environmentObject(player)
                .preferredColorScheme(userStore.theme.colorScheme)
                .tint(.primary)
                .onAppear {
                    player.configure(userStore: userStore, catalogService: catalogService)
                    userStore.refreshShuffleTree(from: catalogService)
                    Task {
                        await catalogService.loadCatalog(forceRefresh: false)
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    guard phase == .active else { return }
                    let isStale = catalogService.lastUpdated.map { Date().timeIntervalSince($0) > 15 * 60 } ?? true
                    guard isStale else { return }
                    Task {
                        await catalogService.loadCatalog(forceRefresh: false)
                    }
                }
                .onChange(of: catalogService.lastUpdated) { _, _ in
                    userStore.refreshShuffleTree(from: catalogService)
                }
                .onOpenURL { url in
                    handleDeepLink(url)
                }
        }
    }

    @MainActor
    private func handleDeepLink(_ url: URL) {
        guard url.scheme?.lowercased() == BabydollDeepLink.scheme,
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return
        }
        let query = Dictionary(
            (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { first, _ in first }
        )
        let host = (comps.host ?? "").lowercased()
        let router = AppNavigationRouter.shared

        switch host {
        case "artist":
            let name = query["name"] ?? ""
            guard !name.isEmpty else { return }
            let browseId = (query["id"]?.isEmpty == false) ? query["id"] : nil
            AppModeStore.shared.mode = .youtube
            router.pendingYTArtist = YouTubeArtistRef(
                id: browseId ?? "dl_art_\(name.lowercased())",
                name: name,
                browseId: browseId,
                avatarURL: nil
            )

        case "album":
            let browseId = query["id"] ?? ""
            guard !browseId.isEmpty else { return }
            let title = query["title"] ?? ""
            let artist = query["artist"] ?? ""
            AppModeStore.shared.mode = .youtube
            router.pendingYTAlbum = YouTubeAlbumRoute(
                title: title,
                artist: artist,
                subtitle: artist,
                browseId: browseId,
                coverURL: nil
            )

        case "track":
            let code = query["code"] ?? ""
            let msg = query["msg"] ?? ""
            let id = query["id"] ?? ""
            let title = query["title"] ?? ""
            let artist = query["artist"] ?? ""
            let album = query["album"] ?? ""
            let rawPos = Int(query["pos"] ?? "0") ?? 0
            let isVideo = query["video"] == "1"

            if code == "yt", !msg.isEmpty {
                AppModeStore.shared.mode = .youtube
                let ytTrack = PlayableTrack(
                    id: id.isEmpty ? "yt_\(msg)" : id,
                    code: "yt",
                    rawPos: rawPos,
                    msgID: msg,
                    title: title.isEmpty ? "YouTube Music" : title,
                    artist: artist,
                    collectionTitle: isVideo ? "Video musical" : (album.isEmpty ? "YouTube Music" : album),
                    year: nil,
                    duration: 0,
                    coverURL: URL(string: "https://i.ytimg.com/vi/\(msg)/hqdefault.jpg"),
                    thumbURL: URL(string: "https://i.ytimg.com/vi/\(msg)/mqdefault.jpg"),
                    isExplicit: nil
                )
                player.play(track: ytTrack, in: [ytTrack])
            } else if !id.isEmpty {
                AppModeStore.shared.mode = .babydoll
                if let match = catalogService.allTracks.first(where: { $0.id == id || ($0.code == code && rawPos > 0 && $0.rawPos == rawPos) }) {
                    player.play(track: match, in: [match])
                }
            }

        default:
            break
        }
    }
}

// Re-enable native iOS left-to-right swipe-back gesture even when navigation bars are hidden
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        return viewControllers.count > 1
    }
}
