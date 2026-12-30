import UniformTypeIdentifiers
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
    private let station = InternetRadioStation(name: "Nowhere", streamURL: "https://radio.invalid/stream")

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

    /// They used to change only the songs, and the station played on as loud as before.
    func testMuteAndTheVolumeSliderMeanTheRadioToo() {
        let radio = state.internetRadioPlayer
        radio.volume = 0.8
        state.volume = 1
        turnOn()
        XCTAssertEqual(radio.loudness, 0.8, accuracy: 0.001)
        state.volume = 0.5
        XCTAssertLessThan(radio.loudness, 0.4)
        XCTAssertGreaterThan(radio.loudness, 0)
        XCTAssertEqual(radio.volume, 0.8, "The station's own slider stays")
        state.isMuted = true
        XCTAssertEqual(radio.loudness, 0)
        let other = state.makeSecondaryBrowserState()
        other.isMuted = false
        other.volume = 1
        XCTAssertEqual(radio.loudness, 0.8, accuracy: 0.001, "from a second window")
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

    /// Command-D during the radio put a bookmark into the song that was paused for it.
    func testNoBookmarkInTheSongThatWaits() async throws {
        let song = Track(filePath: "/Records/a.flac", format: .flac, durationSeconds: 200, title: "Waits", artists: ["A"])
        try await state.database.upsertTracks([song])
        state.currentTrack = song
        turnOn()
        XCTAssertTrue(state.isRadioPlayingInMenuBar)
        state.performCommand(.addBookmark)
        try await Task.sleep(for: .milliseconds(300))
        let during = try await state.database.fetchBookmarks(forTrackID: song.id)
        XCTAssertEqual(during.count, 0)
        state.internetRadioPlayer.stop()
        state.performCommand(.addBookmark)
        await eventually { state.lastBookmarkConfirmation != nil }
        XCTAssertEqual(state.lastBookmarkConfirmation?.trackID, song.id)
    }

    /// Import .pls / .m3u: the panel must not show such files in grey.
    func testStationListsCanBeChosen() throws {
        for ending in ["pls", "m3u", "m3u8", "txt"] {
            let type = try XCTUnwrap(UTType(filenameExtension: ending))
            XCTAssertTrue(InternetRadioTunerView.stationListTypes.contains { type.conforms(to: $0) }, ending)
        }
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

    /// Two windows show the radio. Each one changes the stored list, not the one it happens to show.
    func testAStationAddedInOneWindowSurvivesAChangeInTheOther() throws {
        let name = "SonoKeepStationTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let shownInBoth = InternetRadioStation.curatedDefaults
        let starred = try XCTUnwrap(shownInBoth.first)
        InternetRadioTunerView.changeStations(shown: shownInBoth, in: defaults) { $0.append(station) }
        let list = InternetRadioTunerView.changeStations(shown: shownInBoth, in: defaults) { $0[0].isFavorite = true }
        XCTAssertTrue(list.contains { $0.id == station.id })
        XCTAssertEqual(list.first { $0.id == starred.id }?.isFavorite, true)
        XCTAssertEqual(list.count, shownInBoth.count + 1)
    }

    /// A bookmark tells the open pages to read the lists again. With nothing stored, the built-in stations disappeared.
    func testTheBuiltInStationsStayWhileNothingIsStored() throws {
        let name = "SonoKeepStationTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let builtIn = InternetRadioStation.curatedDefaults
        XCTAssertFalse(builtIn.isEmpty)
        XCTAssertEqual(InternetRadioTunerView.stationsToShow(insteadOf: builtIn, in: defaults).map(\.id), builtIn.map(\.id))
        XCTAssertEqual(InternetRadioTunerView.putBack(station, at: 0, in: defaults).count, builtIn.count + 1)
    }

    /// "Start Radio" on a song showed the internet stations when these were open last.
    func testStartRadioFromASongShowsItsStation() {
        let song = Track(filePath: "/Music/seed.flac", title: "Seed")
        state.radioWorkspaceMode = .liveRadio
        state.startRadio(from: song)
        XCTAssertEqual(state.destination, .radio)
        XCTAssertEqual(state.radioWorkspaceMode, .seed)
        XCTAssertEqual(state.activeRadioSeedTrack?.id, song.id)
    }

    /// After the last station was deleted, all of the built-in ones were back at the next visit, and in the other window.
    func testDeletedStationsStayDeletedWhenNoneIsLeft() throws {
        let name = "SonoKeepStationTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let builtIn = InternetRadioStation.curatedDefaults
        InternetRadioTunerView.changeStations(shown: builtIn, in: defaults) { $0.removeAll() }
        XCTAssertEqual(InternetRadioTunerView.stationsToShow(insteadOf: builtIn, in: defaults), [])
        let list = InternetRadioTunerView.changeStations(shown: builtIn, in: defaults) { $0.append(station) }
        XCTAssertEqual(list.map(\.id), [station.id])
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
