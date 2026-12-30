import Foundation
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Tags of one song with hundreds of thousands of values, or with megabytes of text, held up a whole scan for minutes.
final class LongTagsTests: XCTestCase {
    private func little(_ number: Int) -> Data {
        Data((0..<4).map { UInt8(truncatingIfNeeded: number >> (8 * $0)) })
    }

    /// Monkey's Audio with one item in its tag.
    private func ape(_ key: String, _ value: Data) -> Data {
        var file = Data("MAC ".utf8)
        file.append(contentsOf: [0x96, 0x0F, 0, 0])
        for number in [52, 24, 0, 0, 1_000, 0, 0, 0, 0, 0, 0, 2_000, 294_912, 1_000, 3, 131_088, 44_100] { file.append(little(number)) }
        file.append(Data(count: 1_000))
        var item = little(value.count)
        item.append(little(0))
        item.append(Data(key.utf8))
        item.append(0)
        item.append(value)
        file.append(item)
        file.append(Data("APETAGEX".utf8))
        for number in [2_000, item.count + 32, 1, 0, 0, 0] { file.append(little(number)) }
        return file
    }

    private func flac(_ comments: [String]) -> Data {
        var tag = little(0)
        tag.append(little(comments.count))
        for comment in comments {
            tag.append(little(comment.utf8.count))
            tag.append(Data(comment.utf8))
        }
        var file = Data("fLaC".utf8)
        file.append(contentsOf: [0, 0, 0, 34, 0x10, 0, 0x10, 0, 0, 0, 0, 0, 0, 0, 0x0A, 0xC4, 0x42, 0xF0, 0, 0, 0xAC, 0x44])
        file.append(Data(count: 16))
        file.append(contentsOf: [0x84, UInt8(tag.count >> 16), UInt8(tag.count >> 8 & 0xFF), UInt8(tag.count & 0xFF)])
        file.append(tag)
        file.append(contentsOf: [0xFF, 0xF8, 0xC9, 0x18])
        file.append(Data(count: 500))
        return file
    }

    private func scan(_ file: Data, _ name: String) async throws -> Track {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-\(name)")
        try file.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let began = Date()
        let song = try MetadataIO.readTrack(at: url).track
        _ = FileOrganizer.previewOrganize(
            tracks: [song], rootDirectory: URL(fileURLWithPath: "/Music"), pattern: "%albumartist%/%album%/%track:02d% %title%"
        )
        let database = try LibraryDatabase(inMemory: true)
        try await database.upsertScannedTracks([song])
        XCTAssertLessThan(Date().timeIntervalSince(began), timeLimit(20), name)
        return song
    }

    func testCountlessValuesDoNotHoldUpTheScan() async throws {
        let names = Data((0..<400_000).map { "\($0)" }.joined(separator: "\0").utf8)
        let artists = try await scan(ape("Artist", names), "artists.ape")
        XCTAssertEqual(artists.artists.count, 10_000)
        XCTAssertEqual(artists.artists.first, "0")
        let own = try await scan(flac((0..<99_999).map { "Mine=\($0)" }), "own field.flac")
        XCTAssertEqual(own.customFields.first?.value.count, 10_000)
    }

    func testMegabytesOfTextDoNotHoldUpTheScan() async throws {
        let song = try await scan(ape("Title", Data(String(repeating: "Name ", count: 6_000_000).utf8)), "title.ape")
        XCTAssertTrue(song.title.hasPrefix("Name Name"))
        XCTAssertEqual(FileOrganizer.sanitizePathComponent(String(repeating: "Name ", count: 3_000)).utf8.count, 229)
        let loudness = try await scan(flac(["TITLE=Song", "REPLAYGAIN_TRACK_GAIN=" + String(repeating: "db", count: 6_000_000)]), "loudness.flac")
        XCTAssertEqual(loudness.title, "Song")
        XCTAssertNil(loudness.replayGainTrackDb)
    }

    /// The accent makes another character of the slash, but the system still ends the folder's name there.
    func testASlashWithAnAccentOpensNoFolder() {
        XCTAssertEqual(FileOrganizer.sanitizePathComponent("AC/\u{301}DC"), "AC_DC")
        XCTAssertEqual(FileOrganizer.sanitizePathComponent("e\u{301}t\u{e9}"), "e\u{301}t\u{e9}")
    }
}
