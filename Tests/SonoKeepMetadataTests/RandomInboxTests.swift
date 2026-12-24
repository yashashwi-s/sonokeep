import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Files downloads into the library and takes that back: several albums in one folder, one album in several folders,
/// with covers, logs and lyrics. Filing must work, lose nothing, keep lyrics beside their song, and be undone exactly.
///
/// `SONOKEEP_INBOX_ROUNDS` runs more rounds.
final class RandomInboxTests: XCTestCase {
    private func files(in folder: URL) throws -> [String: String] {
        var files: [String: String] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            let url = folder.appendingPathComponent(path)
            var isFolder: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
            if !isFolder.boolValue { files[path] = try String(contentsOf: url, encoding: .utf8) }
        }
        return files
    }

    func testFilingDownloadsLosesNothingAndCanBeUndone() throws {
        let root = try TestAudioFixtures.makeTempDirectory(prefix: "RandomInbox")
        defer { try? FileManager.default.removeItem(at: root) }
        let rounds = ProcessInfo.processInfo.environment["SONOKEEP_INBOX_ROUNDS"].flatMap(Int.init) ?? 60
        for round in 0..<rounds {
            var random = RandomTagTests.Random(round + 3_100)
            let home = root.appendingPathComponent("\(round)", isDirectory: true)
            let downloads = home.appendingPathComponent("Downloads", isDirectory: true)
            for number in 0..<(1 + random.below(9)) {
                let place = downloads.appendingPathComponent(["", "New", "New/CD 2", "More"][random.below(4)], isDirectory: true)
                try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
                let name = "\(["Ann", "Bob"][random.below(2)]) - \(["Red", "Blue"][random.below(2)]) - 0\(1 + random.below(3)) \(["One", "Two"][random.below(2)])"
                let song = place.appendingPathComponent("\(name).\(["flac", "mp3"][random.below(2)])")
                guard !FileManager.default.fileExists(atPath: song.path) else { continue }
                try "song \(number)".write(to: song, atomically: true, encoding: .utf8)
                for (ext, chance) in [("lrc", 20), ("txt", 20)] where random.chance(chance) {
                    try "words of \(name)".write(to: place.appendingPathComponent("\(name).\(ext)"), atomically: true, encoding: .utf8)
                }
                for extra in ["cover.jpg", "rip.log", "credits.txt"] where random.chance(20) {
                    try "\(extra) \(place.lastPathComponent)".write(to: place.appendingPathComponent(extra), atomically: true, encoding: .utf8)
                }
            }
            let before = try files(in: home)
            let library = home.appendingPathComponent("Library", isDirectory: true)
            let service = NewMusicInboxService()
            func scan() throws -> [InboxAlbumGroup] {
                try service.scan(watchFolders: [downloads], libraryRoot: library, organizePattern: "%albumartist%/%album%/%track:02d% %title%", existingLibraryTracks: []).albumGroups
            }
            var filings = 0
            if random.chance(50), let one = try scan().randomElement(using: &random) {
                XCTAssertNoThrow(try service.fileIntoLibrary(groups: [one], libraryRoot: library, organizePattern: "%albumartist%/%album%/%track:02d% %title%"), "round \(round), one album")
                filings += 1
            }
            let rest = try scan()
            if !rest.isEmpty {
                XCTAssertNoThrow(try service.fileIntoLibrary(groups: rest, libraryRoot: library, organizePattern: "%albumartist%/%album%/%track:02d% %title%"), "round \(round), all albums")
                filings += 1
            }
            let after = try files(in: home)
            XCTAssertEqual(after.values.sorted(), before.values.sorted(), "round \(round): after filing")
            for (path, content) in after where content.hasPrefix("song ") {
                XCTAssertTrue(path.hasPrefix("Library/"), "round \(round): \(path)")
            }
            for (path, content) in after where content.hasPrefix("words of ") {
                let parts = content.dropFirst("words of ".count).components(separatedBy: " - ")
                let album = "Library/\(parts[0])/\(parts[1])/"
                // The same song from two folders: the second copy of its lyrics may stay where it was.
                XCTAssertTrue(path.hasPrefix(album) || after.contains { $0.key.hasPrefix(album) && $0.value == content },
                              "round \(round): \(content) is at \(path)")
            }
            for _ in 0..<filings { XCTAssertNoThrow(try service.undoLastFiling(), "round \(round)") }
            XCTAssertEqual(try files(in: home), before, "round \(round): after undo")
        }
    }
}
