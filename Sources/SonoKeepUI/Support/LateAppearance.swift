import SwiftUI

/// A page that is ready in a blink should not flash a progress wheel first. The place is taken at once, the wheel shows after 0.3 seconds.
private struct LateAppearance: ViewModifier {
    @State private var isShown = false

    func body(content: Content) -> some View {
        content
            .opacity(isShown ? 1 : 0)
            .task {
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled { isShown = true }
            }
    }
}

extension View {
    func shownAfterAMoment() -> some View { modifier(LateAppearance()) }
}
