import AppKit
import SwiftUI
import SonoKeepCore

/// One row of the sidebar the arrow keys can stand on.
enum SidebarRow: Hashable {
    case section(SidebarSectionID)
    case page(SidebarDestination)
    case folder(UUID)
    case addMusicFolder
}

/// A row that can be seen now, in the order from top to bottom.
struct SidebarLine: Equatable {
    var row: SidebarRow
    var section: SidebarSectionID?
    /// The section or folder it stands in.
    var parent: SidebarRow?
    /// Nil for rows that cannot be opened and closed.
    var isOpen: Bool?
}

/// Playlist folders and playlists in the order the sidebar shows them.
enum SidebarPlaylists {
    static func folders(in parent: UUID?, from all: [PlaylistFolder]) -> [PlaylistFolder] {
        all.filter { $0.parentFolderID == parent }
            .sorted { ($0.sortOrder, $0.name.lowercased()) < ($1.sortOrder, $1.name.lowercased()) }
    }

    static func playlists(in folder: UUID?, from all: [ManualPlaylist]) -> [ManualPlaylist] {
        all.filter { $0.folderID == folder }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Every playlist in a folder and in the folders inside it, from top to bottom.
    static func allPlaylists(in folder: UUID, folders all: [PlaylistFolder], playlists: [ManualPlaylist]) -> [ManualPlaylist] {
        folders(in: folder, from: all).flatMap { allPlaylists(in: $0.id, folders: all, playlists: playlists) }
            + self.playlists(in: folder, from: playlists)
    }

    static func lines(
        in folder: UUID?, parent: SidebarRow, folders all: [PlaylistFolder], playlists: [ManualPlaylist], closed: Set<UUID>
    ) -> [SidebarLine] {
        var lines: [SidebarLine] = []
        for child in folders(in: folder, from: all) {
            let isOpen = !closed.contains(child.id)
            lines.append(SidebarLine(row: .folder(child.id), section: .playlists, parent: parent, isOpen: isOpen))
            if isOpen { lines += Self.lines(in: child.id, parent: .folder(child.id), folders: all, playlists: playlists, closed: closed) }
        }
        return lines + self.playlists(in: folder, from: playlists).map {
            SidebarLine(row: .page(.manualPlaylist($0.id)), section: .playlists, parent: parent)
        }
    }
}

/// Where the arrow keys stand in the sidebar. Only the rows watch it, so a key press does not draw the whole sidebar again.
@MainActor
final class SidebarCursor: ObservableObject {
    /// The row with the ring. Nil while the keyboard is elsewhere.
    @Published private(set) var shown: SidebarRow?
    /// Sections that were built already, so the sidebar can scroll to their rows.
    var builtSections: Set<SidebarSectionID> = []
    private var row: SidebarRow?
    private var index = 0

    enum Step { case up, down, first, last }

    /// The row the keyboard stands on. When it is gone, the one that took its place, and at the start the open page.
    func current(in lines: [SidebarLine], page: SidebarDestination) -> SidebarLine? {
        if let row {
            if let line = lines.first(where: { $0.row == row }) { return line }
            if !lines.isEmpty { return lines[min(index, lines.count - 1)] }
        }
        return lines.first { $0.row == .page(page) } ?? lines.first
    }

    func move(_ step: Step, in lines: [SidebarLine], page: SidebarDestination) {
        guard let line = current(in: lines, page: page), let place = lines.firstIndex(of: line) else { return }
        // The first press only shows where the keyboard is when the row could not be seen before.
        let isLost = row != nil && row != line.row
        switch step {
        case .up: stand(on: lines[max(place - 1, 0)].row, in: lines)
        case .down: stand(on: lines[isLost ? place : min(place + 1, lines.count - 1)].row, in: lines)
        case .first: stand(on: lines[0].row, in: lines)
        case .last: stand(on: lines[lines.count - 1].row, in: lines)
        }
    }

    func stand(on row: SidebarRow, in lines: [SidebarLine], showing: Bool = true) {
        guard let place = lines.firstIndex(where: { $0.row == row }) else { return }
        index = place
        self.row = row
        if showing, shown != row { shown = row }
    }

