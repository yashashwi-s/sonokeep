@testable import SonoKeepAudio
import SonoKeepCore
@testable import SonoKeepMetadata
import XCTest

/// Cases found by measuring the app against a reference written from ITU-R BS.1770-5 and EBU Tech 3341/3342 alone.
final class LoudnessReferenceTests: XCTestCase {
    /// A tone at a quarter of the sample rate rises 3 dB above its samples. Only the last eight samples of this song carry it.
    func testAPeakInTheLastSamplesOfASongIsSeen() {
        var song = [Float](repeating: 0, count: 44_100)
        for (index, sign) in [1, 1, -1, -1, 1, 1, -1, -1].enumerated() { song[44_092 + index] = Float(sign) * 0.9 }
        let scanned = ReplayGainScanner.analyzePCM(samples: [song, song], sampleRate: 44_100)
        XCTAssertGreaterThan(20 * log10(scanned.truePeak), 2)
        let print = MasterFingerprintAnalyzer.analyzePCM(interleaved: song, sampleRate: 44_100, channels: 1)
        XCTAssertGreaterThan(print.truePeakDBTP, 2)
    }

    /// WavPack keeps the order of WAVE files, where the speakers behind come before the sides. In a 6.1 file the left side was
    /// heard from the right, and the sound from behind only from the left.
    func testWavPackSurroundComesInTheOrderOfTheApp() throws {
        // Made with ffmpeg 7: channel n of the file holds the whole number 1000 n.
        let files = [
            (7, [1, 2, 3, 4, 6, 7, 5], "d3Zwa5QAAAAQBAAAEAAAAAAAAAAQAAAAMQmgBE+UXP9NAwcPBwAAAAIBV1YDAgQEBAQEBAn4CfiMCIwIBQZSB5IHfghSB5IHfggJAgADAACKJAAA//9u/P/3Hv//yv9/L+r/b/7/u8H/t///7fN/7f+/1H/+/1/5z/z/jL/9/6Y/9z/eH/hf82H/dN/zr/U1/wAf8Js5/M/k8l8Vd3Zwa4AAAAAQBAAAAAAAAAAAAAAQAAAAIQGkBM8YIWgCAVdWAwIICAgIBAQJ+An4jAiMCAUGkgiXCVkLkgiXCfYLCQIAAwAAih4AAP+f5L+zv7a/oL+1v52/pj+A79737ev22fmAfUi+D9+E4+/Y+QaunlPv+jt2n4Kzc+icnoPn+t09H8D6AXd2cGt+AAAAEAQAAAAAAAAAAAAAEAAAACEBqARPneXQAgFXVgMCDAwMDAQEjQmNCfcJ9wkFBqAJagvnDKAJagszDQkCAAMAAIodAAB/f/4EfCw+JF+Qr8v98zn4GNxyR96hd+kdfOfe4XPxXT9H30fg6jntjr775uadOBfvyLt2N96h2zgAd3Zwa4YAAAAQBAAAAAAAAAAAAAAQAAAABRGoBJ8E918CAVdWAwEQEAQCSgpKCgUDAAAAAAAACQIAAwAAiicAAP7//V+K/v/93wz+//3fS/7//V9F/v/9LxD///7Xp/9//9vT/7//PvP/77/O/P/7L0b///695//fv+H9//s3lP9//0b3/+9vP////tgCAA=="),
            (8, [1, 2, 3, 4, 7, 8, 5, 6], "d3Zwa5QAAAAQBAAAEAAAAAAAAAAQAAAAMQmgBE+UXP9NAwg/BgAAAAIBV1YDAgQEBAQEBAn4CfiMCIwIBQZSB5IHfghSB5IHfggJAgADAACKJAAA//9u/P/3Hv//yv9/L+r/b/7/u8H/t///7fN/7f+/1H/+/1/5z/z/jL/9/6Y/9z/eH/hf82H/dN/zr/U1/wAf8Js5/M/k8l8Vd3Zwa4AAAAAQBAAAAAAAAAAAAAAQAAAAIQGkBM8YIWgCAVdWAwIICAgIBAQJ+An4jAiMCAUGkgiXCVkLkgiXCfYLCQIAAwAAih4AAP+f5L+zv7a/oL+1v52/pj+A79737ev22fmAfUi+D9+E4+/Y+QaunlPv+jt2n4Kzc+icnoPn+t09H8D6AXd2cGt+AAAAEAQAAAAAAAAAAAAAEAAAACEBqARPneXQAgFXVgMCDAwMDAQEjQmNCfcJ9wkFBqAJagvnDKAJagszDQkCAAMAAIodAAB/f/4EfCw+JF+Qr8v98zn4GNxyR96hd+kdfOfe4XPxXT9H30fg6jntjr775uadOBfvyLt2N96h2zgAd3Zwa3oAAAAQBAAAAAAAAAAAAAAQAAAAIRGoBM8hqjkCAVdWAwIQEBAQBARKCkoKjQqNCgUGoAotDZ8MoAotDTkNCQIAAwAAihsAAP/t+N65NHfNZ+ubcXxunZt35l2a++66nDXn7HLdyy06gHPVeY5T7Sl/ze8C0k/k63+t7xTIDw=="),
        ]
        for (channels, expected, base64) in files {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wv")
            try XCTUnwrap(Data(base64Encoded: base64)).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            let reader = try NativeSandboxAudioReader(url: url)
            defer { reader.close() }
            XCTAssertEqual(reader.format.channels, channels)
            var samples = [Float](repeating: 0, count: 16 * channels)
            XCTAssertEqual(try samples.withUnsafeMutableBufferPointer { try reader.readFrames(into: $0.baseAddress!, maxFrames: 16) }, 16)
            XCTAssertEqual(samples.suffix(channels).map { Int(($0 * 32.768).rounded()) }, expected)
        }
    }

    func testSurroundOrderOfWaveFiles() {
        XCTAssertNil(SurroundChannelOrder.toStandard(waveSpeakers: 0x3F, channels: 6))
        XCTAssertNil(SurroundChannelOrder.toStandard(waveSpeakers: 0x60F, channels: 6))
        XCTAssertNil(SurroundChannelOrder.toStandard(waveSpeakers: 0x13F, channels: 7), "Already in order")
        XCTAssertNil(SurroundChannelOrder.toStandard(waveSpeakers: 0xFF, channels: 8), "Five speakers in front")
        // What a converter writes into a new file is the order of the old one again.
        for (speakers, channels) in [(UInt32(0x70F), 7), (0x63F, 8), (0, 7), (0, 8)] {
            let order = SurroundChannelOrder.toStandard(waveSpeakers: speakers, channels: channels)
            XCTAssertNotNil(order)
            XCTAssertNil(SurroundChannelOrder.combined(order, then: SurroundChannelOrder.toWave(channels: channels)))
        }
    }
}
