import SwiftUI
import UIKit

/// Links from widgets and the Lock Screen, and files opened from other apps.
enum MobileWindowLink {
    /// The start of every address the app takes. SwiftUI looks for these words in the address.
    static let addresses: Set<String> = ["sonokeep:", "file:"]

    /// A link the player window cannot show itself.
    static func needsLibraryWindow(_ url: URL) -> Bool {
        guard let page = MobileIntentRouter.page(of: url) else { return false }
        return page != .nowPlaying
    }
}

/// An open library window takes links. Without the preference iPadOS opens one more window for each of them.
struct LibraryWindowLinks: ViewModifier {
    let open: (URL) -> Void
    @State private var place = WindowPlace()

    init(open: @escaping (URL) -> Void) {
        self.open = open
    }

    func body(content: Content) -> some View {
        content
            .background {
                WindowSessionReader { session in place.session = session }
                    .accessibilityHidden(true)
            }
            .onOpenURL { url in
                MobileDeepLinkSceneRegistry.shared.deliver(to: place.session) { open(url) }
            }
            .handlesExternalEvents(preferring: MobileWindowLink.addresses, allowing: MobileWindowLink.addresses)
    }
}

/// When only the player window is open, a link can arrive there, and must not get lost.
struct PlayerWindowLinks: ViewModifier {
    let open: (URL) -> Void
    @ObservedObject private var router = MobileIntentRouter.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openWindow) private var openWindow

    init(open: @escaping (URL) -> Void) {
        self.open = open
    }

    /// The player was asked for, and this window shows it. The wish must not wait for the next library window,
    /// which would then open with the player on top of the library.
    private var showsWish: Bool {
        router.pendingDestination == .nowPlaying && scenePhase == .active
    }

    func body(content: Content) -> some View {
        content
            .onOpenURL { url in arrive(url) }
            .onChange(of: showsWish, initial: true) { _, isShown in
                if isShown { _ = router.consumePendingDestination() }
            }
    }

    private func arrive(_ url: URL) {
        guard MobileIntentRouter.page(of: url) != .nowPlaying else { return }
        open(url)
        guard MobileWindowLink.needsLibraryWindow(url) else { return }
        MobileDeepLinkSceneRegistry.shared.showLibraryWindow { openWindow(id: MobileWindowID.main) }
    }
}
