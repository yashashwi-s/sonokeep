import SwiftUI

/// A row that remembers how large it is at each width. The stacks around a row and the window ask for its size again and
/// again, at no height, at any height, at its smallest and at its largest width, and every question goes down to all the
/// controls inside. Segments and menus are slow to measure. SwiftUI throws the answers away when something inside changes.
/// Only for content that is always as high as it needs to be, not for something that fills the page.
struct MeasuredOnce: Layout {
    func makeCache(subviews: Subviews) -> [CGFloat?: CGSize] { [:] }

    func updateCache(_ cache: inout [CGFloat?: CGSize], subviews: Subviews) { cache = [:] }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGFloat?: CGSize]) -> CGSize {
        if let known = cache[proposal.width] { return known }
        let size = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        cache[proposal.width] = size
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGFloat?: CGSize]) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: proposal.width, height: nil))
    }
}

extension View {
    /// Looks the same, but the controls inside are measured once for each width. See `MeasuredOnce`.
    func measuredOnce() -> some View { MeasuredOnce { self } }
}
