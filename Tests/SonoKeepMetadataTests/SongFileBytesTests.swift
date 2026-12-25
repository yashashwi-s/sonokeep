import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// A scan loads only the tags of a song. Whatever is in the file, that must give the same song as reading all of it.
///
/// `SONOKEEP_TAG_BYTES_ROUNDS` runs more rounds, `SONOKEEP_TAG_BYTES_START` starts from another one.
final class SongFileBytesTests: XCTestCase {
    private typealias Random = RandomTagTests.Random
    private var folder: URL!

    override func setUpWithError() throws { folder = try TestAudioFixtures.makeTempDirectory(prefix: "SongFileBytes") }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func big(_ value: Int, _ bytes: Int = 4) -> Data { Data((0..<bytes).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }) }
    private func little(_ value: Int, _ bytes: Int = 4) -> Data { Data(big(value, bytes).reversed()) }

    /// Never all zero, so that a reader which looks at the sound finds something.
    private func sound(_ random: inout Random) -> Data {
        let pattern = random.bytes(1 + random.below(3_000))
        var data = Data()
        for _ in 0..<(1 + (200_000 + random.below(500_000)) / pattern.count) { data.append(pattern) }
        return data
    }

    private func mp3Sound() -> Data {
        var frame = Data([0xFF, 0xFB, 0x90, 0x44])
        frame.append(Data(repeating: 0x55, count: 413))
        return (0..<1_400).reduce(into: Data()) { data, _ in data.append(frame) }
    }

    private func atom(_ name: String, _ payload: Data) -> Data { big(payload.count + 8) + Data(name.utf8) + payload }

    private func makeSong(_ kind: String, random: inout Random) throws -> Data {
        let noise = sound(&random)
        switch kind {
        case "flac":
            var info = big(0x1000_1000) + Data(count: 6)
            info.append(big(44_100 << 44 | 1 << 41 | 15 << 36 | 441_000, 8))
            info.append(Data(count: 16))
            let padding = random.below(200_000)
            return Data("fLaC".utf8) + big(info.count) + info + big(0x8100_0000 | padding) + Data(count: padding) + Data([0xFF, 0xF8]) + noise
        case "mp3":
            return mp3Sound()
        case "wav":
            let format = little(1, 2) + little(2, 2) + little(44_100) + little(176_400) + little(4, 2) + little(16, 2)
            let body = Data("WAVEfmt ".utf8) + little(16) + format + Data("data".utf8) + little(noise.count & ~1) + noise.prefix(noise.count & ~1)
            return Data("RIFF".utf8) + little(body.count) + body
        case "aiff":
            let common = big(2, 2) + big(11_025) + big(16, 2) + Data([0x40, 0x0E, 0xAC, 0x44, 0, 0, 0, 0, 0, 0])
            let body = Data("AIFFCOMM".utf8) + big(18) + common + Data("SSND".utf8) + big(noise.count & ~1) + noise.prefix(noise.count & ~1)
            return Data("FORM".utf8) + big(body.count) + body
        case "m4a":
            let header = atom("mvhd", Data(count: 12) + big(1_000) + big(10_000) + Data(count: 80))
            let moov = atom("moov", header + (random.chance(50) ? atom("free", random.bytes(random.below(100_000))) : Data()))
            let start = atom("ftyp", Data("M4A ".utf8) + big(0) + Data("M4A mp42".utf8))
            let music = random.chance(20) ? big(1) + Data("mdat".utf8) + big(noise.count + 16, 8) + noise : atom("mdat", noise)
            let fragment = random.chance(30) ? atom("moof", random.bytes(200)) + atom("mdat", noise) : Data()
            return random.chance(50) ? start + moov + music + fragment : start + music + moov + fragment
        case "dsf", "dff", "ape":
            let url = folder.appendingPathComponent("plain.\(kind)")
            switch kind {
            case "dsf": try TestAudioFixtures.writeSyntheticDSF(to: url)
            case "dff": try TestAudioFixtures.writeSyntheticDFF(to: url, title: "Title", artist: "Artist")
            default: try TestAudioFixtures.writeSyntheticAPE(to: url)
            }
            let data = try Data(contentsOf: url)
            guard kind == "dff" else { return data + noise }
            let end = Data("DSD ".utf8) + big(noise.count & ~1, 8) + noise.prefix(noise.count & ~1)
            return data.prefix(4) + big(data.count - 12 + end.count, 8) + data.dropFirst(12) + end
        case "wv":
            let block = random.bytes(random.below(100_000))
            return Data("wvpk".utf8) + little(block.count + 24) + little(0x0410, 2) + Data(count: 2) + little(441_000) + Data(count: 8) + little(0x0480_0001) + Data(count: 4) + block + noise
        default:
            return noise
        }
    }

    /// Everything a reader found, with the reasons it gave for a damaged file.
    private func answer(_ data: Data, _ url: URL) -> [String: String] {
        do {
            var (track, artworks) = try MetadataIO.readTrack(data: data, at: url)
            track.id = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
            track.dateAdded = .distantPast
            var fields = Dictionary(Mirror(reflecting: track).children.map { ($0.label ?? "", String(describing: $0.value)) }, uniquingKeysWith: { $1 })
            for (index, art) in artworks.enumerated() {
                fields["picture \(index)"] = "\(art.kind) \(art.mimeType) \(art.width)x\(art.height) \(art.description) \(art.data.count) \(art.data.hashValue)"
            }
            return fields
        } catch {
            return ["error": "\(error)"]
        }
    }

    private func check(_ url: URL, _ label: String) throws {
        let whole = answer(try Data(contentsOf: url), url)
        for gap: UInt8 in [0, 0xFF, 0x49] {
            let parts = answer(try SongFileBytes.load(url, gapByte: gap), url)
            for (field, value) in whole where parts[field] != value {
                XCTFail("\(label), gaps \(gap): \(field) is \((parts[field] ?? "nothing").prefix(200)), not \(value.prefix(200))")
            }
            XCTAssertEqual(parts.count, whole.count, label)
        }
    }

    func testLoadingOnlyTheTagsGivesTheSameSong() throws {
        let environment = ProcessInfo.processInfo.environment
        let kinds = ["flac", "mp3", "wav", "aiff", "m4a", "dsf", "dff", "ape", "wv", "ogg"]
        let start = environment["SONOKEEP_TAG_BYTES_START"].flatMap(Int.init) ?? 0
        let rounds = environment["SONOKEEP_TAG_BYTES_ROUNDS"].flatMap(Int.init) ?? 8
        for round in start..<(start + rounds) {
            var random = Random(round + 7_000)
            let kind = kinds[round % kinds.count]
            var data = try makeSong(kind, random: &random)
            // Tags of any size at the usual places, with two kinds of tags in one file at times.
            var track = Track(filePath: "/a.\(kind)", title: random.text(round), artists: [random.text(round)], album: "Album")
            track.comment = String(repeating: "word ", count: random.below(30_000))
            let picture = EmbeddedArtwork(mimeType: "image/jpeg", width: 5, height: 5, data: Data([0xFF, 0xD8, 0xFF, 0xE0]) + random.bytes(random.below(9_000)) + Data(count: random.below(400_000)))
            if random.chance(80) {
                data = (try? MetadataIO.serializeUpdatedFile(originalData: data, fileExtension: kind, track: track, artworks: random.chance(60) ? [picture] : [])) ?? data
            }
            if kind == "mp3" || kind == "flac", random.chance(30) {
                data = ID3TagCodec.buildID3v2(from: track, artworks: [picture]) + data
            }
            if kind != "m4a", random.chance(30) { data = APEv2Codec.writeAPEv2(originalData: data, track: track, artworks: random.chance(50) ? [picture] : []) }
            if random.chance(20) { data += ID3TagCodec.buildID3v1(from: track) }

            let url = folder.appendingPathComponent("song.\(random.chance(90) ? kind : kinds[random.below(kinds.count)])")
            try data.write(to: url)
            try check(url, "round \(round), \(kind)")

            for change in 0..<4 {
                var damaged = data
                for _ in 0...random.below(3) {
                    let near = [40, 4_000, damaged.count][random.below(3)]
                    var position = min(random.below(near), damaged.count - 9)
                    if random.chance(40) { position = damaged.count - 9 - position }
                    switch random.below(4) {
                    case 0: damaged[position] = UInt8(random.below(256))
                    case 1: damaged.replaceSubrange(position..<(position + 4), with: [[0, 0, 0, 1], [0xFF, 0xFF, 0xFF, 0xFF], [0, 1, 0, 0], [0, 0, 1, 0]][random.below(4)] as [UInt8])
                    case 2: damaged.removeSubrange(position..<(position + 1 + random.below(8)))
                    default: if random.chance(30) { damaged = Data(damaged.prefix(max(20, position))) }
                    }
                }
                try damaged.write(to: url)
                try check(url, "round \(round), \(kind), damage \(change)")
            }
            if testRun?.failureCount ?? 0 > 0 { return }
        }
    }

    /// A song on a network drive: only its two ends cross the network, not 40 MB of sound.
    func testTheSoundIsNotRead() throws {
        var random = Random(1)
        let sound = Data(count: 40_000_000)
        for kind in ["flac", "mp3", "wav", "aiff", "m4a"] {
            var data = try makeSong(kind, random: &random)
            switch kind {
            case "wav": data = data.prefix(data.range(of: Data("data".utf8))!.upperBound) + little(sound.count) + sound
            case "aiff": data = data.prefix(data.range(of: Data("SSND".utf8))!.upperBound) + big(sound.count) + sound
            case "m4a": data = atom("ftyp", Data("M4A ".utf8) + big(0)) + atom("mdat", sound) + atom("moov", atom("mvhd", Data(count: 100)))
            default: data += sound
            }
            let url = folder.appendingPathComponent("song.\(kind)")
            try data.write(to: url)
            var reads = 0, bytes = 0
            _ = try SongFileBytes.load(url) { reads += 1; bytes += $0 }
            XCTAssertLessThanOrEqual(reads, 5, kind)
            XCTAssertLessThan(bytes, 500_000, kind)
        }
    }

    /// Another app cuts, overwrites or deletes the song while SonoKeep works with it. A mapped file would end the app here.
    func testAWholeSongDoesNotChangeWhileItIsUsed() throws {
        let url = folder.appendingPathComponent("song.wav"), link = folder.appendingPathComponent("link.wav")
        try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        let copies = { try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path).filter { $0.hasSuffix(".copy") }.count }
        let copiesBefore = try copies()
        for size in [1_000, SongFileBytes.largestInMemory, SongFileBytes.largestInMemory + 1_000_001] {
            let content = Data((0..<1_000).map { UInt8($0 & 0xFF) })
            var expected = Data(capacity: size)
            while expected.count < size { expected.append(content.prefix(size - expected.count)) }
            for change in 0..<3 {
                try expected.write(to: url)
                let whole = try SongFileBytes.whole(change == 1 ? link : url)
                switch change {
                case 0: truncate(url.path, 10)
                case 1: try Data(repeating: 9, count: 100).write(to: url)
                default: try FileManager.default.removeItem(at: url)
                }
                XCTAssertTrue(whole == expected, "\(size), \(change)")
            }
        }
        XCTAssertEqual(try copies(), copiesBefore)
        XCTAssertThrowsError(try SongFileBytes.whole(url))
    }

    func testFilesThatCannotBeLoaded() throws {
        XCTAssertThrowsError(try SongFileBytes.load(folder.appendingPathComponent("missing.flac")))
        XCTAssertThrowsError(try SongFileBytes.load(folder))
        let empty = folder.appendingPathComponent("empty.flac")
        try Data().write(to: empty)
        XCTAssertTrue(try SongFileBytes.load(empty).isEmpty)
        // Files of a few bytes come through whole as well.
        for size in Array(1...40) + [65_535, 65_536, 262_144, 262_145] {
            let bytes = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) })
            try bytes.write(to: empty)
            XCTAssertEqual(try SongFileBytes.load(empty), bytes)
        }
    }

    func testTheSamePictureIsMeasuredOnceAndEachOtherOneAgain() {
        var random = Random(5)
        let pictures = (0..<4).map { _ in random.bytes(5_000) }
        let checksums = pictures.map { ImageInspectHelper.sha256Hex($0) }
        XCTAssertEqual(ImageInspectHelper.sha256Hex(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        for _ in 0..<40 {
            let index = random.below(4)
            var picture = pictures[index]
            XCTAssertEqual(ImageInspectHelper.facts(of: picture).sha256, checksums[index])
            picture[picture.count - 1] ^= 1
            XCTAssertEqual(ImageInspectHelper.facts(of: picture).sha256, ImageInspectHelper.sha256Hex(picture))
        }
    }

    func testZerosAddedForOldPlayersAreTakenOutAgain() {
        var random = Random(6)
        for _ in 0..<300 {
            let data = Data((0..<random.below(40)).map { _ in [0, 0, 0xFF, 0xFF, 7][random.below(5)] as UInt8 })
            var expected = Data(), index = 0
            while index < data.count {
                expected.append(data[index])
                index += data[index] == 0xFF && index + 1 < data.count && data[index + 1] == 0 ? 2 : 1
            }
            XCTAssertEqual(ID3TagCodec.removeUnsynchronization(data), expected)
            XCTAssertEqual(ID3TagCodec.removeUnsynchronization((Data([1]) + data).dropFirst()), expected)
        }
    }

    func testExcludePatternsWorkAsTheirRegularExpressions() {
        var random = Random(8)
        let pieces = ["*", "**", "?", "/", ".Trashes", "._", "Ab", "K", "\u{17F}", "\u{212A}", "é", "x"]
        for _ in 0..<3_000 {
            let pattern = (random.chance(40) ? "*/" : "") + (0..<(1 + random.below(4))).map { _ in pieces[random.below(pieces.count)] }.joined()
            let path = "/" + (0..<(1 + random.below(5))).map { _ in ["/", ".trashes", "._", "aB", "k", "s", "\u{17F}", "\u{212A}", "é", "x"][random.below(10)] }.joined()
            let expected = SourceFilter.globMatch(pattern: pattern, text: path)
            let atAnyDepth = pattern.hasPrefix("*/") && !pattern.hasPrefix("**/") && SourceFilter.globMatch(pattern: "**/" + pattern.dropFirst(2), text: path)
            let patterns = ExcludePatterns(SourceFilter(excludePatterns: ["", pattern]))
            XCTAssertEqual(patterns.matches(path), expected || atAnyDepth, "\(pattern) in \(path)")
            XCTAssertEqual(patterns.matches(path, isCue: true), atAnyDepth, "\(pattern) in \(path)")
        }
    }
}
