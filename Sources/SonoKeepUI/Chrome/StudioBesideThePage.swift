import SwiftUI

/// Customize at the right of the page, or as a pop-up where the window is too narrow for both.
///
/// It keeps its own state, so that nothing but the panel is worked out again while it slides. And the page makes room only once the
/// panel has slid in: a page that gets narrower in every frame of the way stutters, and below the panel nobody sees the change.
struct StudioBesideThePage: ViewModifier {
    @Binding var isPresented: Bool
    let width: CGFloat
    let hasRightPanel: Bool
    let hairline: Color
    let background: Color
    let scrollAnchor: String?

    @EnvironmentObject private var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editorWidth: CGFloat = 312
    @GestureState private var resizing: CGFloat = 0
    /// Decided when it opens. Until it is closed it stays where it is, also when the window gets another size.
    @State private var isDocked: Bool?
    /// On the screen, or still on its way out.
    @State private var isShown = false
    @State private var hasRoom = false

    private var canDock: Bool {
        width >= (hasRightPanel ? 1350 : 1060) + max(0, editorWidth - 312)
    }
    private var panelWidth: CGFloat { min(380, max(288, editorWidth + resizing)) }

    func body(content: Content) -> some View {
        content
            .padding(.trailing, hasRoom ? panelWidth + 4 : 0)
            .overlay(alignment: .trailing) {
                if isShown { panel }
            }
            .clipped()
            .onChange(of: isPresented, initial: true) { before, presented in
                isDocked = presented && width > 0 ? canDock : nil
                show(presented && isDocked == true, animated: before != presented)
            }
            .onChange(of: width) { _, width in
                // The window had no size yet when it was opened with the panel.
                guard isPresented, isDocked == nil, width > 0 else { return }
                isDocked = canDock
                show(canDock, animated: false)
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

    private var panel: some View {
        HStack(spacing: 0) {
            Rectangle().fill(hairline).frame(width: 4)
                .gesture(DragGesture(coordinateSpace: .global)
                    .updating($resizing) { value, delta, _ in delta = -value.translation.width }
                    .onEnded { editorWidth = min(380, max(288, editorWidth - $0.translation.width)) })
                .help("Drag to resize Studio")
            CustomisationStudioView(initialScrollAnchor: scrollAnchor)
                .frame(width: panelWidth)
        }
        .background(background)
        .compositingGroup()
        .shadow(color: .black.opacity(hasRoom ? 0 : 0.18), radius: 12)
        .transition(.move(edge: .trailing))
    }

    private func show(_ shown: Bool, animated: Bool) {
        guard shown != isShown else { return }
        guard animated, !reduceMotion else {
            isShown = shown
            hasRoom = shown
            return
        }
        if !shown { hasRoom = false }
        withAnimation(SKTokens.panelAnimation(reduceMotion: false)) {
            isShown = shown
        } completion: {
            hasRoom = isShown
        }
    }
}
