import XCTest
import SonoKeepAudio
import SonoKeepCore

/// The scan of the iPhone and iPad app. Its code has nothing of iOS in it, so it is tested on the Mac.
final class LoudnessBackgroundScannerTests: XCTestCase {
    private var folder: URL!
    private var database: LibraryDatabase!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepLoudnessScan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        database = try LibraryDatabase(inMemory: true)
    }

    override func tearDownWithError() throws {
        database?.closeSynchronously()
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    private func header(rate: Int, bytes: Int) -> Data {
        var file = Data()
        func text(_ value: String) { file.append(contentsOf: Array(value.utf8)) }
        func number<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
        }
        text("RIFF"); number(UInt32(36 + bytes)); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(rate)); number(UInt32(rate * 2)); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(bytes))
        return file
    }

    private func addTone(_ name: String, pitch: Double) async throws {
        let rate = 44_100
        var samples = Data()
        for frame in 0..<rate {
            let angle = 2.0 * Double.pi * pitch * Double(frame) / Double(rate)
            withUnsafeBytes(of: Int16(sin(angle) * 12_000.0).littleEndian) { samples.append(contentsOf: $0) }
        }
        let url = folder.appendingPathComponent(name + ".wav")
        try (header(rate: rate, bytes: samples.count) + samples).write(to: url)
        try await database.upsertTrack(Track(filePath: url.path, format: .wav, durationSeconds: 1, title: name))
    }

    /// Stopping and starting quickly: the first scan ends a moment later and must not make the second one look finished.
    func testAReplacedScanStillFinishes() async throws {
        for index in 0..<6 { try await addTone("Song \(index)", pitch: 300 + Double(index) * 40) }
        let scanner = MobileLoudnessBackgroundScanner(database: database)
        for _ in 0..<5 {
            await scanner.startScanningIfNeeded()
            await scanner.cancel()
        }
        await scanner.startScanningIfNeeded()
        while await scanner.isCurrentlyScanning() { try await Task.sleep(for: .milliseconds(20)) }
        let missing = try await database.fetchTracksMissingReplayGain(limit: nil)
        XCTAssertEqual(missing.map(\.title), [])
    }

    /// iOS gives the overnight task seconds to end. A long recording must not hold it until its last minute.
    func testAStoppedScanLeavesALongRecordingAtOnce() async throws {
        let rate = 8_000, hours = 12, bytes = rate * 2 * 3_600 * hours
        let url = folder.appendingPathComponent("Night.wav")
        try header(rate: rate, bytes: bytes).write(to: url)
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(44 + bytes)) // Silence that takes no space.
        try file.close()
        try await database.upsertTrack(
            Track(filePath: url.path, format: .wav, durationSeconds: Double(hours) * 3_600, title: "Night")
        )
        let scanner = MobileLoudnessBackgroundScanner(database: database)
        let scan = Task { await scanner.scanMissingTracks() }
        try await Task.sleep(for: .milliseconds(200))
        let stopped = ContinuousClock.now
        scan.cancel()
        let measured = await scan.value
        XCTAssertEqual(measured, 0)
        XCTAssertLessThan(ContinuousClock.now - stopped, .seconds(1))
    }

    /// The scan read a song and saved it a moment later. What was played in between was not counted.
    func testPlaysDuringTheScanAreKept() async throws {
        for index in 0..<12 { try await addTone("Song \(index)", pitch: 300 + Double(index) * 40) }
        let ids = try await database.fetchAllTracks().map(\.id)
        let scanner = MobileLoudnessBackgroundScanner(database: database)
        await scanner.startScanningIfNeeded()
        var played: [UUID: Int] = [:]
        while await scanner.isCurrentlyScanning() {
            for id in ids {
                try await database.recordPlay(trackID: id, durationPlayed: 1)
                played[id, default: 0] += 1
            }
        }
        var counted: [UUID: Int] = [:]
        for song in try await database.fetchAllTracks() { counted[song.id] = song.playCount }
        XCTAssertEqual(counted.filter { $0.value > 0 }, played)
        let missing = try await database.fetchTracksMissingReplayGain(limit: nil)
        XCTAssertEqual(missing.map(\.title), [])
    }
}
