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

    /// Puts the keyboard back into the search field of this window. After Return, or a tap on a song that was found, the
    /// search is still on, so asking SwiftUI for it once more changes nothing.
    func typeInSearchField() async {
        // The page may only be opening, or the player closing.
        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(100))
            guard let scene = session?.scene as? UIWindowScene else { return }
            for window in scene.windows {
                guard let field = Self.searchField(in: window) else { continue }
                if field.isFirstResponder || field.becomeFirstResponder() { return }
            }
        }
    }

    static func searchField(in view: UIView) -> UISearchTextField? {
        guard !view.isHidden else { return nil }
        if let field = view as? UISearchTextField { return field }
        for child in view.subviews {
            if let field = searchField(in: child) { return field }
        }
        return nil
    }
}

/// Whether a page is still on screen when something that was started there ends. SwiftUI does not say it, and a page
/// that was left can't show an alert any more.
@MainActor
final class PagePresence {
    /// Nil until the page has appeared. When a page swaps its content, the new one can appear before the old one is gone.
    private var shown: Int?

    var isLeft: Bool { shown == 0 }

    func appeared() { shown = (shown ?? 0) + 1 }
    func disappeared() { shown = max(0, (shown ?? 0) - 1) }

    /// Says a problem on the page while it is there, and in the window when it was left meanwhile.
    func say(_ problem: String, title: String, router: MobileIntentRouter? = nil, onPage: (String) -> Void) {
        if isLeft {
            (router ?? .shared).say(problem, title: title)
        } else {
            onPage(problem)
        }
    }
}

extension View {
    func keepsTrack(in presence: PagePresence) -> some View {
        onAppear { presence.appeared() }
            .onDisappear { presence.disappeared() }
    }
}

/// Something that went wrong outside of any window, for example a file from the Files app that could not be added,
/// or that ended after its page was left.
struct MobileWindowMessage: Equatable {
    enum Kind: Equatable {
        case queue, playlist, openedFile
        /// With the title it would have had on its page.
        case page(String)
    }

    let kind: Kind
    let text: String

    var title: Text {
        switch kind {
        case .queue: return Text("Couldn’t Resume Queue")
        case .playlist: return Text("Couldn’t Play Playlist")
        case .openedFile: return Text("Import Failed")
        case .page(let title): return Text(verbatim: title)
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
            .alert(message?.title ?? Text(verbatim: ""), isPresented: $isShown) {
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
