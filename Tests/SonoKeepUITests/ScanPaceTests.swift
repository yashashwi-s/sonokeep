import Combine
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// During a first scan the window stood still again and again, because the lists were made anew every second, however long that took.
@MainActor
final class ScanPaceTests: XCTestCase {
    private var folder: URL!

    @MainActor private final class ListBeingMade {
        var isMade: CheckedContinuation<Void, Never>?
    }

    @MainActor private final class Showings {
        var all: [(at: TimeInterval, wait: TimeInterval)] = []
    }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepPace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testThePauseGrowsWithTheWorkAndHasAnEnd() {
        let pace = ScanPace()
        XCTAssertFalse(pace.isDue(after: 0.8, shortest: 0.9))
        XCTAssertTrue(pace.isDue(after: 0.9, shortest: 0.9))

        pace.finished(work: 0.01)
        XCTAssertTrue(pace.isDue(after: 0.9, shortest: 0.9), "a small library shows its songs as often as before")
        pace.finished(work: 0.25)
        XCTAssertFalse(pace.isDue(after: 1.9, shortest: 0.9))
        XCTAssertTrue(pace.isDue(after: 2, shortest: 0.9))
        pace.finished(work: 60)
        XCTAssertFalse(pace.isDue(after: ScanPace.longestPause - 0.1, shortest: 0.9))
        XCTAssertTrue(pace.isDue(after: ScanPace.longestPause, shortest: 0.9))
        XCTAssertTrue(pace.isDue(after: 0, shortest: 0), "without a pause every batch is shown")
    }

    func testSongsThatAreDueLeaveTheWindowToAClick() {
        let pace = ScanPace()
        pace.noteClick(at: 100)
        XCTAssertFalse(pace.isDue(after: 0.5, shortest: 0.9, now: 102), "the pause between two parts stays")
        XCTAssertFalse(pace.isDue(after: 0.9, shortest: 0.9, now: 100.1))
        XCTAssertFalse(pace.isDue(after: 1.7, shortest: 0.9, now: 100.9))
        XCTAssertTrue(pace.isDue(after: 1.8, shortest: 0.9, now: 101))
        XCTAssertTrue(pace.isDue(after: 0, shortest: 0, now: 100.1), "without a pause every batch is shown")
        pace.noteClick(at: 102)
        pace.finished(work: 0.01)
        XCTAssertFalse(pace.isDue(after: 1, shortest: 0.9, now: 102.5), "the end of the last showing does not forget the click")
    }

    func testTheListAClickAskedForIsNotBegunAgain() {
        let pace = ScanPace()
        pace.noteClick(at: 100, asksForList: true)
        pace.noteClick(at: 100.2, asksForList: true)
        pace.listIsThere(at: 100.3)
        XCTAssertFalse(pace.isDue(after: 2, shortest: 0.9, now: 102), "the second list is not there yet")
        XCTAssertTrue(pace.isDue(after: 0.9 + ScanPace.longestRest, shortest: 0.9, now: 102), "but songs do not wait for ever")
        pace.listIsThere(at: 102.5)
        XCTAssertFalse(pace.isDue(after: 2.5, shortest: 0.9, now: 102.6), "the list is being drawn")
        XCTAssertTrue(pace.isDue(after: 3.4, shortest: 0.9, now: 103.5))
    }

    /// A minute of a scan that reads a song every 20 milliseconds, with a click every so often. Returns when songs were shown.
    private func showings(clickEvery pause: TimeInterval?) -> (shown: [TimeInterval], clicks: [TimeInterval]) {
        let pace = ScanPace()
        pace.finished(work: 0.25)
        var shown: [TimeInterval] = [0], clicks: [TimeInterval] = []
        for step in 1...3_000 {
            let now = Double(step) * 0.02
            if let pause, now - (clicks.last ?? 0) >= pause {
                clicks.append(now)
                pace.noteClick(at: now)
            }
            if pace.isDue(after: now - shown[shown.count - 1], shortest: 0.9, now: now) { shown.append(now) }
        }
        return (shown, clicks)
    }

