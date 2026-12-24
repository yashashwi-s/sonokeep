import Combine
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// Long work says what it does, counts, can be stopped and leaves the library in order.
@MainActor
final class RunningWorkTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepRunningWork-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func makeState(_ name: String) async -> AppState {
        let state = AppState(appDataDirectory: folder.appendingPathComponent(name), inMemory: true)
        await state.bootstrap()
        state.preferences.hasChosenStartingView = true
        return state
    }

    private func writeSongs(_ count: Int, in name: String) throws -> [URL] {
        let music = folder.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        return try (1...count).map { number in
            let url = music.appendingPathComponent(String(format: "%03d Song.wav", number))
            try TestFixtures.writeTaggedWAV(to: url, title: "Song \(number)", trackNumber: number)
            return url
        }
    }

    func testQuickWorkShowsNothingAndLongWorkCanBeStopped() async {
        let running = RunningWork()
        let quick = running.begin("Quick")
        running.end(quick)

        let taskToCancel = WorkCounter()
        let long = running.begin("Long", total: 10, onStop: { taskToCancel.set(done: taskToCancel.count.done + 1) })
        long.set(done: 4)
        await eventually { !running.shown.isEmpty }
        XCTAssertEqual(running.shown.map(\.title), ["Long"], "Work that ended at once must never appear")
        XCTAssertEqual(running.shown.first?.counter.count, WorkCounter.Count(done: 4, total: 10))

        running.stop(long.id)
        running.stop(long.id)
        XCTAssertEqual(taskToCancel.count.done, 1)
        XCTAssertTrue(long.stopRequested)
        XCTAssertEqual(running.shown.first?.isStopping, true)
        running.end(long)
        running.end(long)
        await eventually { running.shown.isEmpty }
        XCTAssertTrue(running.shown.isEmpty)
    }

    func testAStoppedScanKeepsWhatItReadAndTheNextOneAddsTheRest() async throws {
        let songs = try writeSongs(60, in: "Music")
        let state = await makeState("Scan")
        let source = LibrarySource(name: "Music", rootPath: songs[0].deletingLastPathComponent().path, isOnline: true)
        try await state.database.upsertSource(source)
        state.sources = [source]
        let batches = ScanStreamingConfiguration(firstBatchSize: 10, subsequentBatchSize: 10, uiRefreshThrottleSeconds: 0)

        let stopping = state.$allTracks.sink { tracks in
            if state.isScanning, !tracks.isEmpty { state.runningWork.stopAll() }
        }
        await state.scanSource(source, isMacAppStore: false, streamingConfig: batches)
        stopping.cancel()

        XCTAssertFalse(state.isScanning)
        XCTAssertFalse(state.allTracks.isEmpty, "Songs that were read stay in the library")
        XCTAssertLessThan(state.allTracks.count, 60, "Stop must stop")
        XCTAssertEqual(state.toast?.title, String(localized: "Scan Stopped"))
        XCTAssertNil(state.sources.first?.lastScanDate, "A stopped scan is not a finished one")

        await state.scanSource(source, isMacAppStore: false, streamingConfig: batches)
        XCTAssertEqual(state.allTracks.count, 60)

        // Stopped with every song known: none of those not looked at may count as missing.
        try TestFixtures.writeTaggedWAV(to: songs[0], title: "New Name", durationSeconds: 0.2)
        let stoppingAgain = state.$isScanning.sink { if $0 { Task { @MainActor in state.runningWork.stopAll() } } }
        await state.scanSource(source, isMacAppStore: false, streamingConfig: batches)
        stoppingAgain.cancel()
        XCTAssertEqual(state.allTracks.count, 60)
        XCTAssertFalse(state.allTracks.contains(where: \.isOffline))
    }

    func testDroppedFilesSayWhatHappenedToThem() async throws {
        var files = try writeSongs(12, in: "Dropped")
        let broken = folder.appendingPathComponent("Broken.flac")
        try Data("not music".utf8).write(to: broken)
        files.append(broken)
        let state = await makeState("Drop")

        await state.importDroppedURLs(files, isMacAppStore: false)
        XCTAssertEqual(state.allTracks.count, 12)
        XCTAssertEqual(state.toast?.title, String(localized: "Imported Tracks"))
        XCTAssertTrue(state.toast?.detail?.contains(countText(1, "file")) == true, state.toast?.detail ?? "no message")

        await state.importDroppedURLs(Array(files.prefix(12)), isMacAppStore: false)
        XCTAssertEqual(state.allTracks.count, 12)
        XCTAssertEqual(state.toast?.title, String(localized: "Already in Your Library"))

        await state.importDroppedURLs([broken], isMacAppStore: false)
        XCTAssertEqual(state.toast?.title, String(localized: "Files Not Added"))
        XCTAssertEqual(state.toast?.isError, true)
    }

    func testDroppedFilesStopWhenAsked() async throws {
        let files = try writeSongs(5, in: "Stopped")
        let state = await makeState("DropStop")
        let work = WorkCounter(total: files.count)
        work.requestStop()
        let read = await DroppedFiles(files, isMacAppStore: false).readSongs(database: state.database, work: work)
        XCTAssertTrue(read.newTracks.isEmpty)
        XCTAssertEqual(read.unreadableCount, 0)
    }
}
