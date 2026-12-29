import Foundation
import XCTest
@testable import SonoKeep

/// Songs dropped on the app come as copies in a folder of the app, or as the file itself. After the import only the copies go.
final class MobileDroppedFilesTests: XCTestCase {
    func testTidyingUpAfterADropDeletesOnlyTheCopies() throws {
        let files = FileManager.default
        let staging = files.temporaryDirectory.appendingPathComponent("SonoKeepDroppedAudio", isDirectory: true)
        let own = files.temporaryDirectory.appendingPathComponent("dropped-\(UUID().uuidString)", isDirectory: true)
        // A folder whose name only begins like that of the copies.
        let namesake = files.temporaryDirectory.appendingPathComponent("SonoKeepDroppedAudio-\(UUID().uuidString)", isDirectory: true)
        let batch = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let other = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { for folder in [own, namesake, batch, other] { try? files.removeItem(at: folder) } }
        for folder in [own, namesake, batch, other] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in ["Song.flac", "Beside it.flac"] { try Data("music".utf8).write(to: folder.appendingPathComponent(name)) }
        }
        // A way through the folder of the copies that ends in the folder of the user.
        let around = batch.appendingPathComponent("../../\(own.lastPathComponent)/Song.flac")
        MobileAudioDropHelper.cleanupStagedDropURLs([
            own.appendingPathComponent("Song.flac"), namesake.appendingPathComponent("Song.flac"), around,
            batch.appendingPathComponent("Song.flac"), URL(string: "https://example.com/SonoKeepDroppedAudio/a/Song.flac")!,
        ])
        for folder in [own, namesake] {
            XCTAssertEqual(try files.contentsOfDirectory(atPath: folder.path).sorted(), ["Beside it.flac", "Song.flac"], "the user's own songs")
        }
        XCTAssertFalse(files.fileExists(atPath: batch.path), "the copies would take space for ever")
        XCTAssertTrue(files.fileExists(atPath: other.path), "another drop is still being imported")

        // A song dropped right into the folder of the copies must not take all other drops with it.
        MobileAudioDropHelper.cleanupStagedDropURLs([staging.appendingPathComponent("Song.flac")])
        XCTAssertTrue(files.fileExists(atPath: other.appendingPathComponent("Song.flac").path))
    }
}
