import AppKit
import SwiftUI

/// A panel that slides in over the right side of a page.
///
/// It keeps its own state, so that nothing but the panel is worked out again while it slides. And the page makes room only once the
/// panel has slid in: a page that gets narrower in every frame of the way stutters, and below the panel nobody sees the change.
struct SlidingSidePanel<Panel: View>: ViewModifier {
    let isPresented: Bool
    @Binding var width: CGFloat
    let widths: ClosedRange<CGFloat>
    let usualWidth: CGFloat
    let hairline: Color
    let background: Color
    let panel: () -> Panel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// On the screen, or still on its way out.
    @State private var isShown = false
    @State private var hasRoom = false
    /// A window opens with its panels in place.
    @State private var opened = Date()
    @State private var dragged: CGFloat = 0
    @State private var showsResizeCursor = false
    @State private var roomTask: Task<Void, Never>?

    private func within(_ width: CGFloat) -> CGFloat { min(widths.upperBound, max(widths.lowerBound, width)) }
    private var shownWidth: CGFloat { within(width + dragged).rounded() }

    func body(content: Content) -> some View {
        content
            .padding(.trailing, hasRoom ? shownWidth + 1 : 0)
            .overlay(alignment: .trailing) {
                if isShown { side }
            }
            .onChange(of: isPresented, initial: true) { before, presented in
                show(presented, animated: before != presented)
            }
            .onDisappear {
                roomTask?.cancel()
                roomTask = nil
            }
    }

    private var side: some View {
        HStack(spacing: 0) {
            Rectangle().fill(hairline).frame(width: 1)
            panel().frame(width: shownWidth)
        }
        .background(background)
        .overlay(alignment: .leading) { handle }
        .compositingGroup()
        .shadow(color: .black.opacity(hasRoom || reduceMotion ? 0 : 0.18), radius: 12)
        .allowsHitTesting(isPresented)
        .transition(.move(edge: .trailing))
    }

    private var handle: some View {
        Color.clear.frame(width: 7).contentShape(Rectangle())
            .gesture(DragGesture(coordinateSpace: .global)
                .onChanged { dragged = within(width - $0.translation.width) - width }
                .onEnded { value in
                    width = within(width - value.translation.width)
                    dragged = 0
                })
            .onTapGesture(count: 2) { width = usualWidth }
            .onHover { setResizeCursor($0) }
            .onDisappear { setResizeCursor(false) }
            .help("Drag to change the width. Double-click for the usual width.")
            .accessibilityElement()
            .accessibilityLabel("Panel width")
            .accessibilityValue("\(Int(shownWidth))")
            .accessibilityAdjustableAction { width = within(width + ($0 == .increment ? 20 : -20)) }
    }

    private func setResizeCursor(_ shows: Bool) {
        guard shows != showsResizeCursor else { return }
        showsResizeCursor = shows
        if shows { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
    }

    private func show(_ shown: Bool, animated: Bool) {
        guard shown != isShown else { return }
        roomTask?.cancel()
        roomTask = nil
        guard animated, Date().timeIntervalSince(opened) > 0.5 else {
            isShown = shown
            hasRoom = shown
            return
        }
        if reduceMotion {
            // Show or remove the panel immediately without sliding, then resize the page on the next frame
            // so heavy panel build/teardown does not collide with NavigationSplitView + table column layout.
            isShown = shown
            roomTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(20))
                guard !Task.isCancelled else { return }
                hasRoom = isShown
                roomTask = nil
            }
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
