import AppKit

/// Who has the keyboard on a page. A search field or the command palette borrows it. When they are done, the song table
/// or the album grid has to get it back, or the arrow keys, Return and typing a name do nothing until the next click.
@MainActor
enum PageKeyboard {
    /// Asks the album grid of the window with this `AppState` (`object`: its `ObjectIdentifier`) to take the keyboard.
    static let albumGridTakesIt = Notification.Name("audio.sonokeep.albumGridTakesKeyboard")

    private static var lastLetterAt = Date.distantPast

    /// True right after a letter was typed to find a song or an album. A space then belongs to the name ("the b…")
    /// and does not start or stop the music.
    static var isTypingAName: Bool { Date().timeIntervalSince(lastLetterAt) < 0.8 }

    static func noteTyping(_ characters: String?) {
        guard let first = characters?.unicodeScalars.first else { return }
        if CharacterSet.alphanumerics.contains(first) || first == " " && isTypingAName { lastLetterAt = Date() }
    }

    /// True when no list, field or button of the window has the keyboard.
    static func isFree(in window: NSWindow?) -> Bool {
        guard let window else { return false }
        guard let holder = window.firstResponder, holder !== window else { return true }
        return (holder as? NSView).map { $0.window == nil } ?? false
    }

    static func songTable(in window: NSWindow) -> SonoKeepNSTableView? {
        var queue = [window.contentView].compactMap { $0 }, found: SonoKeepNSTableView?
        while let view = queue.popLast() {
            if let table = view as? SonoKeepNSTableView {
                if table.visibleRect.height > (found?.visibleRect.height ?? 0) { found = table }
            } else {
                queue += view.subviews.filter { !$0.isHidden }
            }
        }
        return found
    }

    /// Call after the borrower has let go. It waits a moment for that to happen and never takes the keyboard from
    /// something else that asked for it in the meantime, such as a sheet or another field. Without `window` it is the one of
    /// this state: what the command palette did may have brought another window to the front by now.
    static func giveBack(to state: AppState, in window: NSWindow? = nil, selectingFirstSong: Bool = false, tries: Int = 10) {
        Task { @MainActor in
            var tries = tries
            for _ in 0..<100 where tries > 0 {
                try? await Task.sleep(for: .milliseconds(20))
                // A page can appear a moment before its window has the keyboard.
                guard let window = window ?? NSApp.keyWindow.map({ state.hostWindow ?? $0 }) else { continue }
                tries -= 1
                guard window.attachedSheet == nil, !state.isCommandPalettePresented,
                      !state.theaterPresented, !state.showsMusicWorkspace else { return }
                guard isFree(in: window) else { continue }
                guard let table = songTable(in: window) else {
                    // The grid may still be on its way into the window, so ask again until it has the keyboard.
                    NotificationCenter.default.post(name: albumGridTakesIt, object: nil, userInfo: ["stateID": ObjectIdentifier(state)])
                    try? await Task.sleep(for: .milliseconds(80))
                    continue
                }
                window.makeFirstResponder(table)
                if selectingFirstSong {
                    // The list may still be looking for what was typed last.
                    await state.finishSearching()
                    for _ in 0..<40 where !table.shows(state.effectiveDisplayedTrackCount) { try? await Task.sleep(for: .milliseconds(25)) }
                    table.selectFirstSongIfNoneIsSelected()
                }
                return
            }
        }
    }
}