    /// Call when rows came or went, so the ring does not vanish with its row.
    func settle(in lines: [SidebarLine], page: SidebarDestination) {
        guard shown != nil, let line = current(in: lines, page: page), line.row != row else { return }
        stand(on: line.row, in: lines)
    }

    /// Another page was opened by a click or a command while the keyboard is here.
    func follow(_ page: SidebarDestination, in lines: [SidebarLine]) {
        guard row != nil else { return }
        stand(on: .page(page), in: lines, showing: shown != nil)
    }

    /// The keyboard went elsewhere.
    func leave() {
        row = nil
        if shown != nil { shown = nil }
    }
}

/// Holds the keyboard for the sidebar. It draws nothing and never takes the keyboard by itself, only by the Tab key or when asked.
final class SidebarKeyCatcher: NSView {
    enum Key { case up, down, left, right, home, end, open, delete, tab, escape }

    var onKey: ((Key) -> Bool)?
    /// Got (true, and by a key) or lost the keyboard.
    var onKeyboard: ((_ has: Bool, _ byKey: Bool) -> Void)?
    private var isAsked = false

    private static var isTabPressed: Bool {
        guard let event = NSApp?.currentEvent, event.type == .keyDown else { return false }
        return event.keyCode == 48
    }

    override var acceptsFirstResponder: Bool { isAsked || window?.firstResponder === self || Self.isTabPressed }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func drawFocusRingMask() {}

    override func becomeFirstResponder() -> Bool {
        onKeyboard?(true, Self.isTabPressed)
        return true
    }

    override func resignFirstResponder() -> Bool {
        onKeyboard?(false, false)
        return true
    }

    @discardableResult
    func takeKeyboard() -> Bool {
        guard let window, !isHiddenOrHasHiddenAncestor, visibleRect.width > 1 else { return false }
        isAsked = true
        defer { isAsked = false }
        return window.makeFirstResponder(self)
    }

    /// The sidebar of this window, nil when it is hidden.
    static func inWindow(_ window: NSWindow?) -> SidebarKeyCatcher? {
        var queue = [window?.contentView].compactMap { $0 }
        while let view = queue.popLast() {
            if let catcher = view as? SidebarKeyCatcher { return catcher }
            if !(view is NSTableView) { queue += view.subviews.filter { !$0.isHidden } }
        }
        return nil
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 48, flags.isSubset(of: .shift) {
            if flags.isEmpty, onKey?(.tab) == true { return }
            if flags.isEmpty { window?.selectNextKeyView(self) } else { window?.selectPreviousKeyView(self) }
            return
        }
        let key: Key? = switch event.keyCode {
        case 126: .up
        case 125: .down
        case 123: .left
        case 124: .right
        case 115: .home
        case 119: .end
        case 36, 76: .open
        case 51, 117: .delete
        case 53: .escape
        default: nil
        }
        if flags.isEmpty, let key, onKey?(key) == true { return }
        super.keyDown(with: event)
    }
}

struct SidebarKeys: NSViewRepresentable {
    let catcher: SidebarKeyCatcherBox
    let onKey: (SidebarKeyCatcher.Key) -> Bool
    let onKeyboard: (_ has: Bool, _ byKey: Bool) -> Void

    func makeNSView(context: Context) -> SidebarKeyCatcher {
        let view = SidebarKeyCatcher()
        catcher.view = view
        return view
    }

    func updateNSView(_ view: SidebarKeyCatcher, context: Context) {
        catcher.view = view
        view.onKey = onKey
        view.onKeyboard = onKeyboard
    }
}

@MainActor
final class SidebarKeyCatcherBox {
    weak var view: SidebarKeyCatcher?
    var hasKeyboard: Bool { view.map { $0.window?.firstResponder === $0 } ?? false }
}

/// The ring around the row the arrow keys stand on.
struct SidebarKeyRing: ViewModifier {
    @Environment(\.skPalette) private var palette
    let row: SidebarRow
    @ObservedObject var cursor: SidebarCursor

    func body(content: Content) -> some View {
        content
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(cursor.shown == row ? palette.accentText : Color.clear, lineWidth: 1.5)
                    .allowsHitTesting(false)
            )
            .id(row)
    }
}