    func testClicksDoNotKeepTheSongsAway() {
        let quiet = showings(clickEvery: nil).shown
        XCTAssertGreaterThanOrEqual(quiet.count, 29, "nobody clicks: every two seconds as before")

        let busy = showings(clickEvery: 0.5).shown
        let waits = zip(busy.dropFirst(), busy).map { $0 - $1 }
        XCTAssertGreaterThanOrEqual(busy.count, 11)
        XCTAssertLessThanOrEqual(waits.max() ?? 99, 2 + ScanPace.longestRest + 0.05)

        let calm = showings(clickEvery: 3.1)
        let disturbed = calm.clicks.filter { click in calm.shown.contains { $0 >= click && $0 < click + 0.95 } }
        XCTAssertEqual(disturbed, [], "no songs come right after a click")
        XCTAssertGreaterThanOrEqual(calm.shown.count, 19)
    }

    func testAPageAnAlbumAndASongTellTheScanOfTheClick() async {
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        let second = state.makeSecondaryBrowserState()
        let model = AlbumGridViewModel()
        let pace = state.scanPace
        @MainActor func isHeldBack(by click: () -> Void) async -> Bool {
            let isFree = await eventually { pace.isDue(after: 1, shortest: 0.9) }
            XCTAssertTrue(isFree)
            let before = ScanPace.now()
            click()
            return !pace.isDue(after: 1, shortest: 0.9, now: before)
        }
        state.destination = .allTracks
        let withoutScan = await isHeldBack { state.destination = .genres }
        XCTAssertFalse(withoutScan)
        state.isScanning = true
        let page = await isHeldBack { state.destination = .artists }
        XCTAssertTrue(page)
        let samePage = await isHeldBack { state.destination = .artists }
        XCTAssertFalse(samePage)
        let song = await isHeldBack { state.selectedTrackIDs = [UUID()] }
        XCTAssertTrue(song)
        let album = await isHeldBack { model.scheduleExpandAlbum(nil, appState: state) }
        XCTAssertTrue(album)
        let otherWindow = await isHeldBack { second.destination = .folders }
        XCTAssertTrue(otherWindow)
        state.isScanning = false
    }

