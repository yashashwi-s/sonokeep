import AVFoundation
import SonoKeepCore
@testable import SonoKeepAudio
import XCTest

/// The formats people really own, decoded on the Mac and inside the iPhone app: every sample, and exact jumps.
final class SongFormatDecodingTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("decoder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    func testLosslessFormatsDecodeEverySampleAndJumpExactly() throws {
        for (format, name) in [(kAudioFormatFLAC, "flac"), (kAudioFormatAppleLossless, "m4a")] {
            for (rate, bits) in [(44_100.0, 16), (48_000, 24), (96_000, 24), (192_000, 24)] {
                let label = "\(name) \(Int(rate))/\(bits)"
                let frames = Int(rate * 1.5) + 68
                let song = samples(rate: rate, frames: frames, bits: bits)
                let url = folder.appendingPathComponent("\(Int(rate))-\(bits).\(name)")
                try write(song, to: url, format: format, rate: rate, bits: bits)
                let decoder = try ExtAudioFileDecoder(url: url)
                defer { decoder.close() }
                XCTAssertEqual(decoder.format.sampleRate, rate, label)
                XCTAssertEqual(decoder.format.bitDepth, bits, label)
                XCTAssertEqual(try worst(read(decoder, frames: frames + 100), song[...]), 0, accuracy: 1e-6, label)
                for target in [frames / 2, 1, frames - 500, 0] {
                    try decoder.seek(toFrame: Int64(target))
                    let part = try read(decoder, frames: 400)
                    XCTAssertEqual(worst(part, song[(2 * target)..<(2 * target + part.count)]), 0, accuracy: 1e-6, "\(label) after a jump to \(target)")
                }
            }
        }
    }

    func testAACDecodesToTheRightLengthAndLoudness() throws {
        let rate = 44_100.0, frames = 88_200
        let song = samples(rate: rate, frames: frames, bits: 16)
        let url = folder.appendingPathComponent("song.m4a")
        try write(song, to: url, format: kAudioFormatMPEG4AAC, rate: rate, bits: 0)
        let decoder = try ExtAudioFileDecoder(url: url)
        defer { decoder.close() }
        let decoded = try read(decoder, frames: frames + 5000)
        XCTAssertEqual(Double(decoded.count / 2), Double(frames), accuracy: 2200)
        func level(_ values: ArraySlice<Float>) -> Double { (values.reduce(0) { $0 + Double($1 * $1) } / Double(values.count)).squareRoot() }
        XCTAssertEqual(level(decoded[20_000..<120_000]), level(song[20_000..<120_000]), accuracy: 0.01)
    }

    // MARK: - Helpers

    private func samples(rate: Double, frames: Int, bits: Int) -> [Float] {
        let steps = Double(1 << (bits - 1))
        return (0..<frames).flatMap { frame -> [Float] in
            let time = Double(frame) / rate
            return [440.0, 659.3].map { Float((sin(2 * .pi * $0 * time) * 0.45 * steps).rounded() / steps) }
        }
    }

    private func write(_ song: [Float], to url: URL, format: AudioFormatID, rate: Double, bits: Int) throws {
        var settings: [String: Any] = [AVFormatIDKey: format, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2]
        if bits > 0 { settings[AVEncoderBitDepthHintKey] = bits } else { settings[AVEncoderBitRateKey] = 256_000 }
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: bits == 16 ? .pcmFormatInt16 : .pcmFormatFloat32, interleaved: true)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(song.count / 2)))
        buffer.frameLength = buffer.frameCapacity
        if let whole = buffer.int16ChannelData?[0] {
            for (index, value) in song.enumerated() { whole[index] = Int16(value * 32_768) }
        } else {
            song.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: song.count) }
        }
        try file.write(from: buffer)
    }

    private func read(_ decoder: ExtAudioFileDecoder, frames: Int) throws -> [Float] {
        var result: [Float] = []
        var buffer = [Float](repeating: 0, count: 2 * 4096)
        while result.count < 2 * frames {
            let got = try buffer.withUnsafeMutableBufferPointer { try decoder.readFrames(into: $0.baseAddress!, maxFrames: min(4096, frames - result.count / 2)) }
            if got == 0 { break }
            result += buffer[0..<2 * got]
        }
        return result
    }

    private func worst(_ a: [Float], _ b: ArraySlice<Float>) -> Float {
        guard a.count == b.count else { return .infinity }
        return zip(a, b).reduce(0) { max($0, abs($1.0 - $1.1)) }
    }
}
