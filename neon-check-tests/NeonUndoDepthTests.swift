import SonoKeepTestSupport
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Target: SonoKeepUITests. For fault 20, 67db8f88 on `claude/neon-speed-wip-clicks`.
@MainActor
final class NeonUndoDepthTests: XCTestCase {
    func testFortyRatingsCanAllBeTakenBack() async throws {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        let songs = (0..<40).map { Track(filePath: "/music/u\($0).flac", format: .flac, title: "Song \($0)") }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        let undo = UndoManager()
        undo.groupsByEvent = false
        state.undoManager = undo

        for song in songs {
            undo.beginUndoGrouping()
            await state.setTrackRating(trackID: song.id, rating: 80)
            undo.endUndoGrouping()
        }
        XCTAssertTrue(songs.allSatisfy { state.tracksByID[$0.id]?.rating == 80 })

        var steps = 0
        while undo.canUndo, steps < 100 {
            undo.undo()
            steps += 1
        }
        XCTAssertEqual(steps, 40, "Every rating must be undoable")
        let allBack = await eventually { songs.allSatisfy { state.tracksByID[$0.id]?.rating == 0 } }
        XCTAssertTrue(allBack)
    }
}
