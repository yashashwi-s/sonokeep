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
/// `fills` is for a part that takes all the height that is left, so that what stands above it does not move.
struct LaterSection<Content: View>: View {
    let turn: Int
    var fills = false
    @ViewBuilder let content: () -> Content
    @State private var isReady = false
    @Environment(\.laterSectionsAtOnce) private var atOnce

    var body: some View {
        if isReady || atOnce || turn == 0 {
            content()
                .onAppear { isReady = true }
        } else {
            Color.clear
                .frame(minHeight: 1, maxHeight: fills ? .infinity : 1)
                .task {
                    for _ in 0..<turn {
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                    if !Task.isCancelled { isReady = true }
                }
        }
    }
}

private struct LaterSectionsAtOnceKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Builds every `LaterSection` with the rest of the page. Only the tests that measure whole pages want this.
    var laterSectionsAtOnce: Bool {
        get { self[LaterSectionsAtOnceKey.self] }
        set { self[LaterSectionsAtOnceKey.self] = newValue }
    }
}

/// Columns of the same width with their tops in one line. An `HStack` asks each of them for its smallest and its largest
/// size as well, and every stack inside does the same again with each of these widths. Here each column is asked once.
struct EvenColumns: Layout {
    var spacing: CGFloat = 12

    /// A column that cannot be as narrow as its share keeps its width, and the next ones share what is left.
    private func measured(_ proposal: ProposedViewSize, _ subviews: Subviews) -> [CGSize] {
        guard let width = proposal.width, width.isFinite else {
            return subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: proposal.height)) }
        }
        var left = width - spacing * CGFloat(max(0, subviews.count - 1))
        return subviews.enumerated().map { index, view in
            let share = max(0, left / CGFloat(subviews.count - index))
            let size = view.sizeThatFits(ProposedViewSize(width: share, height: proposal.height))
            left -= size.width
            return size
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = measured(proposal, subviews)
        return CGSize(width: sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, sizes.count - 1)),
                      height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = measured(ProposedViewSize(width: bounds.width, height: proposal.height), subviews)
        var x = bounds.minX
        for (view, size) in zip(subviews, sizes) {
            view.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                       proposal: ProposedViewSize(width: size.width, height: proposal.height))
            x += size.width + spacing
        }
    }
}

extension View {
    /// For a row that is always as high as its content. A stack above it asks for the size at no height, at any height and at
    /// the real one, and every stack inside passes all three on, so the controls deep inside are measured many times over.
    /// This turns them into one question. The row looks the same.
    func heightOfItsOwn() -> some View { fixedSize(horizontal: false, vertical: true) }
}
