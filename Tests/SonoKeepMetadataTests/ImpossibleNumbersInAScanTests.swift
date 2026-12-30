import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// A scan saves its songs in parts. One number in the tags or the header that does not fit into the library ended version
/// 1.0.1 there, at every scan at the same place. Each file here holds such a number. It is read by the real readers and saved
/// together with ordinary songs, and all of them have to arrive.
final class ImpossibleNumbersInAScanTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ImpossibleNumbers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - Files

    private func big(_ number: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: number >> (24 - 8 * $0)) } }
    private func little(_ number: UInt32) -> [UInt8] { big(number).reversed() }

    private func mp3(_ frames: [(id: String, payload: [UInt8])]) -> [UInt8] {
        var tag: [UInt8] = []
        for frame in frames {
            tag += Array(frame.id.utf8)
            tag += big(UInt32(frame.payload.count))
            tag += [0, 0]
            tag += frame.payload
        }
        var file: [UInt8] = Array("ID3".utf8)
        file += [3, 0, 0, 0, 0, UInt8(tag.count >> 7), UInt8(tag.count & 0x7F)]
        file += tag
        for _ in 0..<20 {
            file += [0xFF, 0xFB, 0x90, 0x64]
            file += [UInt8](repeating: 0, count: 413)
        }
        return file
    }

    private func text(_ name: String, _ value: String) -> (id: String, payload: [UInt8]) {
        ("TXXX", [3] + Array(name.utf8) + [0] + Array(value.utf8))
    }

    private func flac(
        comments: [String] = [], rate: UInt64 = 44_100, samples: UInt64 = 44_100, picture: [UInt8] = [], sound: Int = 500
    ) -> [UInt8] {
        var file: [UInt8] = Array("fLaC".utf8)
        file += [0, 0, 0, 34, 0x10, 0, 0x10, 0, 0, 0, 0, 0, 0, 0]
        let numbers: UInt64 = rate << 44 | 1 << 41 | 15 << 36 | samples
        for index in 0..<8 { file.append(UInt8(truncatingIfNeeded: numbers >> (56 - 8 * index))) }
        file += [UInt8](repeating: 0, count: 16)
        if !picture.isEmpty {
            file += [6, 0, 0, UInt8(picture.count)]
            file += picture
        }
        var tag: [UInt8] = little(0)
        tag += little(UInt32(comments.count))
        for comment in comments {
            tag += little(UInt32(comment.utf8.count))
            tag += Array(comment.utf8)
        }
        file += [0x84, 0, 0, UInt8(tag.count)]
        file += tag
        file += [0xFF, 0xF8, 0xC9, 0x18]
        file += [UInt8](repeating: 0, count: sound)
        return file
    }

    /// Monkey's Audio with the tags that go with it.
    private func ape(_ items: [(key: String, value: String)]) -> [UInt8] {
        var file: [UInt8] = Array("MAC ".utf8)
        file += [0x96, 0x0F, 0, 0]
        for number: UInt32 in [52, 24, 0, 0, 1_000, 0, 0, 0, 0, 0, 0] { file += little(number) }
        file += [0xD0, 0x07, 0, 0]
        for number: UInt32 in [294_912, 1_000, 3] { file += little(number) }
        file += [16, 0, 2, 0]
        file += little(44_100)
        file += [UInt8](repeating: 0, count: 1_000)
        var tag: [UInt8] = []
        for item in items {
            tag += little(UInt32(item.value.utf8.count))
            tag += little(0)
            tag += Array(item.key.utf8)
            tag.append(0)
            tag += Array(item.value.utf8)
        }
        file += tag
        file += Array("APETAGEX".utf8)
        for number: UInt32 in [2_000, UInt32(tag.count + 32), UInt32(items.count), 0, 0, 0] { file += little(number) }
        return file
    }

    private func aiff(rate: [UInt8]) -> [UInt8] {
        var body: [UInt8] = Array("AIFFCOMM".utf8)
        body += [0, 0, 0, 18, 0, 2, 0, 1, 0, 0, 0, 16]
        body += rate
        body += Array("SSND".utf8)
        body += [0, 0, 0, 16]
        body += [UInt8](repeating: 0, count: 16)
        var file: [UInt8] = Array("FORM".utf8)
        file += big(UInt32(body.count))
        file += body
        return file
    }

    private func files() -> [(name: String, bytes: [UInt8])] {
        let most: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF]
        // Neither the size it names nor its content is that of a picture.
        var picture: [UInt8] = big(3)
        picture += big(0)
        picture += big(0)
        picture += most
        picture += big(0x8000_0000)
        picture += big(24)
        picture += big(0)
        picture += big(4)
        picture += [1, 2, 3, 4]
        var files: [(name: String, bytes: [UInt8])] = [
            ("counter with the rating.mp3", mp3([("POPM", [0x61, 0, 255] + most)])),
            ("counter written backwards.mp3", mp3([("POPM", [0x61, 0, 255, 200, 0, 0, 0])])),
            ("counter alone.mp3", mp3([("PCNT", most)])),
            ("counter with nine digits more.mp3", mp3([("PCNT", [0x7F] + most + [0xFF, 0xFF, 0xFF])])),
            ("plays as text.mp3", mp3([text("PLAYCOUNT", "4294967295")])),
            ("skips as text.mp3", mp3([text("SKIPCOUNT", "2147483648")])),
            ("plays.flac", flac(comments: ["PLAYCOUNT=9223372036854775807", "SKIPCOUNT=9223372036854775807"])),
            ("plays.ape", ape([("Playcount", "4294967295"), ("Skipcount", "4294967295")])),
            ("picture.flac", flac(picture: picture)),
            ("one sample.flac", flac(rate: 655_350, samples: 1, sound: 500_000)),
            ("rate.aiff", aiff(rate: [0x7F, 0xFF, 0x80, 0, 0, 0, 0, 0, 0, 0])),
            ("rate too high.aiff", aiff(rate: [0x40, 0x1E, 0xFF, 0, 0, 0, 0, 0, 0, 0]))
        ]
        for value in ["nan", "inf", "-inf", "1e99", "99999999999999999999"] {
            files.append(("speed \(value).mp3", mp3([("TBPM", [3] + Array(value.utf8))])))
            files.append(("speed \(value).flac", flac(comments: ["BPM=\(value)"])))
            files.append(("speed \(value).ape", ape([("BPM", value)])))
            files.append(("stars \(value).mp3", mp3([text("RATING", value)])))
            files.append(("stars \(value).flac", flac(comments: ["RATING=\(value)"])))
            files.append(("stars again \(value).flac", flac(comments: ["FMPS_RATING=\(value)"])))
            files.append(("stars \(value).ape", ape([("Rating", value)])))
            files.append(("loudness \(value).flac", flac(comments: ["REPLAYGAIN_TRACK_GAIN=\(value) dB", "REPLAYGAIN_TRACK_PEAK=\(value)"])))
        }
        return files
    }

    // MARK: - Tests

    func testASongWithAnImpossibleNumberIsSavedWithTheOthers() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let source = LibrarySource(name: "Music", rootPath: folder.path)
        try await database.upsertSource(source)
        // `SONOKEEP_ONE_FILE` takes only the file of that name.
        let one = ProcessInfo.processInfo.environment["SONOKEEP_ONE_FILE"]
        for file in files() where one == nil || one == file.name {
            print("impossible number: \(file.name)")
            let url = folder.appendingPathComponent(file.name)
            try Data(file.bytes).write(to: url)
            let song = try MetadataIO.readTrack(at: url, sourceID: source.id).track
            XCTAssertFalse(song.tagTypes.isEmpty && !file.name.contains("rate"), "\(file.name): its tags were not read")
            var part = (0..<5).map { Track(sourceID: source.id, filePath: "\(folder.path)/\(file.name) \($0).flac", title: "Ordinary") }
            part.insert(song, at: 2)
            try await database.upsertScannedTracks(part)
            let stored = try await database.fetchTracks(ids: part.map(\.id))
            XCTAssertEqual(stored.count, part.count, file.name)
            let saved = try XCTUnwrap(stored.first { $0.id == song.id }, file.name)
            XCTAssertTrue((0...Int(Int32.max)).contains(saved.playCount), file.name)
            XCTAssertTrue((0...Int(Int32.max)).contains(saved.skipCount), file.name)
            XCTAssertTrue((0...100).contains(saved.rating), file.name)
            XCTAssertTrue((0...9_999).contains(saved.bpm ?? 0), file.name)
            XCTAssertTrue((0...100_000_000).contains(saved.sampleRate), file.name)
            XCTAssertTrue((0...10_000_000).contains(saved.bitrateKbps), file.name)
            XCTAssertTrue(saved.artworkWidth < 1_000_001 && saved.artworkHeight < 1_000_001, file.name)
            XCTAssertTrue(saved.durationSeconds.isFinite, file.name)
        }
    }
}
