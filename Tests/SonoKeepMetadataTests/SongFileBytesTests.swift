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
    /// In place of long chains of "+", which take the compiler too long.
    private func all(_ parts: [Data]) -> Data { Data(parts.joined()) }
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

    /// Frames of another bit rate each, and at times a header with the length, of either kind.
    private func changingMP3Sound(_ random: inout Random) -> Data {
        let rates = [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
        func frame(_ index: Int, _ start: Data = Data()) -> Data {
            let bitRate = UInt8((index + 1) << 4), length = 144_000 * rates[index] / 44_100
            var frame = Data([0xFF, 0xFB, bitRate, 0x44])
            frame.append(start)
            frame.append(Data(repeating: 0x55, count: length - frame.count))
            return frame
        }
        let none = Data()
        let xing = all([Data(count: 32), Data("Xing".utf8), big(3), big(1_200), big(600_000)])
        let vbri = all([Data(count: 32), Data("VBRI".utf8), Data(count: 6), big(600_000), big(1_200)])
        let info: Data = [none, xing, vbri][random.below(3)]
        var data = frame(13, info)
        for _ in 0..<1_200 { data.append(frame(random.below(rates.count))) }
        return data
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
            return random.chance(50) ? mp3Sound() : changingMP3Sound(&random)
        case "wav":
            // With chunks on both sides of the sound, odd lengths, and the two ways to write files over 4 GB.
            func chunk(_ name: String, _ payload: Data) -> Data { all([Data(name.utf8), little(payload.count), payload, Data(count: payload.count & 1)]) }
            func others(_ random: inout Random) -> Data {
                (0..<random.below(3)).reduce(into: Data()) { data, _ in data.append(chunk(["bext", "junk", "LIST", "PAD "][random.below(4)], random.bytes(random.below(9_000)))) }
            }
            let isLarge = random.chance(30), isUnknown = random.chance(isLarge ? 80 : 10)
            let format = chunk("fmt ", all([little(1, 2), little(2, 2), little(44_100), little(176_400), little(4, 2), little(16, 2)]))
            let size = isLarge ? chunk("ds64", all([little(noise.count + 500, 8), little(noise.count, 8), little(noise.count / 4, 8), little(0)])) : Data()
            let before = others(&random), after = others(&random)
            let length = little(isUnknown ? 0xFFFF_FFFF : noise.count)
            let body = all([Data("WAVE".utf8), size, format, before, Data("data".utf8), length, noise, Data(count: noise.count & 1), after])
            let name: String = isLarge ? ["RF64", "BW64"][random.below(2)] : "RIFF"
            return all([Data(name.utf8), little(isLarge ? 0xFFFF_FFFF : body.count), body])
        case "aiff":
            let common = big(2, 2) + big(11_025) + big(16, 2) + Data([0x40, 0x0E, 0xAC, 0x44, 0, 0, 0, 0, 0, 0])
            let body = Data("AIFFCOMM".utf8) + big(18) + common + Data("SSND".utf8) + big(noise.count & ~1) + noise.prefix(noise.count & ~1)
            return Data("FORM".utf8) + big(body.count) + body
        case "m4a":
            func large(_ name: String, _ payload: Data) -> Data { all([big(1), Data(name.utf8), big(payload.count + 16, 8), payload]) }
            func either(_ name: String, _ payload: Data) -> Data { random.chance(25) ? large(name, payload) : atom(name, payload) }
            func track(_ kind: String, _ entry: String) -> Data {
                let head = atom("tkhd", all([Data(count: 12), big(1), Data(count: 68)]))
                let times = atom("mdhd", all([Data(count: 12), big(44_100), big(441_000), Data(count: 4)]))
                let sound = all([Data(count: 16), big(2, 2), big(16, 2), Data(count: 4), big(44_100 << 16), random.bytes(random.below(60))])
                let entries = atom("stsd", all([Data(count: 4), big(1), atom(entry, sound)]))
                let lengths = atom("stts", all([Data(count: 4), big(1), big(431), big(1_024)]))
                let sizes = atom("stsz", random.bytes(random.below(20_000)))
                let handler = atom("hdlr", all([Data(count: 8), Data(kind.utf8), Data(count: 13)]))
                let table = atom("minf", atom("stbl", all([entries, lengths, sizes])))
                return atom("trak", all([head, atom("mdia", all([times, handler, table]))]))
            }
            // Chapters are a list in "udta" or a second track with text.
            var parts: [Data] = [atom("mvhd", all([Data(count: 12), big(1_000), big(10_000), Data(count: 80)]))]
            parts.append(track("soun", random.chance(50) ? "mp4a" : "alac"))
            if random.chance(40) { parts.append(track("text", "text")) }
            if random.chance(40) {
                parts.append(atom("udta", atom("chpl", all([big(0x0100_0000), big(0), big(1, 1), big(0, 8), big(3, 1), Data("One".utf8)]))))
            }
            if random.chance(30) { parts.append(atom("free", random.bytes(random.below(100_000)))) }
            var atoms: [Data] = [either("moov", all(parts))]
            for _ in 0...random.below(3) { atoms.insert(either("mdat", noise), at: random.below(atoms.count + 1)) }
            for name in ["free", "wide", "moof", "uuid"] where random.chance(25) {
                atoms.insert(either(name, random.bytes(random.below(name == "wide" ? 1 : 30_000))), at: random.below(atoms.count + 1))
            }
            if random.chance(90) { atoms.insert(atom("ftyp", all([Data("M4A ".utf8), big(0), Data("M4A mp42".utf8)])), at: 0) }
            // The last one may go on to the end of the file.
            if random.chance(10) { atoms.append(all([big(0), Data("mdat".utf8), noise])) }
            return all(atoms)
        case "dsf", "dff", "ape":
            let url = folder.appendingPathComponent("plain.\(kind)")
            switch kind {
            case "dsf": try TestAudioFixtures.writeSyntheticDSF(to: url)
            case "dff": try TestAudioFixtures.writeSyntheticDFF(to: url, title: "Title", artist: "Artist")
            default: try TestAudioFixtures.writeSyntheticAPE(to: url)
            }
            var data = try Data(contentsOf: url)
            if kind == "ape", random.chance(50) {
                // The header before version 3.98: everything in its first 32 bytes.
                let version = [3_970, 3_950, 3_900, 3_800, 3_200][random.below(5)]
                data = all([Data("MAC ".utf8), little(version, 2), little(2_000, 2), little(random.below(16), 2), little(2, 2), little(44_100),
                            little(44), little(0), little(40), little(5_000), random.bytes(random.below(100))])
            }
            guard kind == "dff" else { return data + noise }
            let end = Data("DSD ".utf8) + big(noise.count & ~1, 8) + noise.prefix(noise.count & ~1)
            return data.prefix(4) + big(data.count - 12 + end.count, 8) + data.dropFirst(12) + end
        case "wv":
            let block = random.bytes(random.below(100_000))
let version = [0x0410, 0x0407, 0x0402, 0x0003][random.below(4)]
            return all([Data("wvpk".utf8), little(block.count + 24), little(version, 2), Data(count: 2), little(441_000), Data(count: 8),
                        little(0x0480_0001), Data(count: 4), block, noise])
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
            fields["customFields"] = "\(track.customFields.sorted { $0.key < $1.key })" // Two equal dictionaries can have another order.
            for (index, art) in artworks.enumerated() {
                fields["picture \(index)"] = "\(art.kind) \(art.mimeType) \(art.width)x\(art.height) \(art.description) \(art.data.count) \(art.data.hashValue)"
            }
            return fields
        } catch {
            return ["error": "\(error)"]
        }
    }

    /// What the two pages with the raw tags show.
    private func rawTags(_ data: Data, _ url: URL) -> String {
        let report = RawTagInspectorCodec.inspect(data: data, of: url, policy: .canWriteTags)
        var text = "\(report.containerKind) \(report.containerSummary) \(report.canEditInSafeMode) \(report.readOnlyReason ?? "") \(report.frames.count)"
        for frame in report.frames { text += "\n\(Mirror(reflecting: frame).children.filter { $0.label != "id" }.map { "\($0.value)" })" }
        do {
            for frame in try MetadataIO.inspectRawFrames(data: data, fileExtension: url.pathExtension) {
                text += "\n\(Mirror(reflecting: frame).children.filter { $0.label != "id" }.map { "\($0.value)" })"
            }
        } catch {
            text += "\(error)"
        }
        return text
    }

    private func check(_ url: URL, _ label: String) throws {
        let whole = answer(try Data(contentsOf: url), url)
        let rawWhole = rawTags(try Data(contentsOf: url), url)
        for gap: UInt8 in [0, 0xFF, 0x49] {
            let parts = answer(try SongFileBytes.load(url, gapByte: gap), url)
            for (field, value) in whole where parts[field] != value {
                XCTFail("\(label), gaps \(gap): \(field) is \((parts[field] ?? "nothing").prefix(200)), not \(value.prefix(200))")
            }
            XCTAssertEqual(parts.count, whole.count, label)
            XCTAssertEqual(rawTags(try SongFileBytes.load(url, gapByte: gap), url), rawWhole, "\(label), gaps \(gap): raw tags")
        }
    }

    private func checkDamaged(_ data: Data, _ url: URL, _ label: String, random: inout Random) throws {
        for change in 0..<(data.count > 8_000_000 ? 1 : 4) {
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
            try check(url, "\(label), damage \(change)")
        }
    }

    /// `SONOKEEP_TAG_BYTES_FOLDER`: the songs of a folder too, as they are and damaged.
    func testTheSongsOfAFolder() throws {
        guard let path = ProcessInfo.processInfo.environment["SONOKEEP_TAG_BYTES_FOLDER"] else { return }
        var random = Random(3)
        for name in try FileManager.default.contentsOfDirectory(atPath: path).sorted() {
            let song = URL(fileURLWithPath: path).appendingPathComponent(name)
            try check(song, name)
            let url = folder.appendingPathComponent(name)
            for _ in 0..<5 { try checkDamaged(try Data(contentsOf: song), url, name, random: &random) }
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
            let picture = EmbeddedArtwork(mimeType: "image/jpeg", width: 5, height: 5, data: all([Data([0xFF, 0xD8, 0xFF, 0xE0]), random.bytes(random.below(9_000)), Data(count: random.below(random.chance(3) ? 14_000_000 : 400_000))]))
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

            try checkDamaged(data, url, "round \(round), \(kind)", random: &random)
            if testRun?.failureCount ?? 0 > 0 { return }
        }
    }

    /// Old encoders wrote MP3s whose bitrate varies without a word about their length. The bitrate of the first frame made
    /// 3 seconds of a song of 20, and all songs of a CUE sheet behind that were missing.
    func testAnMP3WithoutALengthIsCountedWhenItsBitrateVaries() throws {
        // The second byte of a frame, its sample rate and what one frame holds: MPEG 1, 2 and 2.5 layer III, MPEG 1 layer II.
        let kinds: [(start: UInt8, third: UInt8, rate: Int, samples: Int, bitrates: [Int])] = [
            (0xFB, 0x00, 44_100, 1_152, [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]),
            (0xF3, 0x04, 24_000, 576, [8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]),
            (0xE3, 0x08, 8_000, 576, [8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]),
            (0xFD, 0x08, 32_000, 1_152, [32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384])
        ]
        func frame(_ kind: Int, _ index: Int) -> Data {
            let (start, third, rate, samples, bitrates) = kinds[kind]
            return Data([0xFF, start, UInt8(index + 1) << 4 | third, 0x44]) + Data(repeating: 0x55, count: samples * 125 * bitrates[index] / rate - 4)
        }
        var random = Random(41)
        let url = folder.appendingPathComponent("song.mp3")
        var tags = Track(filePath: url.path, title: "Title", artists: ["Artist"], album: "Album")
        tags.comment = String(repeating: "word ", count: 30_000)
        for round in 0..<12 {
            let kind = round % 4, count = [40, 700, 4_000][round % 3]
            // Silence at the start, or a constant bitrate for most of the song, hides the change from its first frames.
            let quiet = round % 2 == 0 ? count / 3 : 0
            var data = Data()
            for index in 0..<count { data.append(frame(kind, index < quiet ? 0 : 1 + random.below(13))) }
            var seconds = Double(count * kinds[kind].samples) / Double(kinds[kind].rate)
            if round % 5 == 1 {
                // Two songs joined with everything that stood between them.
                data += random.bytes(3_000) + ID3TagCodec.buildID3v2(from: tags, artworks: [])
                for _ in 0..<50 { data.append(frame((kind + 1) % 4, random.below(14))) }
                seconds += Double(50 * kinds[(kind + 1) % 4].samples) / Double(kinds[(kind + 1) % 4].rate)
            }
            let soundBytes = data.count
            if round % 3 == 0 { data = ID3TagCodec.buildID3v2(from: tags, artworks: []) + data }
            if round % 4 == 1 { data = APEv2Codec.writeAPEv2(originalData: data, track: tags, artworks: []) }
            if round % 2 == 1 { data += ID3TagCodec.buildID3v1(from: tags) }
            try data.write(to: url)
            let song = try MetadataIO.readTrack(at: url).track
            XCTAssertEqual(song.durationSeconds, seconds, accuracy: 0.000_001, "round \(round)")
            XCTAssertEqual(Double(song.bitrateKbps), Double(soundBytes) * 8 / seconds / 1_000, accuracy: 0.51, "round \(round)")
            XCTAssertFalse(song.isCorrupt, "round \(round)")
            try check(url, "round \(round)")
        }
        // The same bitrate all along needs no counting, and only a few bytes of the sound.
        for (kind, index) in [(0, 8), (0, 13), (1, 7), (3, 13)] {
            let data = Data((0..<3_000).map { _ in frame(kind, index) }.joined())
            try data.write(to: url)
            XCTAssertEqual(try MetadataIO.readTrack(at: url).track.durationSeconds, Double(data.count) / Double(kinds[kind].bitrates[index] * 125), "\(kind)")
            var bytes = 0
            _ = try SongFileBytes.load(url) { bytes += $0 }
            XCTAssertLessThan(bytes, 230_000, "\(kind)")
        }
    }

    /// Programs that send the music on through a pipe cannot go back and write its length into the header.
    func testAFLACOrWavPackWithoutALengthTakesItFromItsEnd() throws {
        var random = Random(42)
        func utf8(_ number: Int) -> [UInt8] {
            if number < 0x80 { return [UInt8(number)] }
            var rest = number, more: [UInt8] = []
            while rest >= 0x40 >> more.count { more.insert(UInt8(0x80 | rest & 0x3F), at: 0); rest >>= 6 }
            return [UInt8(truncatingIfNeeded: 0xFF00 >> (more.count + 1)) | UInt8(rest)] + more
        }
        func frame(_ number: Int, _ samples: Int, countsSamples: Bool, _ sound: Int) -> Data {
            var header: [UInt8] = [0xFF, countsSamples ? 0xF9 : 0xF8, 0x79, 0x18] + utf8(number)
            header += [UInt8((samples - 1) >> 8), UInt8((samples - 1) & 0xFF)]
            var checksum = 0
            for byte in header {
                checksum ^= Int(byte)
                for _ in 0..<8 { checksum = checksum & 0x80 != 0 ? (checksum << 1 ^ 0x107) & 0xFF : checksum << 1 }
            }
            return Data(header + [UInt8(checksum)]) + random.bytes(sound)
        }
        for round in 0..<12 {
            let countsSamples = round % 2 == 1, frames = [1, 30, 200, 900][round % 4], begin = round % 3 == 2 ? 70_000 : 0
            var info = big(0x1000_1000) + Data(count: 6)
            info.append(big(44_100 << 44 | 1 << 41 | 15 << 36, 8))
            info.append(Data(count: 16))
            var data = Data("fLaC".utf8) + big(0x8000_0000 | info.count) + info
            for index in 0..<frames {
                data += frame(countsSamples ? (begin + index) * 4_096 : begin + index, index == frames - 1 ? 1_234 : 4_096, countsSamples: countsSamples, index == frames - 1 ? 4 : random.below(2_000))
            }
            let url = folder.appendingPathComponent("pipe.flac")
            try data.write(to: url)
            let samples = (frames - 1) * 4_096 + 1_234
            XCTAssertEqual(try MetadataIO.readTrack(at: url).track.durationSeconds, Double(samples) / 44_100, accuracy: 0.000_001, "round \(round)")
            try check(url, "FLAC \(round)")
            // Without the last frame it ends with the one before.
            if frames > 1 {
                try data.dropLast(8).write(to: url)
                XCTAssertEqual(try MetadataIO.readTrack(at: url).track.durationSeconds, Double(samples - 1_234) / 44_100, accuracy: 0.000_001, "round \(round)")
            }
        }
        for round in 0..<6 {
            func block(_ place: Int, _ samples: Int, _ sound: Int) -> Data {
                all([Data("wvpk".utf8), little(sound + 24), little(0x0410, 2), Data([UInt8(place >> 32), 0]), little(0xFFFF_FFFF),
                     little(place & 0xFFFF_FFFF), little(samples), little(0x0480_0001), Data(count: 4), random.bytes(sound)])
            }
            let blocks = [1, 40][round % 2], begin = round == 5 ? 1 << 32 - 50_000 : 0
            var data = Data()
            for index in 0..<blocks { data += block(begin + index * 22_050, index == blocks - 1 ? 777 : 22_050, 20_000) }
            data += block(0, 0, 18)
            let url = folder.appendingPathComponent("pipe.wv")
            try data.write(to: url)
            if round > 2 {
                let picture = EmbeddedArtwork(mimeType: "image/jpeg", width: 5, height: 5, data: random.bytes(300_000))
                try APEv2Codec.writeAPEv2(originalData: data, track: Track(filePath: url.path, title: "Title"), artworks: [picture]).write(to: url)
            }
            XCTAssertEqual(try MetadataIO.readTrack(at: url).track.durationSeconds, Double((blocks - 1) * 22_050 + 777) / 44_100, accuracy: 0.000_001, "round \(round)")
            try check(url, "WavPack \(round)")
        }
    }

    /// MP3 or ADPCM in a WAV, and Apple's old IMA kind of AIFF: the samples are counted in the file.
    func testPackedSoundInWAVAndAIFFHasItsRealLength() throws {
        func chunk(_ name: String, _ payload: Data) -> Data { all([Data(name.utf8), little(payload.count), payload]) }
        // The last two are not packed: µ-law with one byte for each side and whole samples with two. Their "fact" does not count.
        for (kind, frameBytes, bits, seconds) in [(2, 4, 4, 20.0), (0x55, 4, 0, 20.0), (7, 2, 8, 40_000.0 / 88_200), (1, 4, 16, 40_000.0 / 176_400)] {
            let bytesPerSecond = seconds == 20 ? 88_200 : 44_100 * frameBytes
            let format = chunk("fmt ", all([little(kind, 2), little(2, 2), little(44_100), little(bytesPerSecond), little(frameBytes, 2), little(bits, 2)]))
            let body = all([Data("WAVE".utf8), format, chunk("fact", little(882_000)), chunk("data", Data(count: 40_000))])
            let url = folder.appendingPathComponent("packed.wav")
            try all([Data("RIFF".utf8), little(body.count), body]).write(to: url)
            XCTAssertEqual(try MetadataIO.readTrack(at: url).track.durationSeconds, seconds, accuracy: 0.000_001, "\(kind)")
        }
        let common = all([big(2, 2), big(13_782), big(16, 2), Data([0x40, 0x0E, 0xAC, 0x44, 0, 0, 0, 0, 0, 0]), Data("ima4".utf8), Data(count: 2)])
        let body = all([Data("AIFCCOMM".utf8), big(common.count), common, Data("SSND".utf8), big(13_782 * 68 + 8), Data(count: 13_782 * 68 + 8)])
        let url = folder.appendingPathComponent("packed.aifc")
        try all([Data("FORM".utf8), big(body.count), body]).write(to: url)
        XCTAssertEqual(try MetadataIO.readTrack(at: url).track.durationSeconds, 20, accuracy: 0.01)
    }

    /// The recording of a radio stream goes on with the clock of the station: a second of music was read as many hours.
    func testAVorbisFileThatBeginsLateHasItsRealLength() throws {
        let song = try XCTUnwrap(Data(base64Encoded: Self.vorbisSecond, options: .ignoreUnknownCharacters))
        let url = folder.appendingPathComponent("radio.ogg")
        for late: UInt64 in [0, 20_000, 1 << 33] {
            var data = Data()
            for (index, page) in try OggOpusCodec.parsePages(from: song).enumerated() {
                var page = page
                if index > 1 { page.granulePosition += late }
                data += page.serializeWithValidCRC()
            }
            try data.write(to: url)
            XCTAssertEqual(try MetadataIO.readTrack(at: url).track.durationSeconds, 1, accuracy: 0.000_001, "\(late)")
            let reader = try NativeSandboxAudioReader(url: url)
            XCTAssertEqual(reader.format.totalFrames, 8_000, "\(late)")
            reader.close()
        }
    }

    /// One second of a tone, 8 kHz, in five pages.
    static let vorbisSecond = """
        T2dnUwACAAAAAAAAAAAAAAAAAAAAAOEUWLYBHgF2b3JiaXMAAAAAAUAfAAAAAAAAgFcAAAAAAACZAU9nZ1MAAAAAAAAAAAAAAAAAAAEAAADSMjkZCzD///////////+1A3ZvcmJpcwYA
        AABmZm1wZWcBAAAAFgAAAGVuY29kZXI9TGF2YyBsaWJ2b3JiaXMBBXZvcmJpcxJCQ1YBAAABAAxSFCElGVNKYwiVUlIpBR1jUFtHHWPUOUYhZBBTiEkZpXtPKpVYSsgRUlgpRR1TTFNJ
        lVKWKUUdYxRTSCFT1jFloXMUS4ZJCSVsTa50FkvomWOWMUYdY85aSp1j1jFFHWNSUkmhcxg6ZiVkFDpGxehifDA6laJCKL7H3lLpLYWKW4q91xpT6y2EGEtpwQhhc+211dxKasUYY4wx
        xsXiUyiC0JBVAAABAABABAFCQ1YBAAoAAMJQDEVRgNCQVQBABgCAABRFcRTHcRxHkiTLAkJDVgEAQAAAAgAAKI7hKJIjSZJkWZZlWZameZaouaov+64u667t6roOhIasBADIAAAYhiGH
        3knMkFOQSSYpVcw5CKH1DjnlFGTSUsaYYoxRzpBTDDEFMYbQKYUQ1E45pQwiCENInWTOIEs96OBi5zgQGrIiAIgCAACMQYwhxpBzDEoGIXKOScggRM45KZ2UTEoorbSWSQktldYi55yU
        TkompbQWUsuklNZCKwUAAAQ4AAAEWAiFhqwIAKIAABCDkFJIKcSUYk4xh5RSjinHkFLMOcWYcowx6CBUzDHIHIRIKcUYc0455iBkDCrmHIQMMgEAAAEOAAABFkKhISsCgDgBAIMkaZql
        aaJoaZooeqaoqqIoqqrleabpmaaqeqKpqqaquq6pqq5seZ5peqaoqp4pqqqpqq5rqqrriqpqy6ar2rbpqrbsyrJuu7Ks256qyrapurJuqq5tu7Js664s27rkearqmabreqbpuqrr2rLq
        urLtmabriqor26bryrLryratyrKua6bpuqKr2q6purLtyq5tu7Ks+6br6rbqyrquyrLu27au+7KtC7vourauyq6uq7Ks67It67Zs20LJ81TVM03X9UzTdVXXtW3VdW1bM03XNV1XlkXV
        dWXVlXVddWVb90zTdU1XlWXTVWVZlWXddmVXl0XXtW1Vln1ddWVfl23d92VZ133TdXVblWXbV2VZ92Vd94VZt33dU1VbN11X103X1X1b131htm3fF11X11XZ1oVVlnXf1n1lmHWdMLqu
        rqu27OuqLOu+ruvGMOu6MKy6bfyurQvDq+vGseu+rty+j2rbvvDqtjG8um4cu7Abv+37xrGpqm2brqvrpivrumzrvm/runGMrqvrqiz7uurKvm/ruvDrvi8Mo+vquirLurDasq/Lui4M
        u64bw2rbwu7aunDMsi4Mt+8rx68LQ9W2heHVdaOr28ZvC8PSN3a+AACAAQcAgAATykChISsCgDgBAAYhCBVjECrGIIQQUgohpFQxBiFjDkrGHJQQSkkhlNIqxiBkjknIHJMQSmiplNBK
        KKWlUEpLoZTWUmotptRaDKG0FEpprZTSWmopttRSbBVjEDLnpGSOSSiltFZKaSlzTErGoKQOQiqlpNJKSa1lzknJoKPSOUippNJSSam1UEproZTWSkqxpdJKba3FGkppLaTSWkmptdRS
        ba21WiPGIGSMQcmck1JKSamU0lrmnJQOOiqZg5JKKamVklKsmJPSQSglg4xKSaW1kkoroZTWSkqxhVJaa63VmFJLNZSSWkmpxVBKa621GlMrNYVQUgultBZKaa21VmtqLbZQQmuhpBZL
        KjG1FmNtrcUYSmmtpBJbKanFFluNrbVYU0s1lpJibK3V2EotOdZaa0ot1tJSjK21mFtMucVYaw0ltBZKaa2U0lpKrcXWWq2hlNZKKrGVklpsrdXYWow1lNJiKSm1kEpsrbVYW2w1ppZi
        bLHVWFKLMcZYc0u11ZRai621WEsrNcYYa2415VIAAMCAAwBAgAlloNCQlQBAFAAAYAxjjEFoFHLMOSmNUs45JyVzDkIIKWXOQQghpc45CKW01DkHoZSUQikppRRbKCWl1losAACgwAEA
        IMAGTYnFAQoNWQkARAEAIMYoxRiExiClGIPQGKMUYxAqpRhzDkKlFGPOQcgYc85BKRljzkEnJYQQQimlhBBCKKWUAgAAChwAAAJs0JRYHKDQkBUBQBQAAGAMYgwxhiB0UjopEYRMSiel
        kRJaCylllkqKJcbMWomtxNhICa2F1jJrJcbSYkatxFhiKgAA7MABAOzAQig0ZCUAkAcAQBijFGPOOWcQYsw5CCE0CDHmHIQQKsaccw5CCBVjzjkHIYTOOecghBBC55xzEEIIoYMQQgil
        lNJBCCGEUkrpIIQQQimldBBCCKGUUgoAACpwAAAIsFFkc4KRoEJDVgIAeQAAgDFKOSclpUYpxiCkFFujFGMQUmqtYgxCSq3FWDEGIaXWYuwgpNRajLV2EFJqLcZaQ0qtxVhrziGl1mKs
        NdfUWoy15tx7ai3GWnPOuQAA3AUHALADG0U2JxgJKjRkJQCQBwBAIKQUY4w5h5RijDHnnENKMcaYc84pxhhzzjnnFGOMOeecc4wx55xzzjnGmHPOOeecc84556CDkDnnnHPQQeicc845
        CCF0zjnnHIQQCgAAKnAAAAiwUWRzgpGgQkNWAgDhAACAMZRSSimllFJKqKOUUkoppZRSAiGllFJKKaWUUkoppZRSSimllFJKKaWUUkoppZRSSimllFJKKaWUUkoppZRSSimllFJKKaWU
        UkoppZRSSimllFJKKaWUUkoppZRSSimllFJKKaWUUkoppZRSSimllFJKKaWUUkoppZRSSimVUkoppZRSSimllFJKKaUAIN8KBwD/BxtnWEk6KxwNLjRkJQAQDgAAGMMYhIw5JyWlhjEI
        pXROSkklNYxBKKVzElJKKYPQWmqlpNJSShmElGILIZWUWgqltFZrKam1lFIoKcUaS0qppdYy5ySkklpLrbaYOQelpNZaaq3FEEJKsbXWUmuxdVJSSa211lptLaSUWmstxtZibCWlllpr
        qcXWWkyptRZbSy3G1mJLrcXYYosxxhoLAOBucACASLBxhpWks8LR4EJDVgIAIQEABDJKOeecgxBCCCFSijHnoIMQQgghREox5pyDEEIIIYSMMecghBBCCKGUkDHmHIQQQgghhFI65yCE
        UEoJpZRSSucchBBCCKWUUkoJIYQQQiillFJKKSGEEEoppZRSSiklhBBCKKWUUkoppYQQQiillFJKKaWUEEIopZRSSimllBJCCKGUUkoppZRSQgillFJKKaWUUkooIYRSSimllFJKCSWU
        UkoppZRSSikhlFJKKaWUUkoppQAAgAMHAIAAI+gko8oibDThwgMQAAAAAgACTACBAYKCUQgChBEIAAAAAAAIAPgAAEgKgIiIaOYMDhASFBYYGhweICIkAAAAAAAAAAAAAAAABE9nZ1MA
        AAAGAAAAAAAAAAAAAAIAAADqVcsiBxYTEhMTEhOKlJlZ4RUA/GIEAACEFAl3ypjyMt5FkpaZ3Y1XAPBUAQAAAARCLs2nFJaWmX0brwBAVQAAAICQQioDNJKWmd2NVwDwWQUAAAAAEW/P
        rxSWlpndySsA9O8pAAAAABs++s8ClpaZcyevAND/XgAAAAA2nMI2lpaZ3ckrAPTvEwAAAAAbPreeJE9nZ1MAAAANAAAAAAAAAAAAAAMAAAA5inVXBxMTFBMTExOSlpndjVcA8FklAAAA
        kMhoJ1yqlpaZfRuvAEBVAQAAgBRSuB4iLZKWmd2NVwDwVBUAAABIIcVyc0oFlpaZ3ckrAOzf6gAAAACwD/ZLBZaWmXMnrwCw/x0AAABAINgtexySlpnt5BUA9r8jAAAAAMFub90IlpaZ
        3ckrAPiuAgAAAADOR/1WAU9nZ1MAAAAUAAAAAAAAAAAAAAQAAAAnurptBxMUExMTExSWlpl9G68AYKsCAAAAhBSyFbk0lpaZfRuvAOCqCgAAABBSyOJHpwaWlpndySsA+F0BAAAAgHD/
        /qMAkpaZ7eQVAPrfMwAAAAAbTrN9AZKWme3kFQD63wcAAAAAG071jgSWlpndySsA+F0JAAAAgPBw+lQBkpaZ3Y1XAHBVFQAAAEghRWnRoQVPZ2dTAAAAGwAAAAAAAAAAAAAFAAAA2920
        wgcTExMTExMSlpaZfRuvAGCrCgAAAKSQIuGYWpaWmd3JKwD4rhIAAAAA5nk4pAKSlpnt5BUA9r9jAAAAAMHu3F1IlpaZcyevALD/rQEAAAAEu2VvA5aWmd3JKwDs32oAAAAAsPf8VQCS
        lpndjVcA8FQBAAAABEIuzacUlpaZfRuvAEBVAAAAgJBCKgM0T2dnUwAEQB8AAAAAAAAAAAAABgAAAKAWyMAFExMSFi+SlpndjVcA8FkFAAAAABFvz68UlpaZ3ckrAPTvKQAAAAAbPvrP
        ApaWmXMnrwDQ/14AAAAANpzCNo6VmVnhFQD69wkAAGCKtlMMy+f3kypyx5NAmK9XAOivVAdUKgA4IbKui8Zd35dLUeGKqIhSVERFVJgiKiKxdEtZuqVbCg==
        """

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
            case "mp3": data = mp3Sound() + sound
            default: data += sound
            }
            let url = folder.appendingPathComponent("song.\(kind)")
            try data.write(to: url)
            var reads = 0, bytes = 0
            _ = try SongFileBytes.load(url) { reads += 1; bytes += $0 }
            XCTAssertLessThanOrEqual(reads, 6, kind)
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
