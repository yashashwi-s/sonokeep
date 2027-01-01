import XCTest
import SonoKeepTestSupport
@testable import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Quit and start again: shuffle, repeat, the volume, mute and the chosen output.
@MainActor
final class KeptPlayerSettingsRestartTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepKeptSettings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let made = folder!
        addTeardownBlock { try? FileManager.default.removeItem(at: made) }
    }

    private var file: URL { folder.appendingPathComponent(KeptPlayerSettings.fileName) }

    private func start() -> AppState {
        AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
    }

    private func output(_ uid: String, isDefault: Bool = false) -> AudioDeviceInfo {
        AudioDeviceInfo(deviceID: 900_001, uid: uid, name: uid, transportType: .usb, isDefault: isDefault)
    }

    func testTheFirstStartIsAsBefore() async throws {
        let state = start()
        XCTAssertEqual(state.volume, 1)
        XCTAssertEqual(state.playbackEngine.volume, 1)
        XCTAssertEqual(state.shuffleMode, .off)
        XCTAssertEqual(state.repeatMode, .off)
        XCTAssertFalse(state.isMuted)
        await state.ensureBootstrapped()
        state.keepPlayerSettings(atQuit: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "nothing has changed")
    }

    func testEverythingComesBackAfterQuit() async throws {
        let first = start()
        first.volume = 0.3
        first.isMuted = true
        first.shuffleMode = .albums
        first.repeatMode = .all
        first.keepPlayerSettings(atQuit: true)

        // At once, before the library is read: a song could be started by then.
        let second = start()
        XCTAssertEqual(second.volume, 0.3)
        XCTAssertEqual(second.playbackEngine.volume, 0.3)
        XCTAssertTrue(second.isMuted)
        XCTAssertTrue(second.playbackEngine.isMuted)
        XCTAssertEqual(second.shuffleMode, .albums)
        XCTAssertEqual(second.queueManager.shuffleMode, .albums)
        XCTAssertEqual(second.repeatMode, .all)
        XCTAssertEqual(second.queueManager.repeatMode, .all)
        await second.ensureBootstrapped()
        XCTAssertEqual(second.volume, 0.3)
        XCTAssertEqual(second.playbackEngine.status, .stopped)
    }

    /// Without Quit: a crash or a Mac that lost its power.
    func testAChangeIsWrittenSoon() async throws {
        let state = start()
        state.repeatMode = .one
        let url = file
        let isWritten = await eventually { KeptPlayerSettings.read(from: url)?.repeatMode == .one }
        XCTAssertTrue(isWritten)
    }

    func testADamagedFileDoesNotBringFullVolume() throws {
        try Data("{\"version\":1,".utf8).write(to: file)
        let state = start()
        XCTAssertEqual(state.volume, KeptPlayerSettings.carefulVolume)
        XCTAssertEqual(state.shuffleMode, .off)
    }

    /// The Mac's output stands in for it without a word, the choice stays, and the level of the stand-in does not reach it.
    func testAnOutputThatIsAway() async throws {
        let kept = KeptPlayerSettings(volume: 0.9, chosenOutputUID: "Test DAC", volumesByOutput: ["Test DAC": 0.1])
        try kept.encoded().write(to: file)
        let state = start()
        await state.ensureBootstrapped()
        XCTAssertNil(state.playbackEngine.chosenOutputDeviceUID)
        XCTAssertNotEqual(state.playbackEngine.activeOutputDevice?.uid, "Test DAC")
        XCTAssertNil(state.toast)
        XCTAssertEqual(state.volume, KeptPlayerSettings.carefulVolume, "an output that was not heard yet")
        state.volume = 0.8
        state.keepPlayerSettings(atQuit: true)
        XCTAssertEqual(KeptPlayerSettings.read(from: file)?.chosenOutputUID, "Test DAC")

        state.playbackEngine.configureProtectedOutputForTesting(
            device: output("Test DAC"), bitPerfectEnabled: false, isExclusiveModeActive: false, isDoPActive: false
        )
        XCTAssertEqual(state.playbackEngine.chosenOutputDeviceUID, "Test DAC")
        XCTAssertEqual(state.volume, 0.1)
        XCTAssertEqual(state.playbackEngine.volume, 0.1)
    }

    /// A DAC at full level that is switched on after the start stayed at half the slider, at every start anew. What is bit-perfect
    /// there was not any more.
    func testAnOutputSwitchedOnLaterHasItsOwnLevel() async throws {
        let kept = KeptPlayerSettings(volume: 1, chosenOutputUID: "Test DAC", volumesByOutput: ["Test DAC": 1, "Test Headphones": 0.3])
        try kept.encoded().write(to: file)
        let state = start()
        await state.ensureBootstrapped()
        XCTAssertEqual(state.volume, KeptPlayerSettings.carefulVolume, "an output that was not heard yet")
        use(output("Test DAC"), in: state)
        XCTAssertEqual(state.volume, 1)
        XCTAssertEqual(state.playbackEngine.volume, 1)

        // Nobody has set the volume yet, so the full level of the DAC does not reach the headphones.
        use(output("Test Headphones"), in: state)
        XCTAssertEqual(state.volume, 0.3)
        state.playbackStatus = .playing
        state.keepPlayerSettings()
        state.playbackStatus = .stopped
        XCTAssertEqual(state.keptPlayerSettings.volume, 1)
        XCTAssertEqual(state.keptPlayerSettings.volumesByOutput, kept.volumesByOutput)

        // From here on it is the listener's own volume, and it goes along as it always did.
        state.volume = 0.6
        use(output("Test DAC"), in: state)
        XCTAssertEqual(state.volume, 0.6)
        use(output("Test Headphones"), in: state)
        XCTAssertEqual(state.volume, 0.6)
    }

    private func use(_ device: AudioDeviceInfo, in state: AppState) {
        state.playbackEngine.configureProtectedOutputForTesting(
            device: device, bitPerfectEnabled: false, isExclusiveModeActive: false, isDoPActive: false
        )
    }

    func testPickingTheOutputOfTheMacFollowsTheMacAgain() {
        let state = start()
        state.noteChosenOutput(output("Test DAC"))
        XCTAssertEqual(state.keptPlayerSettings.chosenOutputUID, "Test DAC")
        state.noteChosenOutput(output("Speakers", isDefault: true))
        XCTAssertNil(state.keptPlayerSettings.chosenOutputUID)
    }

    /// The music moved to an output at full level, and nothing was played there: that is not a level it was heard at.
    func testAnOutputCountsAsHeardOnlyWhileMusicPlays() {
        let state = start()
        state.playbackEngine.configureProtectedOutputForTesting(
            device: output("Headphones"), bitPerfectEnabled: false, isExclusiveModeActive: false, isDoPActive: false
        )
        state.keepPlayerSettings()
        XCTAssertNil(state.keptPlayerSettings.volumesByOutput["Headphones"])
        state.playbackStatus = .playing
        state.keepPlayerSettings()
        XCTAssertEqual(state.keptPlayerSettings.volumesByOutput["Headphones"], 1)
        state.playbackStatus = .stopped
    }

    func testAnAlbumSessionDoesNotTakeShuffleAndRepeat() {
        let state = start()
        state.shuffleMode = .tracks
        state.repeatMode = .all
        let songs = MacRobot.songs(3)
        state.activeAlbumSessionSavedShuffleMode = .tracks
        state.activeAlbumSessionTracker = AlbumSessionTracker(
            albumKey: "album",
            plan: AlbumSessionPlanner.plan(tracks: songs, medium: .vinylLP12),
            startedAt: Date(),
            previousPlaybackState: AlbumSessionPlaybackState(
                shuffleEnabled: true, crossfadeEnabled: false, skipSilenceEnabled: false, repeatMode: "all"
            )
        )
        state.shuffleMode = .off
        state.repeatMode = .off
        state.keepPlayerSettings(atQuit: true)
        let kept = KeptPlayerSettings.read(from: file)
        XCTAssertEqual(kept?.shuffleMode, .tracks)
        XCTAssertEqual(kept?.repeatMode, .all)
    }
}