    /// Clicks on pages in the real window while songs arrive, once as before and once with the rest after a click. The times are
    /// only printed, because they say nothing about a shared machine. What is checked is that no songs arrive right after a click.
    func testHowLongTheWindowStandsStillAfterAClickDuringAScan() async throws {
        let songs = MacRobot.songs(4_000)
        for rests in [false, true] {
            let robot = try await MacRobot(tracks: Array(songs[..<3_000]))
            let state = robot.state
            state.isScanning = true
            // Nobody tells a pace of its own about the clicks.
            let pace = rests ? state.scanPace : ScanPace()
            let showings = Showings()
            let scan = Task { @MainActor in
                var next = 3_000
                var last = ScanPace.now()
                while !Task.isCancelled, next < songs.count {
                    let wait = ScanPace.now() - last
                    if pace.isDue(after: wait, shortest: 0.9) {
                        last = ScanPace.now()
                        showings.all.append((at: last, wait: wait))
                        let batch = Array(songs[next..<min(next + 60, songs.count)])
                        next += 60
                        pace.show(in: state) {
                            state.publishIncrementalScanBatch(batch, refreshedStats: nil, isFirstPlayableBatch: false)
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
            var clicks: [TimeInterval] = []
            var longest: [Int] = []
            let pages: [SidebarDestination] = [.artists, .allTracks, .albums, .genres]
            for page in pages {
                await robot.settle(0.7)
                let click = ScanPace.now()
                clicks.append(click)
                state.destination = page
                var standstill: TimeInterval = 0
                var last = click
                repeat {
                    await robot.settle(0.001)
                    let now = ScanPace.now()
                    standstill = max(standstill, now - last)
                    last = now
                } while last < click + ScanPace.restAfterClick
                longest.append(Int(standstill * 1_000))
            }
            scan.cancel()
            await scan.value
            state.isScanning = false
            await state.finishMakingLists()
            robot.close()

            let shown = showings.all
            let soonAfterClick = shown.filter { showing in
                clicks.contains { showing.at >= $0 && showing.at < $0 + ScanPace.restAfterClick }
            }
            // The check on the cloud's Macs keeps only some lines of the log, among them those with "Executed 1 tests".
            print("Executed 1 tests: CLICK DURING A SCAN, \(rests ? "with rest" : "as before"): longest standstill \(longest) ms, songs came \(shown.count) times, \(soonAfterClick.count) right after a click")
            guard rests else { continue }
            // On a very slow machine songs may have waited as long as they ever do.
            let tooSoon = soonAfterClick.filter { $0.wait < ScanPace.longestRest }
            XCTAssertEqual(tooSoon.count, 0, "\(shown), \(clicks)")
        }
    }

    func testTheNextSongsWaitUntilTheLastOnesAreOnScreen() async {
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        let pace = ScanPace()
        let list = ListBeingMade()
        pace.show(in: state) { state.filterTask = Task { await withCheckedContinuation { list.isMade = $0 } } }
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(pace.isDue(after: ScanPace.longestPause, shortest: 0.05), "the list was not there yet")
        XCTAssertTrue(pace.isDue(after: 60, shortest: 0.05), "but it does not wait for ever")
        list.isMade?.resume()
        let isDue = await eventually { pace.isDue(after: ScanPace.longestPause, shortest: 0.05) }
        XCTAssertTrue(isDue)
    }

    /// Every time songs are shown the main thread is kept busy here, as a library of many thousand songs does it.
    func testASlowWindowIsMadeAnewLessOftenAndShowsEverySongInTheEnd() async throws {
        let count = 240
        let music = folder.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        for number in 1...count {
            try TestFixtures.writeTaggedWAV(
                to: music.appendingPathComponent(String(format: "%03d.wav", number)), title: String(format: "Song %03d", (number * 77) % 241),
                artist: "Artist \(number % 9)", album: "Album \(number % 20)", year: 2_000, trackNumber: number % 12 + 1
            )
        }
        let state = AppState(appDataDirectory: folder.appendingPathComponent("App"), inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.bootstrap()
        state.preferences.hasChosenStartingView = true
        state.destination = .allTracks
        let second = state.makeSecondaryBrowserState()
        let source = LibrarySource(name: "Music", rootPath: music.path, isOnline: true)
        try await state.database.upsertSource(source)
        state.sources = [source]

        let work = 0.1
        var shown: [Int] = []
        var chosen: Set<UUID> = []
        let watching = state.$allTracks.dropFirst().sink { songs in
            guard state.isScanning, !songs.isEmpty else { return }
            if songs.count > shown.last ?? 0 { shown.append(songs.count) }
            let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            while Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) < work * 1_000_000_000 {}
            if chosen.isEmpty {
                chosen = [songs[0].id, songs[1].id]
                state.selectedTrackIDs = chosen
                let loved = songs[1].id
                Task { await state.setTrackLoved(trackID: loved, isLoved: true) }
            }
        }
        defer { watching.cancel() }
        let config = ScanStreamingConfiguration(firstBatchSize: 5, subsequentBatchSize: 5, uiRefreshThrottleSeconds: 0.01)
        let start = CFAbsoluteTimeGetCurrent()
        await state.scanSource(source, isMacAppStore: false, streamingConfig: config)
        let took = CFAbsoluteTimeGetCurrent() - start

        // The first songs at once and the last ones at the end. In between only as often as the pauses let it.
        XCTAssertEqual(shown.first, 5)
        XCTAssertEqual(shown.last, count)
        XCTAssertLessThanOrEqual(Double(shown.count), took / (work * ScanPace.pausePerSecondOfWork) + 2, "\(shown) in \(took) s")
        let isMade = await eventually { state.displayedTracks.count == count && second.displayedTracks.count == count }
        XCTAssertTrue(isMade, "\(state.displayedTracks.count), \(second.displayedTracks.count)")

        // Exactly what the library holds, as after a start of the app.
        XCTAssertEqual(state.selectedTrackIDs, chosen)
        XCTAssertEqual(state.libraryStats.totalTracks, count)
        let songs = state.displayedTracks, others = second.displayedTracks
        let saved = try await state.database.fetchAllTracks()
        XCTAssertEqual(Set(songs.map(\.id)), Set(saved.map(\.id)))
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: saved.map { ($0.id, $0.isLoved) }), state.tracksByID.mapValues(\.isLoved))
        XCTAssertEqual(songs.filter(\.isLoved).count, 1)
        await state.reloadTracksFromDatabase()
        await state.finishMakingLists()
        XCTAssertEqual(state.displayedTracks.map(\.id), songs.map(\.id))
        XCTAssertEqual(others.map(\.id), songs.map(\.id))
    }

    /// The sidebar asks after every batch whether there is classical music. Only the new songs are looked at.
    func testTheClassicalPageComesWithTheFirstClassicalSongAndGoesWithTheLast() async {
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        XCTAssertFalse(state.hasClassicalTracks)
        var songs = MacRobot.songs(6)
        for index in songs.indices { songs[index].composers = []; songs[index].work = nil; songs[index].genres = ["Rock"] }
        state.publishIncrementalScanBatch(Array(songs[..<3]), refreshedStats: nil, isFirstPlayableBatch: false)
        XCTAssertFalse(state.hasClassicalTracks)
        songs[4].genres = ["Neo-Classical"]
        state.publishIncrementalScanBatch(Array(songs[3...]), refreshedStats: nil, isFirstPlayableBatch: false)
        XCTAssertTrue(state.hasClassicalTracks)
        state.publishIncrementalScanBatch([songs[0]], refreshedStats: nil, isFirstPlayableBatch: false)
        XCTAssertTrue(state.hasClassicalTracks)
        songs[4].genres = ["Rock"]
        state.applyUpsertedTracks([songs[4]])
        XCTAssertFalse(state.hasClassicalTracks)
        songs[0].composers = ["Bach"]
        state.applyUpsertedTracks([songs[0]])
        XCTAssertTrue(state.hasClassicalTracks)
        state.applyDeletedTrackIDs([songs[0].id])
        XCTAssertFalse(state.hasClassicalTracks)
    }

    /// Publishing a batch of new songs into a 10,000-song library appends directly without scanning all existing tracks,
    /// while updating an existing song still replaces it in place.
    func testPublishIncrementalScanBatchFastAppendAndInPlaceUpdate() async {
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        let initial = MacRobot.songs(10_000)
        state.applyUpsertedTracks(initial)
        await state.finishMakingLists()

        state.isScanning = true
        let added = (0..<500).map { i in
            Track(filePath: "/New/\(i).wav", format: .wav, title: "New \(i)", artists: ["New Artist"], album: "New Album")
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        state.publishIncrementalScanBatch(added, refreshedStats: nil, isFirstPlayableBatch: false)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1_000.0
        state.isScanning = false
        await state.finishMakingLists()

        XCTAssertEqual(state.allTracks.count, 10_500)
        XCTAssertEqual(state.tracksByID.count, 10_500)
        XCTAssertEqual(state.displayedTracks.count, 10_500)
        XCTAssertLessThan(elapsedMs, 50.0, "Appending 500 new scan tracks took \(elapsedMs) ms on main thread")

        // Mixed batch: update an existing track AND add a new one -> existing must be replaced in place (no duplicate).
        var updated = initial[42]
        updated.title = "Renamed Track 42"
        let extra = Track(filePath: "/Extra/1.wav", format: .wav, title: "Extra 1", artists: ["A"], album: "B")
        state.publishIncrementalScanBatch([updated, extra], refreshedStats: nil, isFirstPlayableBatch: false)
        await state.finishMakingLists()

        XCTAssertEqual(state.allTracks.count, 10_501)
        XCTAssertEqual(state.tracksByID[updated.id]?.title, "Renamed Track 42")
        XCTAssertEqual(state.allTracks.filter { $0.id == updated.id }.map(\.title), ["Renamed Track 42"])
        XCTAssertEqual(state.tracksByID[extra.id]?.title, "Extra 1")
    }
}
