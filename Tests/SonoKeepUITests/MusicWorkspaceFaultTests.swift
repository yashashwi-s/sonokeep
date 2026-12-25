import AppKit
import Observation
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Sound Map, Rehearsal and the other pages of the music workspace.
@MainActor
final class MusicWorkspaceFaultTests: XCTestCase {
    private var folder: URL!
    private var state: AppState!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepMusic-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        state = AppState(
            appDataDirectory: folder.appendingPathComponent("Data"), inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
    }

    override func tearDown() async throws {
        state = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    /// An artist with more than 50 songs sent to the Sound Map: the stepper for the stops got a range from 60 to 50, which ends the app.
    func testMoreThanFiftySongsFitOnTheSoundMap() {
        let ids = (0..<60).map { _ in UUID() }
        let drawing = MapDrawing()
        drawing.install(RouteDraft(orderedIDs: ids, pinnedIndices: Array(ids.indices)))
        XCTAssertEqual(drawing.draft.orderedIDs, ids, "No song of the route is lost")
        XCTAssertEqual(drawing.stopRange, 50...50)
        XCTAssertLessThanOrEqual(drawing.pins.count, 50)
        drawing.toggle(55)
        XCTAssertLessThanOrEqual(drawing.pins.count, 50)
        drawing.toggle(3)
        XCTAssertEqual(drawing.stopRange, 49...50)
        XCTAssertEqual(MapDrawing().stopRange, 2...50)
    }
}
