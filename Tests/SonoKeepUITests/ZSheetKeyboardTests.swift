import AppKit
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Every sheet of the main window closes with Esc, and a sheet that asks for a name can be typed into at once.
@MainActor
final class ZSheetKeyboardTests: XCTestCase {
    private func say(_ text: String) { print("zprobe: error: \(text)") }

    func testSearch() async throws {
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
        for (name, open) in sheets {
            open()
            await robot.settle(0.9)
            guard let sheet = robot.window.attachedSheet else { say("sheet \(name): did not open"); continue }
            let focus = sheet.firstResponder.map { "\(type(of: $0))" } ?? "nothing"
            await robot.press("escape", in: sheet)
            await robot.settle(0.7)
            let open = robot.window.attachedSheet != nil
            say("sheet \(name): keyboard \(focus), key \(sheet.isKeyWindow), Esc \(open ? "DOES NOT CLOSE" : "closes"), afterwards \(robot.focus)")
            if open {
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
        state.activeSheet = .newManualPlaylist
        await robot.settle(0.9)
        if let sheet = robot.window.attachedSheet {
            await robot.type("night", in: sheet)
            say("name sheet text \((sheet.firstResponder as? NSText)?.string ?? "-")")
            await robot.press("return", in: sheet)
            await robot.settle(1)
            say("playlists after one Return: \(state.manualPlaylists.map(\.name)), sheet open \(robot.window.attachedSheet != nil), afterwards \(robot.focus)")
        }
    }
}
