import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

/// The reader works two to three seconds ahead. The signal path has to tell what is heard, not what is read.
@MainActor
final class HeardSignalPathTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepHeard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Six seconds, longer than what is buffered. The first song sounds on the left only, the second on the right only.
    private func song(onTheLeft: Bool) throws -> Track {
        let name = onTheLeft ? "left" : "right", frames = 6 * 44_100
        var samples = [Float](repeating: 0, count: frames * 2)
        for frame in 0..<frames { samples[frame * 2 + (onTheLeft ? 0 : 1)] = 0.4 }
        let url = folder.appendingPathComponent("\(name).wav")
        try CountedSong.floatWAV(samples, channels: 2, sampleRate: 44_100).write(to: url)
        return Track(
            filePath: url.path, format: .wav, sampleRate: 44_100, bitDepth: 32, channels: 2,
            durationSeconds: 6, isLossless: true, title: name, album: name
        )
    }

    func testTheCrossfadeIsShownWhileItIsHeard() async throws {
        let player = OfflinePlayer(songs: [], speed: 2)
        defer { player.close() }
        player.engine.crossfadeSeconds = 1.5
        try await player.engine.play(track: song(onTheLeft: true))
        try player.engine.preloadNext(track: song(onTheLeft: false))
        var shown: [(at: Int, crossfade: Bool)] = []
        while player.engine.status == .playing, player.left.count < 9 * 44_100 {
            await player.listen(1_024)
            shown.append((player.left.count, player.engine.signalPath.nodes.contains { $0.title == "Crossfade" }))
        }
        let start = try XCTUnwrap(player.right.firstIndex { $0 != 0 })
        let end = try XCTUnwrap(player.left.lastIndex { $0 != 0 })
        XCTAssertGreaterThan(end - start, 60_000)
        // What is shown is refreshed five times a second, here every 0.4 seconds of music.
        let late = 30_000
        XCTAssertFalse(shown.contains { $0.crossfade && $0.at < start }, "shown before it is heard")
        XCTAssertFalse(shown.contains { !$0.crossfade && $0.at > start + late && $0.at < end - 2_048 }, "heard and not shown")
        XCTAssertFalse(shown.contains { $0.crossfade && $0.at > end + late }, "shown when it is over")
    }

    /// Pause gives the device free for other apps. Music read during that time is still for the untouched output.
    func testMusicReadInPauseStaysUntouchedInExclusiveMode() async throws {
        let song = try CountedSong(number: 1, frames: 130_000, album: "Album", in: folder)
        let player = OfflinePlayer(songs: [song])
        defer { player.close() }
        let engine = player.engine
        engine.playbackSpeedRate = 1.25
        let dac = AudioDeviceInfo(
            deviceID: 42, uid: "dac", name: "DAC", manufacturer: "", transportType: .usb, nominalSampleRate: 44_100,
            supportedSampleRates: [44_100], outputChannels: 2, supportsHogMode: true, isDefault: false
        )
        await player.play([song])
        engine.configureProtectedOutputForTesting(device: dac, bitPerfectEnabled: true, isExclusiveModeActive: true, isDoPActive: false)
        await player.listen(4_096)
        engine.pause()
        await player.listen(20_000)
        XCTAssertFalse(engine.isExclusiveModeActive)
        try await engine.seek(to: 0.5)
        try await Task.sleep(for: .milliseconds(300)) // The reader fills the buffer.
        engine.resume()
        engine.configureProtectedOutputForTesting(device: dac, bitPerfectEnabled: true, isExclusiveModeActive: true, isDoPActive: false)
        let start = player.left.count
        await player.listen(60_000)
        XCTAssertEqual(engine.status, .playing)
        // After the short fade every sample is the one in the file.
        XCTAssertGreaterThan(player.runs().filter { $0.end > start + 10_000 }.map(\.count).max() ?? 0, 50_000)
    }

    /// Exclusive mode switched off in pause: the music goes on at the chosen speed, also what was already read.
    func testExclusiveModeSwitchedOffInPauseBringsTheChosenSpeedBack() async throws {
        let song = try CountedSong(number: 1, frames: 130_000, album: "Album", in: folder)
        let player = OfflinePlayer(songs: [song])
        defer { player.close() }
        let engine = player.engine
        engine.playbackSpeedRate = 1.25
        let dac = AudioDeviceInfo(
            deviceID: 42, uid: "dac", name: "DAC", manufacturer: "", transportType: .usb, nominalSampleRate: 44_100,
            supportedSampleRates: [44_100], outputChannels: 2, supportsHogMode: true, isDefault: false
        )
        await player.play([song])
        engine.configureProtectedOutputForTesting(device: dac, bitPerfectEnabled: true, isExclusiveModeActive: true, isDoPActive: false)
        await player.listen(4_096)
        engine.pause()
        await player.listen(20_000)
        try await engine.seek(to: 0.5)
        try await Task.sleep(for: .milliseconds(200))
        // As the settings hand it over: nothing is closed and opened again.
        var preferences = AppPreferences()
        preferences.replayGain.mode = .off // It would change every sample too.
        engine.applyPreferences(preferences, applyEQ: false)
        try await Task.sleep(for: .milliseconds(300))
        engine.resume()
        let start = player.left.count
        await player.listen(40_000)
        XCTAssertLessThan(player.runs().filter { $0.end > start + 6_000 }.map(\.count).max() ?? 0, 3_000)
    }

    /// Audio Units run where the music is read. Switched off, they must not go on for the seconds that are buffered: the
    /// limiter that catches their peaks is off by then, and the signal path does not name them any more.
    func testAudioUnitsStopAtOnceWhenTheyAreSwitchedOff() async throws {
        let song = try CountedSong(number: 1, frames: 130_000, album: "Album", in: folder)
        let player = OfflinePlayer(songs: [song], speed: 1)
        defer { player.close() }
        let engine = player.engine
        // Apple's low-pass filter, which leaves no sample as it was.
        let filter = AudioUnitComponentDescriptor(
            componentType: 0x6175_6678, componentSubType: 0x6c70_6173, componentManufacturer: 0x6170_706c, name: "Apple: AULowpass", manufacturerName: "Apple"
        )
        let slots = await engine.audioUnitHost.syncChain(
            from: AudioUnitChainPreferences(masterBypass: false, slots: [AudioUnitChainSlot(descriptor: filter, isBypassed: false, wetPercent: 100)]),
            sampleRate: 44_100
        )
        XCTAssertFalse(slots[0].status.isFailed)
        engine.refreshSignalPathForAudioUnits()
        await player.play([song])
        await player.listen(12_000)
        XCTAssertLessThan(player.runs().map(\.count).max() ?? 0, 1_000)
        engine.audioUnitHost.setMasterBypass(true)
        engine.refreshSignalPathForAudioUnits()
        await player.listen(45_000)
        XCTAssertGreaterThan(player.runs().map(\.count).max() ?? 0, 20_000)
    }

    /// The bass boost for quiet listening comes after the limiter. At the old strength it would overload at the new volume.
    func testNightContourFollowsAVolumeSliderThatIsStillMoving() {
        let player = OfflinePlayer(songs: [])
        defer { player.close() }
        let engine = player.engine
        engine.nightContourSettings.isEnabled = true
        func bass() -> Double { engine.nightContourDSP.magnitudeResponseDb(atFrequencyHz: 40) }
        engine.volume = 1
        let loud = bass()
        engine.volume = 0.2
        let quiet = bass()
        XCTAssertGreaterThan(quiet, loud + 3)
        engine.previewVolume(1)
        XCTAssertEqual(bass(), loud, accuracy: 0.01)
        engine.volume = 0.2 // Let go where it began.
        XCTAssertEqual(bass(), quiet, accuracy: 0.01)
    }

    /// Dragged up from -24 dB, the trim kept the bass boost of the quiet level until the slider was let go.
    func testNightContourFollowsATrimSliderThatIsStillMoving() {
        let player = OfflinePlayer(songs: [])
        defer { player.close() }
        let engine = player.engine
        engine.nightContourSettings.isEnabled = true
        func bass() -> Double { engine.nightContourDSP.magnitudeResponseDb(atFrequencyHz: 40) }
        engine.volume = 1
        let loud = bass()
        engine.fineDigitalTrimDb = -24
        let quiet = bass()
        XCTAssertGreaterThan(quiet, loud + 3)
        engine.fineDigitalTrimDb = 0
        XCTAssertEqual(bass(), loud, accuracy: 0.01)
        // The volume slider with the same loss leads to the same sound.
        engine.fineDigitalTrimDb = -12
        let trimmed = bass()
        engine.fineDigitalTrimDb = 0
        engine.nightContourSettings.listeningVolumeLinear = pow(10, -12.0 / 20)
        XCTAssertEqual(trimmed, bass(), accuracy: 0.01)
    }
}
