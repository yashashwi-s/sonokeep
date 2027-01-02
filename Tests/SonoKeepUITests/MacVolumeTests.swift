import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepUI

/// The volume slider can stand for SonoKeep's own volume or for the Mac's. Nothing here turns the volume of this Mac.
@MainActor
final class MacVolumeTests: XCTestCase {
    private func makeState() throws -> AppState {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            UserDefaults.standard.removeObject(forKey: AppState.usesMacVolumeKey)
            try? FileManager.default.removeItem(at: directory)
        }
        UserDefaults.standard.removeObject(forKey: AppState.usesMacVolumeKey)
        let state = AppState(appDataDirectory: directory, inMemory: true)
        state.playbackEngine.setsSystemVolume = false
        return state
    }

    func testTheSliderIsSonoKeepsOwnUnlessChosenOtherwise() throws {
        let state = try makeState()
        state.playbackEngine.systemOutputVolume.level = 0.5
        state.setVolume(0.8)
        XCTAssertFalse(state.usesMacVolume)
        XCTAssertEqual(state.volume, 0.8)
        XCTAssertEqual(state.shownVolume, 0.8)
        XCTAssertEqual(state.playbackEngine.systemOutputVolume.level, 0.5, "The Mac's volume must stay as it is.")
    }

    func testWithTheMacsVolumeTheAppPlaysAtFullLevel() async throws {
        let state = try makeState()
        state.playbackEngine.systemOutputVolume.level = 0.5
        state.setVolume(0.8)
        state.setWantsMacVolume(true)
        for _ in 0..<100 where state.volume < 1 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(state.volume, 1, "Turned down twice: once in the app, once by the Mac.")
        XCTAssertEqual(state.playbackEngine.volume, 1)

        state.changeVolume(by: -0.05)
        XCTAssertEqual(state.shownVolume, 0.45, accuracy: 0.001)
        XCTAssertEqual(state.volume, 1)

        // A volume key on the keyboard.
        state.playbackEngine.systemOutputVolume.level = 0.25
        XCTAssertEqual(state.shownVolume, 0.25)
    }

    func testAnOutputWithoutAVolumeOfTheMacKeepsTheSliderWorking() throws {
        let state = try makeState()
        state.setWantsMacVolume(true)
        state.playbackEngine.systemOutputVolume.level = nil
        state.setVolume(0.6)
        XCTAssertFalse(state.usesMacVolume)
        XCTAssertEqual(state.volume, 0.6)
        XCTAssertEqual(state.shownVolume, 0.6)
    }

    func testTheVolumeKeysUnmute() throws {
        let state = try makeState()
        state.setVolume(0.5)
        state.isMuted = true
        state.changeVolume(by: 0.05)
        XCTAssertFalse(state.isMuted)
        XCTAssertEqual(state.volume, 0.55, accuracy: 0.001)
    }
}
