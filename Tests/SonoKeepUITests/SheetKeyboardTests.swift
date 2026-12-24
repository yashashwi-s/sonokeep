import AppKit
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Every sheet of the main window closes with Esc, and a sheet that asks for a name can be typed into at once.
@MainActor
final class SheetKeyboardTests: XCTestCase {
    func testSheetsOpenWithTheKeyboardAndCloseWithEsc() async throws {
        let robot = try await MacRobot(tracks: MacRobot.songs(60)) { $0.destination = .allTracks }
        defer { robot.close() }
        await robot.show()
        let state = robot.state
        let song = try XCTUnwrap(state.allTracks.first)
        let sheets: [(String, () -> Void)] = [
            ("new playlist", { state.activeSheet = .newManualPlaylist }),
            ("new folder", { state.activeSheet = .newPlaylistFolder }),
            ("save layout", { state.activeSheet = .saveLayout }),
            ("add source", { state.activeSheet = .addSource }),
            ("smart playlist", { state.activeSheet = .smartPlaylistEditor(nil) }),
            ("auto tag", { state.activeSheet = .autoTagTracks([song.id]) }),
            ("report bug", { state.activeSheet = .reportBug }),
            ("spectrogram", { state.activeSheet = .spectrogram(song) }),
            ("import", { state.activeSheet = .importWizard(step: .source, source: .appleMusic, fileURL: nil) }),
            ("onboarding", { state.activeSheet = .onboarding }),
            ("starting view", { state.activeSheet = .startingViewPicker }),
            ("columns", { state.isColumnConfigSheetPresented = true }),
            ("layouts", { state.isManageLayoutsSheetPresented = true }),
            ("sidebar", { state.isSidebarCustomizationSheetPresented = true }),
            ("libraries", { state.showLibraryManagerSheet = true }),
            ("discogs", { state.isDiscogsImportSheetPresented = true }),
            ("forensics", { state.isPressingForensicsPresented = true }),
            ("flight", { state.showsListeningFlight = true }),
        ]
        let named: Set = ["new playlist", "new folder", "save layout", "smart playlist"]
        for (name, open) in sheets {
            open()
            await robot.settle(0.9)
            guard let sheet = robot.window.attachedSheet else { XCTFail("\(name) did not open"); continue }
            if named.contains(name) { XCTAssertTrue(sheet.firstResponder is NSText, "\(name): \(String(describing: sheet.firstResponder))") }
            await robot.press("escape", in: sheet)
            let closed = await eventually(within: 3) { robot.window.attachedSheet == nil }
            XCTAssertTrue(closed, "Esc does not close \(name)")
            if closed {
                let back = await eventually(within: 3) { robot.window.firstResponder is SonoKeepNSTableView }
                XCTAssertTrue(back, "After \(name) the keyboard is at \(robot.focus)")
            }
            if !closed {
                state.activeSheet = nil
                state.isColumnConfigSheetPresented = false
                state.isManageLayoutsSheetPresented = false
                state.isSidebarCustomizationSheetPresented = false
                state.showLibraryManagerSheet = false
                state.isDiscogsImportSheetPresented = false
                state.isPressingForensicsPresented = false
                state.showsListeningFlight = false
                await robot.settle(0.7)
                if let left = robot.window.attachedSheet { robot.window.endSheet(left) }
            }
        }
    }

    func testOneReturnInTheNameSheetMakesOnePlaylist() async throws {
        let robot = try await MacRobot(tracks: MacRobot.songs(20)) { $0.destination = .allTracks }
        defer { robot.close() }
        await robot.show()
        robot.state.activeSheet = .newManualPlaylist
        await robot.settle(0.9)
        let sheet = try XCTUnwrap(robot.window.attachedSheet)
        await robot.type("night", in: sheet)
        await robot.press("return", in: sheet)
        let closed = await eventually(within: 5) { robot.window.attachedSheet == nil }
        XCTAssertTrue(closed)
        await robot.settle(0.5)
        XCTAssertEqual(robot.state.manualPlaylists.map(\.name), ["night"])
    }
}
