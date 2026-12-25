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

    func testAPageFindsItsWorkAgainAndCanStopIt() async {
        let running = RunningWork()
        let sync = running.begin("Sync", kind: .portableSync)
        let task = Task { while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) } }
        running.whenStopped(sync) { task.cancel() }
        XCTAssertTrue(running.isRunning(.portableSync))
        XCTAssertFalse(running.isRunning(.conversion))

        running.stop(.portableSync)
        XCTAssertTrue(sync.stopRequested)
        await task.value
        running.end(sync)
        await running.waitUntilDone(.portableSync)
        XCTAssertFalse(running.isRunning(.portableSync))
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

    func testAStoppedDuplicateSearchKeepsWhatItRead() async throws {
        let urls = try writeSongs(6, in: "Same")
        let tracks = try urls.map { try MetadataIO.readTrack(at: $0).track }
        let work = WorkCounter(total: 6)
        let search = Task.detached {
            await DuplicateFinder.findDuplicatesComputingMissing(tracks: tracks, method: .exactHash, onProgress: { done, _ in
                work.set(done: done)
                if done == 3 { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        let result = await search.value
        XCTAssertTrue(result.groups.isEmpty)
        XCTAssertEqual(work.count.done, 3, "Stop must end the reading, not only hide it")
        XCTAssertEqual(result.enrichedTracks.filter { $0.fileHash?.isEmpty == false }.count, 3)
    }

    func testAStoppedMixtapeLeavesNoHalfFolder() async throws {
        let tracks = try writeSongs(4, in: "Tape").map { try MetadataIO.readTrack(at: $0).track }
        let target = folder.appendingPathComponent("Export", isDirectory: true)
        let request = DigitalMixtapeRequest(
            title: "Tape", creator: "", dedicationNote: "", tracks: tracks, artworkData: nil, includeM3U8: true, includeLinerNotes: true
        )
        XCTAssertThrowsError(try DigitalMixtapeExporter.export(request, into: target) { index in
            if index == 2 { throw CancellationError() }
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), [])
    }

    // MARK: - What the window says

    func testTheLineForLongWorkTakesItsOwnPlaceBelowTheSongs() async throws {
        let robot = try await MacRobot(tracks: MacRobot.songs(40)) { $0.destination = .allTracks }
        defer { robot.close() }
        func listHeight() -> CGFloat { robot.table?.enclosingScrollView?.frame.height ?? 0 }
        await robot.settle(0.5)
        let before = listHeight()
        XCTAssertGreaterThan(before, 100)

        let work = robot.state.runningWork.begin("Reading", total: 10)
        await eventually { await robot.settle(0.1); return listHeight() < before - 10 }
        XCTAssertEqual(listHeight(), before - RunningWorkStrip.rowHeight, accuracy: 3, "The line must not cover songs")

        robot.state.runningWork.end(work)
        await eventually { await robot.settle(0.1); return listHeight() > before - 1 }
        XCTAssertEqual(listHeight(), before, accuracy: 1)
    }

    func testAnEmptyLibraryIsOnlyCalledEmptyAfterItWasRead() async throws {
        let state = AppState(appDataDirectory: folder.appendingPathComponent("Fresh"), inMemory: true)
        XCTAssertTrue(state.shouldShowEmptyLibrary)
        XCTAssertFalse(state.hasReadLibrary, "Before that the window must not ask for music that may be there")
        await state.ensureBootstrapped()
        XCTAssertTrue(state.hasReadLibrary)
    }

    func testAFolderWithoutSongsSaysSo() async throws {
        let music = folder.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        try Data("text".utf8).write(to: music.appendingPathComponent("notes.txt"))
        let state = await makeState("Empty")
        let source = LibrarySource(name: "Pictures", rootPath: music.path, isOnline: true)
        try await state.database.upsertSource(source)
        state.sources = [source]
        await state.scanSource(source, isMacAppStore: false)
        XCTAssertEqual(state.toast?.title, String(localized: "No Songs Found"))
        XCTAssertTrue(state.toast?.detail?.contains("Pictures") == true)
    }

    // MARK: - Stop puts files back

    func testStoppingATagEditPutsTheFilesBack() async throws {
        let urls = try writeSongs(4, in: "Edit")
        let before = try urls.map { try Data(contentsOf: $0) }
        let tracks = try urls.map { try MetadataIO.readTrack(at: $0).track }
        let edited = tracks.map { track -> Track in
            var copy = track
            copy.title = "Edited"
            return copy
        }
        let writer = SafeTagWriter(snapshotDirectory: folder.appendingPathComponent("Snapshots", isDirectory: true))
        let id = UUID()
        let work = WorkCounter(total: 4)
        XCTAssertThrowsError(try writer.writeTracks(
            edited,
            baseTracksByID: Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) }),
            policy: .canWriteTags,
            operationName: "Edit",
            transactionID: id,
            onProgress: { index, _ in
                if index == 2 { work.requestStop() }
                try work.startItem(index)
            }
        )) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(work.count.done, 1, "Two files were written before Stop")
        for (url, bytes) in zip(urls, before) {
            XCTAssertEqual(try MetadataIO.readTrack(at: url).track.title, try titleIn(bytes, like: url))
        }
        XCTAssertEqual(writer.loadPersistedTransaction(id: id)?.isRestored, true)
    }

    private func titleIn(_ bytes: Data, like url: URL) throws -> String {
        let copy = folder.appendingPathComponent("copy-\(UUID().uuidString).\(url.pathExtension)")
        try bytes.write(to: copy)
        return try MetadataIO.readTrack(at: copy).track.title
    }

    func testStoppingAMoveBringsTheFilesBack() async throws {
        let urls = try writeSongs(4, in: "Move")
        let target = folder.appendingPathComponent("Target", isDirectory: true)
        let moves = urls.map {
            FileMoveRecord(trackID: UUID(), sourcePath: $0.path, destinationPath: target.appendingPathComponent($0.lastPathComponent).path)
        }
        XCTAssertThrowsError(try FileOrganizer.executeMoves(moves, policy: .canWriteTags, onProgress: { index, _ in
            if index == 3 { throw CancellationError() }
        })) { XCTAssertTrue($0 is CancellationError) }
        for url in urls { XCTAssertTrue(FileManager.default.fileExists(atPath: url.path)) }
        let left = (try? FileManager.default.contentsOfDirectory(atPath: target.path)) ?? []
        XCTAssertEqual(left, [])
    }
}
