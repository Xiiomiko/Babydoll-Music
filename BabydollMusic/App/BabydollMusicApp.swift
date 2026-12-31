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
                return
            }
            switch action {
            case "next": manager.nextTrack()
            case "previous": manager.previousTrack()
            default: manager.togglePlayPause()
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(userStore)
                .environmentObject(catalogService)
                .environmentObject(player)
                .preferredColorScheme(userStore.theme.colorScheme)
                .tint(.primary)
                .onAppear {
                    player.configure(userStore: userStore)
                    userStore.refreshShuffleTree(from: catalogService)
                    Task {
                        await catalogService.loadCatalog(forceRefresh: false)
                        userStore.refreshShuffleTree(from: catalogService)
                    }
                }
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
