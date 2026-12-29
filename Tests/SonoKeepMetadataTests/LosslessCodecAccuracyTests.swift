import Foundation
import SonoKeepCore
@testable import SonoKeepMetadata
import XCTest

/// WavPack and Monkey's Audio files the built-in decoders once refused or played wrongly.
///
/// The files are short test tones. The expected fingerprints come from output that is sample-for-sample
/// the same as the official WavPack decoder's, and that passes the checksum inside the Monkey's Audio file.
final class LosslessCodecAccuracyTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("LosslessCodecAccuracy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testLossyWavPackPlaysExactlyAsTheOfficialDecoderDoes() throws {
        try assertDecodes(Self.loud16, "loud16.wv", frames: 3_000, channels: 2, fingerprint: 0x37bc_f4f9_9dd9_d916)
        try assertDecodes(Self.loud24, "loud24.wv", frames: 2_000, channels: 2, fingerprint: 0xadac_b844_dbe4_ff3d)
    }

    func testFloatWavPackKeepsEveryBitIncludingTheOddOnes() throws {
        try assertDecodes(Self.oddFloats, "floats.wv", frames: 260, channels: 2, fingerprint: 0x79b9_0784_440a_d24e)
    }

    func testLoud24BitMonkeysAudioPlaysCleanly() throws {
        try assertDecodes(Self.monkeys24, "loud.ape", frames: 128, channels: 1, fingerprint: 0x8a3e_6cc3_fb44_9b25)
    }

    /// The table of places in the file has 32 bits and starts again at 0 every 4 GB. Such a file was called damaged. Most of
    /// this one is a hole that takes no space on the drive.
    func testMonkeysAudioAboveFourGigabytesPlaysToTheEnd() throws {
        let small = try XCTUnwrap(Data(base64Encoded: Self.monkeys24, options: .ignoreUnknownCharacters))
        func little<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let silent = 75, spacing = 60 * 1_024 * 1_024, blocks = 73_728
        let tableEnd = 76 + 4 * (silent + 1), sound = small[(small.startIndex + 124)...]
        let places = (0...silent).map { tableEnd + $0 * spacing }
        var head = Data(small.prefix(76))
        head.replaceSubrange(16..<24, with: little(UInt32(4 * (silent + 1))) + little(UInt32(0)))
        head.replaceSubrange(24..<32, with: little(UInt64(silent * spacing + sound.count)))
        head.replaceSubrange(64..<68, with: little(UInt32(silent + 1)))
        for place in places { head += little(UInt32(truncatingIfNeeded: place)) }
        let url = try write(head, "large.ape")
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        for place in places.dropLast() {
            try handle.seek(toOffset: UInt64(place))
            try handle.write(contentsOf: little(UInt32(0x8000_0000)) + little(UInt32(1)))
        }
        try handle.seek(toOffset: UInt64(places[silent]))
        try handle.write(contentsOf: sound)
        XCTAssertGreaterThan(places[silent], 1 << 32)

        func end(of url: URL, from frame: Int) throws -> [Float] {
            let reader = try NativeSandboxAudioReader(url: url)
            defer { reader.close() }
            XCTAssertEqual(reader.format.totalFrames, Int64(frame + 128))
            try reader.seek(toFrame: Int64(frame))
            var samples = [Float](repeating: 0, count: 200)
            let read = try samples.withUnsafeMutableBufferPointer { try reader.readFrames(into: $0.baseAddress!, maxFrames: 200) }
            return Array(samples.prefix(read))
        }
        let expected = try end(of: write(small, "small.ape"), from: 0)
        XCTAssertEqual(expected.count, 128)
        XCTAssertEqual(try end(of: url, from: silent * blocks), expected)
        XCTAssertEqual(try MetadataIO.readTrack(at: url).track.durationSeconds, Double(silent * blocks + 128) / 44_100, accuracy: 0.001)
    }

    /// Some programs put the tag of an MP3 in front. Such a song was missing in the library and did not play.
    func testATagInFrontOfMonkeysAudioOrWavPackIsPassedOver() throws {
        let picture = EmbeddedArtwork(mimeType: "image/jpeg", width: 1, height: 1, data: Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data(count: 200_000))
        var tags = Track(filePath: "", title: "In front", artists: ["Artist"])
        for (text, name, format, frames) in [(Self.monkeys24, "a.ape", AudioFormat.ape, 128), (Self.loud16, "a.wv", .wavpack, 3_000)] {
            let plain = try XCTUnwrap(Data(base64Encoded: text, options: .ignoreUnknownCharacters))
            for artworks in [[], [picture]] {
                let data = ID3TagCodec.buildID3v2(from: tags, artworks: artworks) + plain
                let url = try write(data, name)
                XCTAssertEqual(MetadataIO.detectMagicFormat(at: url), format)
                XCTAssertEqual(MetadataIO.detectMagicFormat(data: data), format)
                let (track, found) = try MetadataIO.readTrack(at: url)
                XCTAssertEqual(track.format, format)
                XCTAssertEqual(track.title, "In front")
                XCTAssertEqual(found.count, artworks.count)
                XCTAssertEqual(track.durationSeconds, try readTrack(text, "plain-\(name)").durationSeconds)
                XCTAssertEqual(try decode(url).frames, frames)
                // The file's own tag counts more, and writing it leaves the sound alone.
                tags.title = "Own"
                let edited = try MetadataIO.serializeUpdatedFile(originalData: data, fileExtension: url.pathExtension, track: tags, artworks: [])
                tags.title = "In front"
                let editedURL = try write(edited, "edited-\(name)")
                XCTAssertEqual(try MetadataIO.readTrack(at: editedURL).track.title, "Own")
                XCTAssertEqual(try decode(editedURL).fingerprint, try decode(url).fingerprint)
            }
        }
    }

    func testWavPackShowsItsRealSampleRateChannelsAndQuality() throws {
        let rate = try readTrack(Self.rate176, "rate.wv")
        XCTAssertEqual(rate.sampleRate, 176_400)
        XCTAssertEqual(rate.durationSeconds, 600.0 / 176_400, accuracy: 0.000_01)
        XCTAssertTrue(rate.isHiRes)
        XCTAssertTrue(rate.isLosslessSource)

        XCTAssertEqual(try readTrack(Self.surround, "six.wv").channels, 6)
        XCTAssertEqual(try readTrack(Self.oddFloats, "floats.wv").bitDepth, 32)

        let lossy = try readTrack(Self.loud16, "loud16.wv")
        XCTAssertFalse(lossy.isLosslessSource, "A lossy WavPack file must not count as lossless")
        XCTAssertNil(lossy.storedBitDepth)
        XCTAssertEqual(lossy.codecName, Track.lossyWavPackCodecName)
    }

    /// A half-finished download plays up to the cut, but it isn't called healthy and isn't converted.
    func testCutOffWavPackPlaysButIsReportedAndNotConverted() throws {
        let whole = try XCTUnwrap(Data(base64Encoded: Self.loud16, options: .ignoreUnknownCharacters))

        var cut = Data(whole.prefix(whole.count * 3 / 4))
        let cutURL = try write(cut, "cut.wv")
        XCTAssertEqual(try decode(cutURL).frames, 2_000, "The two complete blocks should play")

        // The same file, claiming to be ten times as long as what is there.
        cut = whole
        cut.replaceSubrange(12..<16, with: withUnsafeBytes(of: UInt32(30_000).littleEndian) { Data($0) })
        let halfURL = try write(cut, "half.wv")
        let track = try MetadataIO.readTrack(at: halfURL).track
        XCTAssertEqual(AudioIntegrityVerifier.verify(track: track).status, .warning)

        let output = folder.appendingPathComponent("copy.wav")
        let preset = ConversionPreset(id: "test.wav", name: "WAV", targetFormat: .wav)
        XCTAssertThrowsError(try FormatConverter.convertWithCoreAudio(sourceURL: halfURL, outputURL: output, preset: preset)) {
            XCTAssertTrue("\($0)".contains("cut off") || $0.localizedDescription.contains("cut off"), "\($0)")
        }
        // Copying only a part that is there still works.
        try FormatConverter.convertWithCoreAudio(sourceURL: halfURL, outputURL: output, preset: preset, trimEndSeconds: 0.3)
    }

    // MARK: - Helpers

    private func write(_ data: Data, _ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func write(_ base64: String, _ name: String) throws -> URL {
        try write(XCTUnwrap(Data(base64Encoded: base64, options: .ignoreUnknownCharacters)), name)
    }

    private func readTrack(_ base64: String, _ name: String) throws -> Track {
        try MetadataIO.readTrack(at: write(base64, name)).track
    }

    private func decode(_ url: URL) throws -> (frames: Int, channels: Int, fingerprint: UInt64) {
        let reader = try NativeSandboxAudioReader(url: url)
        defer { reader.close() }
        let channels = reader.format.channels
        var buffer = [Float](repeating: 0, count: 777 * channels)
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        var frames = 0
        while true {
            let read = try buffer.withUnsafeMutableBufferPointer {
                try reader.readFrames(into: $0.baseAddress!, maxFrames: 777)
            }
            if read == 0 { break }
            frames += read
            for sample in buffer.prefix(read * channels) {
                withUnsafeBytes(of: sample.bitPattern.littleEndian) { bytes in
                    for byte in bytes { hash = (hash ^ UInt64(byte)) &* 0x0100_0000_01b3 }
                }
            }
        }
        return (frames, channels, hash)
    }

    private func assertDecodes(
        _ base64: String, _ name: String, frames: Int, channels: Int, fingerprint: UInt64,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let result = try decode(write(base64, name))
        XCTAssertEqual(result.frames, frames, file: file, line: line)
        XCTAssertEqual(result.channels, channels, file: file, line: line)
        XCTAssertEqual(result.fingerprint, fingerprint, "The decoded sound changed", file: file, line: line)
    }

    // MARK: - Files

    static let loud16 = """
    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
    """

    static let loud24 = """
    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
    """

    static let oddFloats = """
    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
    """

    static let rate176 = """
    d3Zwa2ACAAAQBAAAWAIAAAAAAABYAgAAARi8VxZzZ9poAndhdgAhFlJJRkaECQAAV0FWRWZtdCAQAAAAAQACABCxAgBAxAoABAAQAGRhdGFgCQAAAgVX
    V1dGR0hKRlZJAwV38vYNaVoPIwRKBAK89yb3BQNDCbcKfwpnAhCxAgBlAggAAAAqAIrrAADf5j8mxVk/6drdocAyqzBPkQAAmeA0ASnJSE5zmhOVpCYn
    mS9DlQvG/hQNO3EH1VjzMJTcptUcOnA+p9p9VY9HiAGd3yIsu78omQDAQEpQvKQHwlNhAyHQQAYgPKUWw3JtBWEAKEoSvIQ0w5rmjAKJ0KRvQNWuYpxB
    FBLOM8LRXNtIA5IXcntx289kK5MVSLL4VcmihqQBQC5GYzlTu9WsXnLrGud4t8EYIGGCgSNTCDNGxJhSpUiUMWYD942R6fkb5Bnq+NcnBU80pv9J0t3n
    MHViGPxSTf8CgbSNIfRobblB81JgJwVkQKRfaYqrNKwpzVBQQ+jleHLIDQYw8cIJWjAF62XsAoqlndtIgng7jeVDjSQyX+0mR2EeY9vySZlKy7LicJeS
    kpsXmh4FE4W6V/gWSp6cUPMNIlkFKQrRmNaQZaYFgiKI2LQAkapkjLJp65ZvlfrBOxVtJyb7dflIbNMSWOfgn4jfk5V/Q+IviduTXjU7GAS8f0hK7muc
    GUlIsJTK7/j0IpbGKE0CTYjP43F9bo1hmlSLdN6j1fZm21gaAKovTb09uFYkhOZDUg2r7Uk6Vd7ZTIS5KREPzuQUqWzMiJQVPRMdRcnKXSCSWvVtUnrT
    /C8CPhx9lA==
    """

    static let surround = """
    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
    hAxLhPfA8P8vAtL7c48=
    """

    static let monkeys24 = """
    TUFDIJYPAAA0AAAAGAAAAAQAAAAsAAAAMAEAAAAAAAAAAAAAGak52l9bn2UySilT+JSCWugDAAAAIAEAgAAAAAEAAAAYAAEARKwAAHwAAABSSUZGpAEA
    AFdBVkVmbXQgEAAAAAEAAQBErAAAzAQCAAMAGABkYXRhgAEAAOcTrncAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgYV+AEBb
    aHrChL668kMMcp7Ns2FwyI09qdGPKDh1ySWfq+YbrOkecfvCsJxW1qI91BNHNh8OmRb9KgYq32p8e8vCienP1rVmSg9bXvnXTT5J4ujh4jGHbpHcyboi
    +JCquJdw5PJNFqMKGFtQYWIp1IPMWMr342bll3YNa/Q0m9XCdWKV10fKByPFHY3EMlwjoTj8vxwZ3oKUOV/g2j//obFyb9Ps25TQngUAoIlFWnJq2q9a
    FZeQ+UtLzXAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAA=
    """
}
