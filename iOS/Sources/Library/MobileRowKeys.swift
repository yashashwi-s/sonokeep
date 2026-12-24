import GameController
import SwiftUI
import UIKit

/// The arrow keys of an iPad keyboard walk through the rows of a page, Return plays or opens the chosen one.
/// Nothing here is active on an iPhone or without a keyboard, and all other keys go where they went before.
struct MobileRowKeys<ID: Hashable>: ViewModifier {
    @Binding var chosen: ID?
    /// Where the first arrow key goes, for example the song that is playing. Otherwise to the first row.
    let start: ID?
    let columns: Int
    /// Only asked when a key is pressed, so that long lists are not copied each time the page is drawn.
    let ids: () -> [ID]
    let open: (Int) -> Void

    @State private var hasKeyboard = false
    @State private var isShown = false
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            ScrollViewReader { proxy in
                content
                    .focusable(hasKeyboard)
                    .focused($isFocused)
                    .focusEffectDisabled()
                    .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .return]) { press in
                        answer(press, proxy: proxy)
                    }
            }
            .onAppear {
                isShown = true
                hasKeyboard = GCKeyboard.coalesced != nil
            }
            .onDisappear { isShown = false }
            .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidConnect)) { _ in
                hasKeyboard = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidDisconnect)) { _ in
                hasKeyboard = GCKeyboard.coalesced != nil
            }
            .task(id: isShown && hasKeyboard) {
                guard isShown, hasKeyboard else { return }
                // The page takes the focus once it stands still, not while it slides in.
                try? await Task.sleep(for: .milliseconds(400))
                if !Task.isCancelled { isFocused = true }
            }
        } else {
            content
        }
    }

    private func answer(_ press: KeyPress, proxy: ScrollViewProxy) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
        let rows = ids()
        let current = chosen.flatMap { rows.firstIndex(of: $0) }
        if press.key == .return {
            guard press.phase == .down, let current else { return .ignored }
            open(current)
            return .handled
        }
        let first = start.flatMap { rows.firstIndex(of: $0) }
        guard let next = MobileRowKeyStep.row(after: current, start: first, key: press.key,
                                              count: rows.count, columns: columns) else { return .ignored }
        chosen = rows[next]
        proxy.scrollTo(rows[next])
        return .handled
    }
}

enum MobileRowKeyStep {
    /// The row an arrow key leads to, or nil when the key means nothing on this page.
    static func row(after current: Int?, start: Int?, key: KeyEquivalent, count: Int, columns: Int) -> Int? {
        guard count > 0, columns > 0 else { return nil }
        let isSideways = key == .leftArrow || key == .rightArrow
        if isSideways && columns == 1 { return nil }
        guard let current, (0..<count).contains(current) else {
            return min(max(0, start ?? 0), count - 1)
        }
        switch key {
        case .upArrow:
            return current >= columns ? current - columns : current
        case .downArrow:
            if current + columns < count { return current + columns }
            // The last row may be shorter than the one above it.
            return current / columns < (count - 1) / columns ? count - 1 : current
        case .leftArrow:
            return max(0, current - 1)
        case .rightArrow:
            return min(count - 1, current + 1)
        default:
            return nil
        }
    }
}

private struct MobileRowKeyChoice: ViewModifier {
    let isChosen: Bool
    @Environment(\.mobileThemePalette) private var palette

    func body(content: Content) -> some View {
        content.background {
            if isChosen {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.accentSoftFill)
                    .padding(-6)
            }
        }
    }
}

extension View {
    /// Rows need the same IDs that `ids` returns, so that the page can scroll to them.
    func mobileRowKeys<ID: Hashable>(
        _ chosen: Binding<ID?>,
        start: ID? = nil,
        columns: Int = 1,
        ids: @escaping () -> [ID],
        open: @escaping (Int) -> Void
    ) -> some View {
        modifier(MobileRowKeys(chosen: chosen, start: start, columns: columns, ids: ids, open: open))
    }

    /// Marks the row the arrow keys have chosen.
    func mobileRowKeyChoice(_ isChosen: Bool) -> some View {
        modifier(MobileRowKeyChoice(isChosen: isChosen))
    }
}
