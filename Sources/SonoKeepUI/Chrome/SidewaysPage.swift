import SwiftUI

/// Pages with several columns need a certain width. With both sides open in a small window there is less: then the page scrolls sideways
/// instead of being cut off. The page stays the same view, so nothing typed in it is lost when the window or a panel changes.
private struct SidewaysPage: ViewModifier {
    let minimum: CGFloat

    func body(content: Content) -> some View {
        GeometryReader { space in
            let fits = space.size.width >= minimum
            ScrollView(.horizontal) {
                content.frame(width: max(space.size.width, minimum))
            }
            .scrollDisabled(fits)
            .scrollIndicators(fits ? .hidden : .automatic)
        }
    }
}

extension View {
    /// Never narrower than `minimum`: a smaller place scrolls sideways.
    func scrollsSideways(below minimum: CGFloat) -> some View { modifier(SidewaysPage(minimum: minimum)) }
}
