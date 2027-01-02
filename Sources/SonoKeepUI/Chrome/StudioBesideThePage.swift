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

    @EnvironmentObject private var appState: AppState
    @State private var editorWidth = Self.usualWidth
    /// Decided when it opens. Until it is closed it stays where it is, also when the window gets another size.
    @State private var isDocked: Bool?

    private var canDock: Bool {
        width >= (hasRightPanel ? 1350 : 1060) + max(0, editorWidth - Self.usualWidth)
    }

    func body(content: Content) -> some View {
        content
            .modifier(SlidingSidePanel(
                isPresented: isPresented && isDocked == true, width: $editorWidth, widths: 288...380, usualWidth: Self.usualWidth,
                hairline: hairline, background: background
            ) {
                CustomisationStudioView(initialScrollAnchor: scrollAnchor)
            })
            .onChange(of: isPresented, initial: true) { _, presented in
                isDocked = presented && width > 0 ? canDock : nil
            }
            .onChange(of: width) { _, width in
                // The window had no size yet when it was opened with the panel.
                if isPresented, isDocked == nil, width > 0 { isDocked = canDock }
            }
            .overlay(alignment: .topTrailing) {
                Color.clear.frame(width: 1, height: 1)
                    .popover(isPresented: Binding(get: { isPresented && isDocked == false },
                                                  set: { if isDocked != true { isPresented = $0 } })) {
                        CustomisationStudioView(initialScrollAnchor: scrollAnchor)
                            .frame(width: 312, height: 480)
                            .skThemedPresentation(appState: appState)
                    }
            }
    }
}
