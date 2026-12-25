import SwiftUI
import UIKit

/// Which window a page is in. SwiftUI does not say it, and nothing has to be drawn again when it is known.
@MainActor
final class WindowPlace {
    var session: UISceneSession?

    /// The window was closed. Its session stays, but has no scene.
    var isClosed: Bool {
        guard let session else { return false }
        return session.scene == nil
    }

    /// An alert would not show now: the window is not on screen, or a sheet or the full-screen player lies on top.
    var isCovered: Bool {
        guard let scene = session?.scene as? UIWindowScene,
              scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive,
              let window = scene.keyWindow ?? scene.windows.first else { return true }
        return window.rootViewController?.presentedViewController != nil
    }
}

/// Something that went wrong outside of any window, for example a file from the Files app that could not be added.
struct MobileWindowMessage: Equatable {
    enum Kind { case queue, playlist, openedFile }

    let kind: Kind
    let text: String

    var title: LocalizedStringKey {
        switch kind {
        case .queue: return "Couldn’t Resume Queue"
        case .playlist: return "Couldn’t Play Playlist"
        case .openedFile: return "Import Failed"
        }
    }
}

/// Shows such a message in one window only. Every window looks for it, also the separate player window, and the first
/// one that is in front and can show an alert takes it away from the others.
struct WindowMessages: ViewModifier {
    let place: WindowPlace

    @ObservedObject private var router = MobileIntentRouter.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var message: MobileWindowMessage?
    @State private var isShown = false

    init(place: WindowPlace) {
        self.place = place
    }

    private var isWanted: Bool {
        router.hasWindowMessage && scenePhase == .active && !isShown
    }

    func body(content: Content) -> some View {
        content
            .task(id: isWanted) {
                guard isWanted else { return }
                await waitForMessage()
            }
            .alert(message?.title ?? "", isPresented: $isShown) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(message?.text ?? "")
            }
    }

    private func waitForMessage() async {
        while !Task.isCancelled && router.hasWindowMessage {
            if !place.isCovered, let next = router.takeWindowMessage() {
                message = next
                isShown = true
                return
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }
}
