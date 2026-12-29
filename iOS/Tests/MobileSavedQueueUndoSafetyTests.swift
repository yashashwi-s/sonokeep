import XCTest
import SonoKeepCore
@testable import SonoKeepAudio
@testable import SonoKeep

final class MobileSavedQueueUndoSafetyTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepSavedQueueUndoSafety-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    private func writeWAV(named name: String, sourceID: UUID? = nil) throws -> Track {
        let url = tempDir.appendingPathComponent("\(name).wav")
        let sampleRate = 48_000
        let frameCount = 4_800
        let dataSize = frameCount * 2
        var data = Data(capacity: 44 + dataSize)
        func appendText(_ s: String) { data.append(contentsOf: s.utf8) }
        func appendLE<T: FixedWidthInteger>(_ v: T) {
            withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) }
        }
        appendText("RIFF"); appendLE(UInt32(36 + dataSize)); appendText("WAVE")
        appendText("fmt "); appendLE(UInt32(16)); appendLE(UInt16(1)); appendLE(UInt16(1))
        appendLE(UInt32(sampleRate)); appendLE(UInt32(sampleRate * 2)); appendLE(UInt16(2)); appendLE(UInt16(16))
        appendText("data"); appendLE(UInt32(dataSize))
        data.append(Data(count: dataSize))
        try data.write(to: url)
        var track = Track(
            filePath: url.path,
            format: .wav,
            sampleRate: sampleRate,
            bitDepth: 16,
            channels: 1,
            durationSeconds: 0.1,
            isLossless: true,
            title: name,
            artists: ["Artist"],
            album: "Album"
        )
        track.sourceID = sourceID
        return track
    }

    @MainActor
    func testMoveIntoNonEmptyDatabaseSavedQueueUndoRedoUndoDoesNotTrap() async throws {
        let db = try LibraryDatabase(inMemory: true)
        let source = LibrarySource(name: "SavedQueueSafety", rootPath: tempDir.path)
        try await db.upsertSource(source)

        let tracks = try (1...4).map { idx in
            try writeWAV(named: "track_\(idx)", sourceID: source.id)
        }
        try await db.upsertTracks(tracks)

        let defaults = try XCTUnwrap(UserDefaults(suiteName: "audio.sonokeep.tests.savedqueue.\(UUID().uuidString)"))
        let controller = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: tempDir,
            userDefaults: defaults,
            enableSystemIntegration: false
        )
        defer { controller.stopPlayback() }

        // Create non-empty destination queue B (2 tracks), then active queue A (4 tracks).
        await controller.play(tracks: [tracks[0], tracks[1]], startingAt: 0)
        controller.pausePlayback()
        await controller.saveCurrentQueue(named: "Destination Queue")
        let queueB = try XCTUnwrap(controller.savedQueues.first(where: { $0.name == "Destination Queue" }))
        XCTAssertEqual(queueB.trackIDs.count, 2)

        await controller.play(tracks: tracks, startingAt: 0)
        controller.pausePlayback()
        await controller.saveCurrentQueue(named: "Source Queue")
        let queueA = try XCTUnwrap(controller.savedQueues.first(where: { $0.name == "Source Queue" }))
        XCTAssertEqual(controller.activeSavedQueueID, queueA.id)

        // Move a track from Queue A into non-empty DB-backed Queue B.
        let movedTrack = controller.queue[2]
        await controller.moveQueueTrack(at: 2, toSavedQueue: queueB.id)
        XCTAssertEqual(controller.queue.count, 3)
        XCTAssertNil(controller.queueError)

        // Undo 1
        controller.undoLastQueueMutation()
        await controller.waitForPendingQueueWrites()
        let afterUndo1 = try await db.fetchSavedQueue(id: queueB.id)
        XCTAssertEqual(afterUndo1?.trackIDs, queueB.trackIDs)
        XCTAssertEqual(controller.queue.count, 4)

        // Redo (previously polluted inMemorySavedTracks with a 1-element array in DB mode)
        controller.redoLastQueueMutation()
        await controller.waitForPendingQueueWrites()
        let afterRedo = try await db.fetchSavedQueue(id: queueB.id)
        XCTAssertEqual(afterRedo?.trackIDs, queueB.trackIDs + [movedTrack.id])
        XCTAssertEqual(controller.queue.count, 3)

        // Undo 2 (previously trapped with index out of range at occurrence == 2)
        controller.undoLastQueueMutation()
        await controller.waitForPendingQueueWrites()
        let afterUndo2 = try await db.fetchSavedQueue(id: queueB.id)
        XCTAssertEqual(afterUndo2?.trackIDs, queueB.trackIDs)
        XCTAssertEqual(controller.queue.count, 4)
        XCTAssertNil(controller.queueError)
    }

    @MainActor
    func testMoveIntoNonEmptyInMemorySavedQueueUndoRedoUndoStaysConsistent() async throws {
        let tracks = try (1...3).map { idx in
            try writeWAV(named: "mem_\(idx)")
        }

        let defaults = try XCTUnwrap(UserDefaults(suiteName: "audio.sonokeep.tests.savedqueue.mem.\(UUID().uuidString)"))
        let controller = MobilePlaybackController(
            database: nil,
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: tempDir,
            userDefaults: defaults,
            enableSystemIntegration: false
        )
        defer { controller.stopPlayback() }

        await controller.play(tracks: [tracks[0], tracks[1]], startingAt: 0)
        controller.pausePlayback()
        await controller.saveCurrentQueue(named: "InMemory Dest")
        let dest = try XCTUnwrap(controller.savedQueues.first(where: { $0.name == "InMemory Dest" }))

        await controller.play(tracks: tracks, startingAt: 0)
        controller.pausePlayback()
        await controller.saveCurrentQueue(named: "InMemory Source")

        await controller.moveQueueTrack(at: 2, toSavedQueue: dest.id)
        let previewAfterMove = await controller.previewTracks(forSavedQueue: dest.id)
        XCTAssertEqual(previewAfterMove.count, 3)

        controller.undoLastQueueMutation()
        let previewAfterUndo1 = await controller.previewTracks(forSavedQueue: dest.id)
        XCTAssertEqual(previewAfterUndo1.count, 2)

        controller.redoLastQueueMutation()
        let previewAfterRedo = await controller.previewTracks(forSavedQueue: dest.id)
        XCTAssertEqual(previewAfterRedo.count, 3)

        controller.undoLastQueueMutation()
        let previewAfterUndo2 = await controller.previewTracks(forSavedQueue: dest.id)
        XCTAssertEqual(previewAfterUndo2.count, 2)
    }
}
