import SwiftUI

/// Gives a pop-up the usual width of its column, and more when its words need more in another language.
struct WideEnough: Layout {
    let minWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(.unspecified) ?? .zero
        return CGSize(width: max(minWidth, size.width), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(bounds.size)
        )
    }
}

/// The buttons at the end of a settings row: side by side, or one below the other when their words would leave
/// too little room for the text before them. No button is ever cut off.
struct SettingsRowButtons: Layout {
    var spacing: CGFloat = 8
    var widestRow: CGFloat = 300

    private func isOneRow(_ sizes: [CGSize]) -> Bool { rowWidth(sizes) <= widestRow }

    private func rowWidth(_ sizes: [CGSize]) -> CGFloat {
        sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, sizes.count - 1))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let heights = sizes.map(\.height)
        if isOneRow(sizes) { return CGSize(width: rowWidth(sizes), height: heights.max() ?? 0) }
        let gaps = spacing * CGFloat(max(0, sizes.count - 1))
        return CGSize(width: sizes.map(\.width).max() ?? 0, height: heights.reduce(0, +) + gaps)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let oneRow = isOneRow(sizes)
        var x = bounds.minX
        var y = bounds.minY
        for (view, size) in zip(subviews, sizes) {
            if oneRow {
                view.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(size))
                x += size.width + spacing
            } else {
                view.place(at: CGPoint(x: bounds.maxX, y: y), anchor: .topTrailing, proposal: ProposedViewSize(size))
                y += size.height + spacing
            }
        }
    }
}
