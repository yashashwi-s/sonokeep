import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// One damaged place in an Ogg Vorbis or Opus file. It was played as a burst of noise up to thirty times as loud as the song,
/// could end the song there without a word, or made up a length of thousands of years.
final class DamagedOggPagesTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws { folder = try TestAudioFixtures.makeTempDirectory(prefix: "DamagedOgg") }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func write(_ data: Data, _ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func play(_ reader: NativeSandboxAudioReader, from frame: Int64? = nil) throws -> [Float] {
        if let frame { try reader.seek(toFrame: frame) }
        let channels = reader.format.channels
        var sound: [Float] = [], block = [Float](repeating: 0, count: 1_000 * channels)
        while true {
            let frames = try block.withUnsafeMutableBufferPointer { try reader.readFrames(into: $0.baseAddress!, maxFrames: 1_000) }
            if frames == 0 { return sound }
            sound += block.prefix(frames * channels)
        }
    }

    private func songs() throws -> [(kind: String, data: Data, pages: [Range<Int>], sound: [Float])] {
        try [("ogg", SongFileBytesTests.vorbisSecond), ("opus", UnusualOggTests.opusTone)].map { kind, text in
            let data = try XCTUnwrap(Data(base64Encoded: text, options: .ignoreUnknownCharacters))
            var pages: [Range<Int>] = []
            for page in try OggOpusCodec.parsePages(from: data) {
                let start = pages.last?.upperBound ?? 0
                pages.append(start..<(start + 27 + page.segmentTable.count + page.payload.count))
            }
            let reader = try NativeSandboxAudioReader(url: write(data, "whole.\(kind)"))
            defer { reader.close() }
            let sound = try play(reader)
            XCTAssertEqual(reader.damagedPlaces, 0)
            return (kind, data, pages, sound)
        }
    }

    func testADamagedPlaceIsSilentAndTheRestOfTheSongStaysInItsPlace() throws {
        for (kind, whole, pages, sound) in try songs() {
            let loudest = sound.map(abs).max() ?? 0
            for index in pages.indices.dropFirst(3).dropLast(1) {
                let page = pages[index]
                for (name, damage) in [
                    ("sound", { $0[page.lowerBound + 60] ^= 0x10 }), ("size", { $0[page.lowerBound + 27] ^= 0x80 }),
                    ("begin", { $0[page.lowerBound] ^= 0x01 }), ("time", { $0[page.lowerBound + 12] ^= 0x40 }),
                    ("first page", { $0[page.lowerBound + 5] ^= 0x02 }), ("cut out", { $0.removeSubrange(page) })
                ] as [(String, (inout Data) -> Void)] {
                    var data = whole
                    damage(&data)
                    let label = "\(kind) page \(index) \(name)"
                    let url = try write(data, "damaged.\(kind)")
                    let reader = try NativeSandboxAudioReader(url: url)
                    defer { reader.close() }
                    XCTAssertEqual(Int(reader.format.totalFrames) * reader.format.channels, sound.count, label)
                    let damaged = try play(reader)
                    XCTAssertEqual(damaged.count, sound.count, label)
                    XCTAssertEqual(reader.damagedPlaces, 1, label)
                    // An Opus decoder that starts in the middle of this tone is a little too loud at first, also after a jump.
                    XCTAssertLessThanOrEqual(damaged.map(abs).max() ?? 0, loudest * (kind == "opus" ? 1.5 : 1.05), label)
                    // The last fifth is the same, but for a little that the decoder still remembers.
                    if index < pages.count / 2 {
                        let late = sound.count * 4 / 5
                        let off = zip(damaged[late...], sound[late...]).reduce(Float(0)) { max($0, abs($1.0 - $1.1)) }
                        XCTAssertLessThan(off, 0.005, label)
                    }
                    let frame = damaged.count / reader.format.channels * 9 / 10
                    let part = try play(reader, from: Int64(frame))
                    XCTAssertEqual(part.count, damaged.count - frame * reader.format.channels, label)
                    let off = zip(part, damaged.suffix(part.count)).reduce(Float(0)) { max($0, abs($1.0 - $1.1)) }
                    XCTAssertLessThan(off, 0.005, "\(label), after a jump")
                }
            }
        }
    }

    /// One bad place in the file, or a tag of another kind behind it, and the song was missing in the library.
    func testASongWithABadPlaceOrAnotherTagBehindItIsStillShown() throws {
        for (kind, whole, pages, sound) in try songs() {
            let length = Double(sound.count) / (kind == "opus" ? 48_000 : 8_000)
            let page = pages[pages.count / 2]
            for (name, isDamaged, damage) in [
                ("begin", true, { $0[page.lowerBound] ^= 0x01 }), ("version", true, { $0[page.lowerBound + 4] = 9 }),
                ("size", true, { $0[page.lowerBound + 27] ^= 0x80 }),
                ("zeros", true, { $0.replaceSubrange(page.lowerBound..<(page.lowerBound + 50), with: Data(count: 50)) }),
                ("ID3v1", false, { $0 += Data("TAG".utf8) + Data(count: 125) }), ("short rest", false, { $0 += Data(count: 5) })
            ] as [(String, Bool, (inout Data) -> Void)] {
                var data = whole
                damage(&data)
                let url = try write(data, "shown.\(kind)")
                let track = try MetadataIO.readTrack(at: url).track
                XCTAssertEqual(track.durationSeconds, length, accuracy: 0.001, "\(kind) \(name)")
                XCTAssertEqual(track.isCorrupt, isDamaged, "\(kind) \(name)")
                // Nothing is written into such a file, and the edit of the other chosen songs goes on.
                XCTAssertThrowsError(try OggOpusCodec.writeOggOrOpus(originalData: data, track: track, artworks: []), name) { error in
                    guard case SonoKeepError.unsupportedFormat = error else { return XCTFail("\(kind) \(name) \(error)") }
                }
            }
        }
    }

    /// Music next to a video or another stream in one Ogg file plays, so it belongs into the library too.
    func testMusicBehindAnotherStreamIsFound() throws {
        for (kind, whole, _, sound) in try songs() {
            var pages = try OggOpusCodec.parsePages(from: whole)
            var other = pages[0]
            other.serialNumber = 99
            other.payload = Data("fishead\0".utf8) + Data(count: 56)
            other.segmentTable = [64]
            pages.insert(other, at: 0)
            let url = try write(Data(pages.map { $0.serializeWithValidCRC() }.joined()), "both.\(kind)")
            let track = try MetadataIO.readTrack(at: url).track
            XCTAssertEqual(track.format, kind == "ogg" ? .ogg : .opus)
            XCTAssertEqual(track.durationSeconds, Double(sound.count) / (kind == "opus" ? 48_000 : 8_000), accuracy: 0.001, kind)
        }
    }

    /// Damage in the tags alone, and the song with all its sound was missing in the library.
    func testASongWithDamagedTagsIsStillShown() throws {
        func little(_ value: Int, _ bytes: Int = 4) -> Data { Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
        let title = Data("TITLE=Name".utf8)
        func all(_ parts: Data...) -> Data { parts.reduce(Data(), +) }
        func comment(vendor: Int, count: Int) -> Data { all(little(vendor), little(count), little(title.count), title) }
        let comments: [(Data, String, Bool)] = [
            (comment(vendor: 0, count: 1), "Name", false),
            (comment(vendor: 0, count: 3), "Name", false), // names more than it holds
            (comment(vendor: 0x7FFF_FFFF, count: 1), "", true),
            (comment(vendor: 0, count: -1), "", true),
            (Data(), "", true)
        ]
        // 4,096 samples a block, 44.1 kHz, two channels, 16 bits, one second.
        let streamInfo = all(Data([0x10, 0, 0x10, 0]), Data(count: 6), Data([0x0A, 0xC4, 0x42, 0xF0, 0, 0, 0xAC, 0x44]), Data(count: 16))
        for (index, (comment, name, isDamaged)) in comments.enumerated() {
            let commentHead = Data([0x84, 0, 0, UInt8(comment.count)])
            let flac = all(Data("fLaC".utf8), Data([0, 0, 0, 34]), streamInfo, commentHead, comment, Data([0xFF, 0xF8]), Data(count: 50))
            var files = [("flac", flac)]
            for (kind, whole, _, _) in try songs() {
                var pages = try OggOpusCodec.parsePages(from: whole)
                guard kind == "opus" else { continue }
                pages[1].payload = Data("OpusTags".utf8) + comment
                pages[1].segmentTable = [UInt8(pages[1].payload.count)]
                files.append((kind, Data(pages.map { $0.serializeWithValidCRC() }.joined())))
            }
            for (kind, data) in files {
                let track = try MetadataIO.readTrack(at: write(data, "tags.\(kind)")).track
                XCTAssertEqual(track.title, name, "\(kind) \(index)")
                XCTAssertEqual(track.isCorrupt, isDamaged, "\(kind) \(index)")
                XCTAssertEqual(track.durationSeconds, kind == "flac" ? 1 : 3, accuracy: 0.001, "\(kind) \(index)")
            }
        }
    }

    func testADamagedTimeOnTheLastPageDoesNotChangeTheLengthMuch() throws {
        for (kind, whole, pages, sound) in try songs() {
            var data = whole
            data[pages[pages.count - 1].lowerBound + 11] ^= 0x40
            let url = try write(data, "damaged.\(kind)")
            let track = try MetadataIO.readTrack(at: url).track
            let reader = try NativeSandboxAudioReader(url: url)
            defer { reader.close() }
            let length = Double(sound.count / reader.format.channels) / reader.format.sampleRate
            XCTAssertLessThanOrEqual(track.durationSeconds, length, kind)
            XCTAssertGreaterThan(track.durationSeconds, length * 0.6, kind)
            XCTAssertEqual(track.durationSeconds, reader.format.durationSeconds, accuracy: 0.001, kind)
        }
    }
}
