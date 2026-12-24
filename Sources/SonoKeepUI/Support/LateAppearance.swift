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

/// The lower part of a long page. The top is drawn first and answers the click, this follows in one of the next frames, so
/// the window does not stand still until everything is built. `turn` keeps several such parts apart; 0 shows the part at once.
struct LaterSection<Content: View>: View {
    let turn: Int
    @ViewBuilder let content: () -> Content
    @State private var isReady = false

    var body: some View {
        if isReady || turn == 0 {
            content()
                .onAppear { isReady = true }
        } else {
            Color.clear
                .frame(height: 1)
                .task {
                    for _ in 0..<turn {
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                    if !Task.isCancelled { isReady = true }
                }
        }
    }
}
