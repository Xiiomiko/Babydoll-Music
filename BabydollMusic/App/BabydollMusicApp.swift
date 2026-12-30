import UIKit
import SwiftUI

@main
struct BabydollMusicApp: App {
    @StateObject private var userStore = UserStore()
    @StateObject private var catalogService = CatalogService()
    @StateObject private var player = AudioPlayerManager()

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
