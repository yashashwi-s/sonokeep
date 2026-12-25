import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Ogg Vorbis and Opus files that are cut off, begin late or hold several songs in a row, as recordings of the radio do.
/// The length in the library, the length for the player and the sound that comes out have to agree.
final class UnusualOggTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws { folder = try TestAudioFixtures.makeTempDirectory(prefix: "UnusualOgg") }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func song(_ kind: String) throws -> Data {
        try XCTUnwrap(Data(base64Encoded: kind == "ogg" ? SongFileBytesTests.vorbisSecond : Self.opusTone, options: .ignoreUnknownCharacters))
    }

    private func write(_ data: Data, _ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    /// All the sound from `frame` on.
    private func play(_ reader: NativeSandboxAudioReader, from frame: Int64? = nil, atMost limit: Int = .max) throws -> [Float] {
        if let frame { try reader.seek(toFrame: frame) }
        let channels = max(1, reader.format.channels)
        var sound: [Float] = [], block = [Float](repeating: 0, count: 1_000 * channels)
        while sound.count < limit * channels {
            let frames = try block.withUnsafeMutableBufferPointer { try reader.readFrames(into: $0.baseAddress!, maxFrames: min(1_000, limit - sound.count / channels)) }
            if frames == 0 { break }
            sound += block.prefix(frames * channels)
        }
        return sound
    }

    /// An unfinished download gave an error in place of a song.
    func testACutFileIsASongThatIsMarkedAsDamaged() throws {
        for kind in ["ogg", "opus"] {
            let whole = try song(kind)
            let url = try write(whole, "whole.\(kind)")
            let length = try MetadataIO.readTrack(at: url).track.durationSeconds
            XCTAssertFalse(try MetadataIO.readTrack(at: url).track.isCorrupt, kind)
            var last = 0.0
            for cut in stride(from: 100, to: whole.count, by: 97) {
                let data = whole.prefix(cut), label = "\(kind) \(cut)"
                try data.write(to: url)
                let track = try MetadataIO.readTrack(at: url).track
                XCTAssertGreaterThanOrEqual(track.durationSeconds, last, label)
                XCTAssertLessThan(track.durationSeconds, length, label)
                last = track.durationSeconds
                if !track.isCorrupt {
                    // Between two pages nothing shows that something is missing.
                    XCTAssertNoThrow(try OggOpusCodec.parsePages(from: Data(data)), label)
                    continue
                }
                XCTAssertNotNil(track.corruptionReason, label)
                if track.durationSeconds > 0 {
                    let reader = try NativeSandboxAudioReader(url: url)
                    XCTAssertEqual(reader.format.durationSeconds, track.durationSeconds, accuracy: 0.000_001, label)
                    reader.close()
                }
                var edited = track
                edited.title = "New"
                let writer = SafeTagWriter(snapshotDirectory: folder.appendingPathComponent("undo"))
                XCTAssertThrowsError(try writer.writeDiff(base: track, updated: edited, policy: .canWriteTags, operationName: "Edit"), label) { error in
                    guard case SonoKeepError.unsupportedFormat = error else { return XCTFail("\(label) \(error)") }
                }
                XCTAssertEqual(try Data(contentsOf: url), Data(data), label)
            }
            XCTAssertGreaterThan(last, length / 2, kind)
        }
    }

    /// A jump by one sample too many differs by 0.02 in this tone. A little is left of what the decoder did not hear.
    private func difference(_ one: [Float], _ other: some Collection<Float>) -> Float {
        one.count == other.count ? zip(one, other).reduce(0) { max($0, abs($1.0 - $1.1)) } : .infinity
    }

    /// The pages of a song with another clock and another number of the stream.
    private func changed(_ song: Data, late: UInt64 = 0, serial: UInt32? = nil, firstPage: (inout Data) -> Void = { _ in }) throws -> Data {
        var data = Data()
        for (index, page) in try OggOpusCodec.parsePages(from: song).enumerated() {
            var page = page
            if index > 1 { page.granulePosition += late }
            if index == 0 { firstPage(&page.payload) }
            if let serial { page.serialNumber = serial }
            data += page.serializeWithValidCRC()
        }
        return data
    }

    /// The recording of a radio stream goes on with the clock of the station: 15 seconds were read as 20, and jumps missed.
    func testAnOpusFileThatBeginsLateHasItsRealLengthAndPlaysTheSame() throws {
        let song = try song("opus")
        let normal = try NativeSandboxAudioReader(url: write(song, "normal.opus"))
        XCTAssertEqual(normal.format.totalFrames, 144_000)
        let sound = try play(normal)
        XCTAssertEqual(sound.count, 144_000)
        for late: UInt64 in [312, 240_000, 1 << 33] {
            let url = try write(try changed(song, late: late), "late.opus")
            XCTAssertEqual(try MetadataIO.readTrack(at: url).track.durationSeconds, 3, accuracy: 0.000_001, "\(late)")
            let reader = try NativeSandboxAudioReader(url: url)
            XCTAssertEqual(reader.format.totalFrames, 144_000, "\(late)")
            XCTAssertLessThan(difference(try play(reader), sound), 0.0005, "\(late)")
            for frame: Int64 in [1, 5_000, 50_000, 71_234, 100_000, 143_990] {
                XCTAssertLessThan(difference(try play(reader, from: frame), sound.suffix(from: Int(frame))), 0.005, "\(late), jump to \(frame)")
            }
            reader.close()
        }
        normal.close()
    }

    /// Several songs in one file: only the first one counted, and for Vorbis only that one was played.
    func testAllSongsOfAChainedFileCountAndPlay() throws {
        for kind in ["ogg", "opus"] {
            let song = try song(kind)
            let channels = kind == "ogg" ? 11 : 9
            let other = try changed(song, serial: 77) { $0[$0.startIndex + channels] = 2 }
            let single = try NativeSandboxAudioReader(url: write(song, "single.\(kind)"))
            let sound = try play(single), rate = single.format.sampleRate
            XCTAssertEqual(Int64(sound.count), single.format.totalFrames)
            single.close()

            let same = [song, song, song], own = try [song, changed(song, serial: 5), changed(song, late: 90_000, serial: 6)]
            let mixed = try [song, other, changed(song, serial: 5), other]
            for (name, songs, count) in [("same", same, 3), ("own", own, 3), ("mixed", mixed, 2), ("cut", own + [Data(song.prefix(100))], 3)] {
                let url = try write(Data(songs.joined()), "chained.\(kind)"), label = "\(kind) \(name)"
                let all = Array(repeating: sound, count: count).flatMap { $0 }
                let track = try MetadataIO.readTrack(at: url).track
                XCTAssertEqual(track.durationSeconds, Double(all.count) / rate, accuracy: 0.000_001, label)
                XCTAssertEqual(track.isCorrupt, name == "cut", label)
                let reader = try NativeSandboxAudioReader(url: url)
                XCTAssertEqual(reader.format.totalFrames, Int64(all.count), label)
                XCTAssertLessThan(difference(try play(reader), all), 0.0005, label)
                for place in [2.5, 0, 0.999, 1, 1.001, 0.3, 1.7, Double(count) - 0.001] {
                    let frame = min(all.count - 1, Int(place * Double(sound.count)))
                    let part = try play(reader, from: Int64(frame), atMost: 9_000)
                    XCTAssertLessThan(difference(part, all[frame...].prefix(9_000)), 0.005, "\(label), jump to \(frame)")
                }
                XCTAssertTrue(try play(reader, from: Int64(all.count)).isEmpty, label)
                reader.close()
            }
        }
    }

    /// Three seconds of a rising tone, one channel, in pages of 0.2 seconds.
    private static let opusTone = """
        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
        """
}
