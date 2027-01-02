import SwiftUI

/// Customize at the right of the page, or as a pop-up where the window is too narrow for both.
struct StudioBesideThePage: ViewModifier {
    @Binding var isPresented: Bool
    let width: CGFloat
    let hasRightPanel: Bool
    let hairline: Color
    let background: Color
    let scrollAnchor: String?

    private static let usualWidth: CGFloat = 312

    /// Decided when it opens. Until it is closed it stays where it is, also when the window gets another size.
    /// Held in a reference box so open/close never triggers an extra render pass via @State mutation in onChange.
    private final class DockDecision {
        var wasPresented = false
        var isDocked: Bool?
    }

    @EnvironmentObject private var appState: AppState
    @State private var editorWidth = Self.usualWidth
    @State private var decision = DockDecision()

    private var canDock: Bool {
        width >= (hasRightPanel ? 1350 : 1060) + max(0, editorWidth - Self.usualWidth)
    }

    internal static func resolvedDockState(
        isPresented: Bool,
        width: CGFloat,
        canDock: Bool,
        wasPresented: inout Bool,
        currentDocked: inout Bool?
    ) -> Bool? {
        if isPresented {
            if !wasPresented || currentDocked == nil {
                wasPresented = true
                currentDocked = width > 0 ? canDock : nil
            }
            return currentDocked
        } else {
            wasPresented = false
            currentDocked = nil
            return nil
        }
    }

    func body(content: Content) -> some View {
        let isDocked = Self.resolvedDockState(
            isPresented: isPresented,
            width: width,
            canDock: canDock,
            wasPresented: &decision.wasPresented,
            currentDocked: &decision.isDocked
        )
        content
            .modifier(SlidingSidePanel(
                isPresented: isPresented && isDocked == true, width: $editorWidth, widths: 288...380, usualWidth: Self.usualWidth,
                hairline: hairline, background: background
            ) {
                CustomisationStudioView(initialScrollAnchor: scrollAnchor)
            })
            .overlay(alignment: .topTrailing) {
                Color.clear.frame(width: 1, height: 1)
                    .popover(isPresented: Binding(get: { isPresented && isDocked == false },
                                                  set: { if decision.isDocked != true { isPresented = $0 } })) {
                        CustomisationStudioView(initialScrollAnchor: scrollAnchor)
                            .frame(width: 312, height: 480)
                            .skThemedPresentation(appState: appState)
                    }
            }
    }
}
