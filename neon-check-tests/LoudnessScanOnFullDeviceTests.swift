import Foundation
import SQLite3
import XCTest
import SonoKeepAudio
import SonoKeepCore

/// Target: SonoKeepAudioTests. For number 56, on `claude/neon-mobile`: only its second half, songs that could not be saved.
/// That the next batch is ordered although levelling is off, or Stop was pressed, needs a way to ask for that first.
final class LoudnessScanOnFullDeviceTests: XCTestCase {
    private final class Notes: @unchecked Sendable {
        private let lock = NSLock()
        private var orderedCount = 0
        private var totalCount = 0
        var ordered: Int { lock.withLock { orderedCount } }
        var total: Int { lock.withLock { totalCount } }
        func order() { lock.withLock { orderedCount += 1 } }
        func found(_ songs: Int) { lock.withLock { totalCount = max(totalCount, songs) } }
    }

    private var folder: URL!
    private var databaseURL: URL!
    private var database: LibraryDatabase!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepLoudnessFull-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        databaseURL = folder.appendingPathComponent("library.sqlite")
        database = try LibraryDatabase(url: databaseURL)
    }

    override func tearDownWithError() throws {
        database?.closeSynchronously()
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    /// Red now: the song counts as done, and the next batch is ordered, which measures the same song again.
    func testASongThatCouldNotBeSavedDoesNotOrderTheNextBatch() async throws {
        let info = ProcessInfo.processInfo
        try XCTSkipIf(
            info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical,
            "The scan waits for a cooler Mac or for more power"
        )
        try await addTone()
        // Reading still works, but every change of a song is refused, as on a device without space.
        try change("CREATE TRIGGER no_room BEFORE UPDATE ON tracks BEGIN SELECT RAISE(ABORT, 'database or disk is full'); END;")

        let full = try await batch()
        XCTAssertEqual(full.total, 1, "The song was not measured, so this test says nothing")
        var missing = try await database.fetchTracksMissingReplayGain(limit: nil)
        XCTAssertEqual(missing.count, 1)
        XCTAssertEqual(full.ordered, 0, "Nothing was saved, so the next batch would measure the same songs again")
        let scanner = MobileLoudnessBackgroundScanner(database: database)
        let counted = await scanner.scanMissingTracks(maxTracks: 150)
        XCTAssertEqual(counted, 0, "A song counts only after it is saved")

        // A guard: with space again the song is measured, saved and counted.
        try change("DROP TRIGGER no_room;")
        let saved = await scanner.scanMissingTracks(maxTracks: 150)
        XCTAssertEqual(saved, 1)
        missing = try await database.fetchTracksMissingReplayGain(limit: nil)
        XCTAssertEqual(missing.count, 0)
    }

    /// The same calls as in `registerBackgroundTask`.
    private func batch() async throws -> Notes {
        let notes = Notes()
        let library: LibraryDatabase = database
        let scanner = MobileLoudnessBackgroundScanner(database: library)
        let (work, _) = MobileLoudnessBackgroundScanner.runBackgroundProcessingBatch(
            maxTracks: 150,
            scan: { limit in
                await scanner.scanMissingTracks(maxTracks: limit, onProgress: { notes.found($0.total) })
            },
            cancelScan: { await scanner.cancel() },
            hasMoreTracks: {
                let remaining = (try? await library.fetchTracksMissingReplayGain(limit: 1)) ?? []
                return !remaining.isEmpty
            },
            scheduleNext: { notes.order() },
            complete: { _ in }
        )
        await work.value
        return notes
    }

    private func change(_ sql: String) throws {
        var handle: OpaquePointer?
        defer { sqlite3_close_v2(handle) }
        XCTAssertEqual(sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        let opened = try XCTUnwrap(handle)
        sqlite3_busy_timeout(opened, 5_000)
        guard sqlite3_exec(opened, sql, nil, nil, nil) == SQLITE_OK else {
            XCTFail(String(cString: sqlite3_errmsg(opened)))
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// One second of a tone, 16 bit, one channel.
    private func addTone() async throws {
        let rate = 44_100
        var samples = Data()
        for frame in 0..<rate {
            let angle = 2.0 * Double.pi * 440.0 * Double(frame) / Double(rate)
            withUnsafeBytes(of: Int16(sin(angle) * 12_000.0).littleEndian) { samples.append(contentsOf: $0) }
        }
        var file = Data()
        func text(_ value: String) { file.append(contentsOf: Array(value.utf8)) }
        func number<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
        }
        text("RIFF"); number(UInt32(36 + samples.count)); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(rate)); number(UInt32(rate * 2)); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(samples.count))
        let url = folder.appendingPathComponent("Tone.wav")
        try (file + samples).write(to: url)
        try await database.upsertTrack(Track(filePath: url.path, format: .wav, durationSeconds: 1, title: "Tone"))
    }
}
