import AppKit
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Target: SonoKeepUITests.
/// Lyrics timed in the Sync Studio in Library Only mode are still there after another song was chosen.
@MainActor
final class LyricsStudioReadOnlySaveTests: XCTestCase {
    func testTimedLyricsStayWhenAnotherSongIsChosen() async throws {
        let songs = MacRobot.songs(2)
        let robot = try await MacRobot(tracks: songs) { state in
            state.preferences.tagWritePolicy = .neverModifyFiles
            state.preferences.hasAnsweredFirstTagEditPrompt = true
            state.destination = .allTracks
        }
        defer { robot.close() }
        let state = robot.state
        try await state.database.updateLyrics(trackID: songs[0].id, plain: nil, syncedLRC: "[00:01.00]First\n[00:02.00]Second")
        await robot.show()
        state.selectedTrackIDs = [songs[0].id]
        await robot.settle(0.3)
        state.openLyricsSyncStudio()
        let isOpen = await eventually(within: 5) { await robot.settle(0.05); return robot.window.attachedSheet != nil }
        XCTAssertTrue(isOpen, "the studio did not open")
        let sheet = try XCTUnwrap(robot.window.attachedSheet)
        await robot.settle(0.6)

        // "Save Sidecar .lrc" is the last button at the bottom right.
        let place = NSPoint(x: sheet.frame.width - 60, y: 27)
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: sheet.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
        }
        let down = try XCTUnwrap(event(.leftMouseDown)), up = try XCTUnwrap(event(.leftMouseUp))
        let hit = try XCTUnwrap(sheet.contentView?.superview?.hitTest(place))
        NSApp.postEvent(up, atStart: false)
        hit.mouseDown(with: down)
        if NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) != nil { hit.mouseUp(with: up) }
        await robot.settle(0.4)
        // Without this the click has missed the button and the test says nothing about the lyrics.
        XCTAssertEqual(state.toast?.title, String(localized: "Saved Synced Lyrics"), "the button was not pressed")

        await robot.press("escape", in: sheet)
        let isClosed = await eventually(within: 5) { await robot.settle(0.05); return robot.window.attachedSheet == nil }
        XCTAssertTrue(isClosed)
        state.selectedTrackIDs = [songs[1].id]
        await robot.settle(0.6)

        // Either the library has them, or they wait as an unsaved draft. The app has said "Saved".
        let stored = try await state.database.fetchLyrics(trackID: songs[0].id).syncedLRC ?? ""
        let waiting = state.inspectorLyricsDraft?.track.id == songs[0].id ? state.inspectorLyricsDraft?.syncedLRC ?? "" : ""
        XCTAssertTrue((stored + waiting).contains("SonoKeep LRC Studio"), "the timed lyrics are gone; the library has: \(stored)")
    }
}
