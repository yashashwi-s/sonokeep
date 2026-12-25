import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

final class MobileFirstSoundTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("FirstSound-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    /// Silence that a decoder accepts, long enough not to end during a test.
    private func writeSong(_ title: String, rate: Int = 48_000, seconds: Int = 40) throws -> Track {
        let url = folder.appendingPathComponent("\(title).wav")
        let byteCount = rate * 2 * seconds
        var file = Data()
        func text(_ value: String) { file.append(contentsOf: Array(value.utf8)) }
        func number<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
        }
        text("RIFF"); number(UInt32(36 + byteCount)); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(rate)); number(UInt32(rate * 2)); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(byteCount))
        file.append(Data(count: byteCount))
        try file.write(to: url)
        return Track(filePath: url.path, format: .wav, sampleRate: rate, bitDepth: 16, channels: 1,
                     durationSeconds: Double(seconds), isLossless: true, title: title, artists: ["Artist"], album: "Album")
    }

    /// The first song began without the room correction and jumped back by its delay when that set in.
    @MainActor
    func testASongBeginsWithTheRoomCorrection() async throws {
        let engine = MobileAudioEngine(enableAudioSession: false)
        defer { engine.stop() }
        var response = [Float](repeating: 0, count: 32_768)
        response[16_384] = 1
        engine.convolutionEngine.updateSettings(
            ConvolutionSettings(isEnabled: true, impulseFilePath: "memory://impulse.wav", autoNormalizeGain: false)
        )
        _ = try engine.convolutionEngine.loadRawImpulse(left: response, sampleRate: engine.configuredSampleRateHz)
        try await engine.play(track: try writeSong("One"), startPaused: true)
        XCTAssertTrue(engine.convolutionEngine.isAudioThreadActive)
        var left = [Float](repeating: 0.5, count: 512)
        var right = left
        engine.convolutionEngine.processStereo(left: &left, right: &right, frameCount: 512)
        XCTAssertEqual(left.map(abs).max() ?? 1, 0, accuracy: 1e-4, "The plain sound must not be heard first")
    }
}
