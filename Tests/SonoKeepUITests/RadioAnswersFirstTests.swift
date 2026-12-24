import XCTest
import SonoKeepTestSupport
@testable import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

/// Play, Pause and Stop from outside the app mean the radio while a station is on. The station's address leads nowhere,
/// so it stays at connecting, which counts as on.
@MainActor
final class RadioAnswersFirstTests: XCTestCase {

    private var state: AppState!
    private let station = InternetRadioStation(name: "Nowhere", streamURL: "http://radio.invalid/stream")

    override func setUp() async throws {
        try await super.setUp()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepRadioFirst-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        state = AppState(
            appDataDirectory: dir, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
    }

    override func tearDown() async throws {
        state?.internetRadioPlayer.stop()
        state = nil
        try await super.tearDown()
    }

    private func turnOn(file: StaticString = #filePath, line: UInt = #line) {
        state.playInternetRadioStation(station)
        XCTAssertTrue(state.internetRadioPlayer.isOn, file: file, line: line)
    }

    /// Shortcuts, AppleScript, links and Studio Link come through these.
    func testPauseAndPlayFromOutside() async {
        turnOn()
        await state.handlePause()
        XCTAssertFalse(state.internetRadioPlayer.isOn)
        XCTAssertEqual(state.internetRadioPlayer.pausedStation?.id, station.id)
        await state.handlePlay()
        XCTAssertTrue(state.internetRadioPlayer.isOn, "Play brings the paused station back")
        await state.handlePlayPause()
        XCTAssertFalse(state.internetRadioPlayer.isOn)
    }

    func testStopFromOutside() async {
        turnOn()
        await state.handleStop()
        XCTAssertNil(state.internetRadioPlayer.systemStation)
        turnOn()
        state.performCommand(.stop, triggeredGlobally: true)
        XCTAssertNil(state.internetRadioPlayer.systemStation)
    }

    /// "Pause when headphones are unplugged" counts for the radio too.
    func testUnpluggedHeadphonesPauseTheRadio() {
        turnOn()
        state.playbackEngine.handleActiveDeviceLost()
        XCTAssertFalse(state.internetRadioPlayer.isOn, "It must not go on through the speakers")
        XCTAssertEqual(state.internetRadioPlayer.pausedStation?.id, station.id, "Play brings it back")

        state.playbackEngine.pauseOnOutputDeviceDisconnect = false
        turnOn()
        state.playbackEngine.handleActiveDeviceLost()
        XCTAssertTrue(state.internetRadioPlayer.isOn)
    }

    /// The remote on the phone: Play used to switch a running station off.
    func testTheRemote() {
        turnOn()
        state.answerPress(.play)
        XCTAssertTrue(state.internetRadioPlayer.isOn)
        state.answerPress(.pause)
        XCTAssertFalse(state.internetRadioPlayer.isOn)
        XCTAssertEqual(state.internetRadioPlayer.pausedStation?.id, station.id)
    }
}
