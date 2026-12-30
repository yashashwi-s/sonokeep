import XCTest
@testable import SonoKeepCore

final class MixtapeLeavesNothingHalfDoneTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("Mixtape-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func song(_ name: String, title: String, artist: String) throws -> Track {
        let url = folder.appendingPathComponent(name)
        try Data("sound".utf8).write(to: url)
        return Track(filePath: url.path, format: .flac, durationSeconds: 60, title: title, artists: [artist])
    }

    func testLongTitlesInOtherScriptsAreCopiedToo() throws {
        let songs = try [
            song("1.flac", title: String(repeating: "交響曲", count: 40), artist: String(repeating: "管弦楽団", count: 30)),
            song("2.flac", title: String(repeating: "交響曲", count: 40), artist: String(repeating: "管弦楽団", count: 30)),
            song("3.flac", title: String(repeating: "Соната ", count: 20), artist: String(repeating: "Оркестр ", count: 12))
        ]
        let out = folder.appendingPathComponent("Out")
        let result = try DigitalMixtapeExporter.export(DigitalMixtapeRequest(title: "Tape", tracks: songs), into: out)
        XCTAssertEqual(result.skippedMissingFiles.map(\.reason), [])
        XCTAssertEqual(result.copiedTrackCount, 3)
        let names = try FileManager.default.contentsOfDirectory(atPath: result.exportedFolderURL.path)
        XCTAssertTrue(names.allSatisfy { $0.utf8.count <= 255 })
        XCTAssertEqual(names.filter { $0.hasSuffix(".flac") }.count, 3)
    }

    /// The name of the folder comes from the title or the playlist, and that can be in another script or in emoji too.
    func testALongTitleInAnotherScriptMakesAFolder() throws {
        let songs = try [song("1.flac", title: "One", artist: "Band")]
        for title in [String(repeating: "夏の夜の音楽", count: 20), String(repeating: "👨‍👩‍👧‍👦", count: 20)] {
            let out = folder.appendingPathComponent("Out")
            let result = try DigitalMixtapeExporter.export(DigitalMixtapeRequest(title: title, tracks: songs), into: out)
            XCTAssertEqual(result.copiedTrackCount, 1)
            XCTAssertLessThanOrEqual(result.exportedFolderURL.lastPathComponent.utf8.count, 255)
        }
    }

    func testAMixtapeThatFailsLeavesNoFolder() throws {
        let songs = try [song("1.flac", title: "One", artist: "Band"), song("2.flac", title: "Two", artist: "Band")]
        let out = folder.appendingPathComponent("Out")
        let request = DigitalMixtapeRequest(title: "Tape", tracks: songs)
        XCTAssertThrowsError(try DigitalMixtapeExporter.export(request, into: out) { index in
            // A folder where the playlist belongs: the last write fails.
            if index == 1 { try FileManager.default.createDirectory(at: out.appendingPathComponent("Tape/playlist.m3u8/x"), withIntermediateDirectories: true) }
        })
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path), [])
    }
}
