import XCTest
import SonoKeepAudio
import SonoKeepCore
@testable import SonoKeep

/// What an iPhone does and a simulator does not: leaving the app in the middle of something, songs that are still
/// in iCloud, calls.
final class MobileRealDeviceTests: XCTestCase {
    private var folder: URL!
    private var database: LibraryDatabase!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepRealDevice-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        database = try LibraryDatabase(inMemory: true)
    }

    override func tearDownWithError() throws {
        database?.closeSynchronously()
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    /// A short tone. Every `pitch` is another song.
    @discardableResult
    private func writeTone(_ name: String, pitch: Double, in directory: URL? = nil) throws -> URL {
        let url = (directory ?? folder).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let rate = 44_100
        var samples = Data()
        for frame in 0..<rate {
            let value = sin(2.0 * Double.pi * pitch * Double(frame) / Double(rate)) * 12_000.0
            withUnsafeBytes(of: Int16(value).littleEndian) { samples.append(contentsOf: $0) }
        }
        var file = Data()
        func text(_ value: String) { file.append(contentsOf: Array(value.utf8)) }
        func number<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) } }
        text("RIFF"); number(UInt32(36 + samples.count)); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(rate)); number(UInt32(rate * 2)); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(samples.count))
        file.append(samples)
        try file.write(to: url)
        return url
    }

    @MainActor
    private func comeBack() {
        MobileBackgroundWork.isInBackground = { false }
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    // MARK: - Leaving the app

    @MainActor
    func testLoudnessScanWaitsWhileTheAppIsInTheBackground() async throws {
        let normal = MobileBackgroundWork.isInBackground
        defer { MobileBackgroundWork.isInBackground = normal }
        let url = try writeTone("Quiet.wav", pitch: 440)
        let track = Track(filePath: url.path, format: .wav, durationSeconds: 1, title: "Quiet")
        try await database.upsertTrack(track)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "SonoKeep.loudness.\(UUID().uuidString)"))
        let controller = MobilePlaybackController(database: database, userDefaults: defaults, enableSystemIntegration: false)

        MobileBackgroundWork.isInBackground = { true }
        controller.startBackgroundLoudnessScan()
        try await Task.sleep(for: .milliseconds(700))
        let early = try await database.fetchTrack(id: track.id)
        XCTAssertNil(early?.replayGainTrackDb, "Nothing is measured while the app is not on screen")

        comeBack()
        for _ in 0..<100 {
            if try await database.fetchTrack(id: track.id)?.replayGainTrackDb != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let measured = try await database.fetchTrack(id: track.id)
        XCTAssertNotNil(measured?.replayGainTrackDb, "The scan goes on when the app is back")
    }
}
