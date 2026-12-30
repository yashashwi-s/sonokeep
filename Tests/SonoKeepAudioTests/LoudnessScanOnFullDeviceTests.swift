import Foundation
import SQLite3
import XCTest
import SonoKeepAudio
import SonoKeepCore

/// Background loudness scanning does not loop
/// when storage is full (tracks are counted only after SQLite save succeeds), does not schedule
/// or reschedule when loudness levelling is off or stopped, and cancels pending background requests.
final class LoudnessScanOnFullDeviceTests: XCTestCase {
    private final class Notes: @unchecked Sendable {
        private let lock = NSLock()
        private var orderedCount = 0
        private var totalCount = 0
        private var completedValues: [Bool] = []
        var ordered: Int { lock.withLock { orderedCount } }
        var total: Int { lock.withLock { totalCount } }
        var completions: [Bool] { lock.withLock { completedValues } }
        func order() { lock.withLock { orderedCount += 1 } }
        func found(_ songs: Int) { lock.withLock { totalCount = max(totalCount, songs) } }
        func complete(_ ok: Bool) { lock.withLock { completedValues.append(ok) } }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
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

    /// A song that could not be saved (e.g. disk full) must not count as done or order the next batch.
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

    /// New songs that are only in iCloud, or gone, once filled every batch, and no other song was ever measured.
    func testSongsThatCannotBeReadDoNotUseUpTheBatch() async throws {
        let info = ProcessInfo.processInfo
        try XCTSkipIf(
            info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical,
            "The scan waits for a cooler Mac or for more power"
        )
        try await addTone()
        for number in 1...3 {
            try await database.upsertTrack(Track(
                filePath: folder.appendingPathComponent("Gone \(number).wav").path,
                dateAdded: Date().addingTimeInterval(TimeInterval(number * 60)), format: .wav, durationSeconds: 1, title: "Gone \(number)"
            ))
        }
        let measured = await MobileLoudnessBackgroundScanner(database: database).scanMissingTracks(maxTracks: 2)
        XCTAssertEqual(measured, 1)
    }

    /// When loudness levelling is disabled or stopped, neither `scheduleBackgroundProcessingIfNeeded()`
    /// nor `runBackgroundProcessingBatch` submits or reschedules a background task.
    func testDisabledLoudnessLevelingDoesNotScheduleOrRescheduleBackgroundBatches() async throws {
        let previousEnabled = MobileLoudnessBackgroundScanner.isLoudnessLevelingEnabled
        let previousSubmit = MobileLoudnessBackgroundScanner.submitScheduledProcessing
        defer {
            MobileLoudnessBackgroundScanner.isLoudnessLevelingEnabled = previousEnabled
            MobileLoudnessBackgroundScanner.submitScheduledProcessing = previousSubmit
        }

        let submissions = Counter()
        MobileLoudnessBackgroundScanner.submitScheduledProcessing = { _ in
            submissions.increment()
        }

        // 1. Direct schedule call and disabled-aware scan are suppressed while levelling is off.
        try await addTone()
        MobileLoudnessBackgroundScanner.isLoudnessLevelingEnabled = { false }
        MobileLoudnessBackgroundScanner.scheduleBackgroundProcessingIfNeeded()
        XCTAssertEqual(submissions.value, 0, "scheduleBackgroundProcessingIfNeeded must not submit while levelling is off")
        let scanner = MobileLoudnessBackgroundScanner(database: database)
        let scannedWhenOff = await scanner.scanMissingTracks(maxTracks: 150, stopWhenDisabled: true)
        XCTAssertEqual(scannedWhenOff, 0, "Background scan must not scan tracks when loudness levelling is off")

        // 2. Background batch starting while disabled skips scanning and does not reschedule.
        let disabledNotes = Notes()
        let disabledScans = Counter()
        let (disabledWork, _) = MobileLoudnessBackgroundScanner.runBackgroundProcessingBatch(
            maxTracks: 150,
            scan: { _ in
                disabledScans.increment()
                return 1
            },
            cancelScan: {},
            hasMoreTracks: { true },
            scheduleNext: { disabledNotes.order() },
            complete: { disabledNotes.complete($0) }
        )
        await disabledWork.value
        XCTAssertEqual(disabledScans.value, 0, "Disabled batch must not scan tracks")
        XCTAssertEqual(disabledNotes.ordered, 0, "Disabled batch must not reschedule")
        XCTAssertEqual(disabledNotes.completions, [true])

        // 3. Background batch disabled mid-scan (e.g. user turned levelling off or pressed Stop) must not reschedule.
        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var enabled = true
            func get() -> Bool { lock.withLock { enabled } }
            func set(_ value: Bool) { lock.withLock { enabled = value } }
        }
        let flag = Flag()
        MobileLoudnessBackgroundScanner.isLoudnessLevelingEnabled = { flag.get() }

        let midStopNotes = Notes()
        let (midStopWork, _) = MobileLoudnessBackgroundScanner.runBackgroundProcessingBatch(
            maxTracks: 150,
            scan: { _ in
                flag.set(false)
                return 5
            },
            cancelScan: {},
            hasMoreTracks: { true },
            scheduleNext: { midStopNotes.order() },
            complete: { midStopNotes.complete($0) }
        )
        await midStopWork.value
        XCTAssertEqual(midStopNotes.ordered, 0, "Batch disabled mid-run must not schedule the next batch")
        XCTAssertEqual(midStopNotes.completions, [true])

        // 4. Expiration after levelling is turned off must not reschedule either.
        let expDisabledNotes = Notes()
        let (expDisabledWork, expireDisabled) = MobileLoudnessBackgroundScanner.runBackgroundProcessingBatch(
            maxTracks: 150,
            isEnabled: { false },
            scan: { _ in 1 },
            cancelScan: {},
            hasMoreTracks: { true },
            scheduleNext: { expDisabledNotes.order() },
            complete: { expDisabledNotes.complete($0) }
        )
        expireDisabled()
        await expDisabledWork.value
        XCTAssertEqual(expDisabledNotes.ordered, 0, "Expired batch with levelling off must not reschedule")

        // 5. Re-enabling allows scheduling again.
        MobileLoudnessBackgroundScanner.isLoudnessLevelingEnabled = { true }
        MobileLoudnessBackgroundScanner.scheduleBackgroundProcessingIfNeeded()
        XCTAssertEqual(submissions.value, 1, "Re-enabled scheduleBackgroundProcessingIfNeeded must submit once")
    }

    /// Calling `cancelScheduledBackgroundProcessing()` invokes the configured cancel handler.
    func testCancelScheduledBackgroundProcessingInvokesCancelHandler() {
        let previousCancel = MobileLoudnessBackgroundScanner.cancelScheduledProcessing
        defer {
            MobileLoudnessBackgroundScanner.cancelScheduledProcessing = previousCancel
        }

        let cancellations = Counter()
        MobileLoudnessBackgroundScanner.cancelScheduledProcessing = {
            cancellations.increment()
        }

        MobileLoudnessBackgroundScanner.cancelScheduledBackgroundProcessing()
        XCTAssertEqual(cancellations.value, 1, "cancelScheduledBackgroundProcessing must invoke the cancel handler")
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
