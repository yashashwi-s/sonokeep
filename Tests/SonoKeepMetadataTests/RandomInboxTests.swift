import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Files downloads into the library and takes that back: several albums in one folder, one album in several folders,
/// with covers, logs and lyrics. Filing must work, lose nothing, keep lyrics beside their song, and be undone exactly.
///
/// `SONOKEEP_INBOX_ROUNDS` runs more rounds.
final class RandomInboxTests: XCTestCase {
    private struct Stopped: Error {}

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
                // The user stops the filing after any song: every file and every folder is as it was, with nothing to undo.
                let now = try files(in: home), folders = try FileManager.default.subpathsOfDirectory(atPath: home.path).sorted()
                let stop = 1 + random.below(rest.reduce(0) { $0 + $1.trackCount })
                var steps: [Int] = []
                XCTAssertThrowsError(try service.fileIntoLibrary(groups: rest, libraryRoot: library, organizePattern: "%albumartist%/%album%/%track:02d% %title%") { done, _ in
                    steps.append(done)
                    if done >= stop { throw Stopped() }
                }, "round \(round), stopped") { XCTAssertTrue($0 is Stopped, "round \(round): \($0)") }
                XCTAssertEqual(steps, Array(1...stop), "round \(round)")
                XCTAssertEqual(try files(in: home), now, "round \(round): stopped after \(stop)")
                XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: home.path).sorted(), folders, "round \(round): folders")
                XCTAssertEqual(service.undoStackCount, filings, "round \(round)")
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

    /// The app ends in the middle of a filing, by a crash or a power cut. The next start still knows the way back.
    func testAFilingThatWasCutOffCanBeUndone() throws {
        let root = try TestAudioFixtures.makeTempDirectory(prefix: "InboxCutOff")
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home", isDirectory: true), frozen = root.appendingPathComponent("frozen", isDirectory: true)
        let downloads = home.appendingPathComponent("Downloads", isDirectory: true)
        let library = home.appendingPathComponent("Library", isDirectory: true)
        let journal = home.appendingPathComponent("journal.json"), pattern = "%albumartist%/%album%/%track:02d% %title%"
        for stop in 1...4 {
            for folder in [downloads, library] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            for (album, titles) in [("Red", ["One", "Two"]), ("Blue", ["Three", "Four"])] {
                for (index, title) in titles.enumerated() {
                    let name = "Ann - \(album) - 0\(index + 1) \(title)"
                    try "song \(title)".write(to: downloads.appendingPathComponent("\(name).flac"), atomically: true, encoding: .utf8)
                    try "words of \(title)".write(to: downloads.appendingPathComponent("\(name).lrc"), atomically: true, encoding: .utf8)
                }
            }
            let before = try files(in: downloads)
            let service = NewMusicInboxService(journalURL: journal)
            let groups = try service.scan(
                watchFolders: [downloads], libraryRoot: library, organizePattern: pattern, existingLibraryTracks: []
            ).albumGroups
            XCTAssertThrowsError(try service.fileIntoLibrary(groups: groups, libraryRoot: library, organizePattern: pattern, library: "here") { done, _ in
                guard done == stop else { return }
                // What the drive holds at this moment is all that is left after a power cut.
                try FileManager.default.copyItem(at: home, to: frozen)
                throw Stopped()
            })
            XCTAssertNil(NewMusicInboxService(journalURL: journal).lastFiling(inLibrary: "here"), "it was taken back, so nothing is left to undo")
            try FileManager.default.removeItem(at: home)
            try FileManager.default.moveItem(at: frozen, to: home)
            XCTAssertNotEqual(try files(in: downloads), before, "\(stop)")

            let next = NewMusicInboxService(journalURL: journal)
            let undone = try next.undoLastFiling()
            XCTAssertEqual(undone.flatMap(\.filedTracks).count, stop, "only songs that had moved")
            XCTAssertEqual(try files(in: downloads), before, "\(stop)")
            XCTAssertEqual(try files(in: library), [:], "\(stop)")
            XCTAssertNil(NewMusicInboxService(journalURL: journal).lastFiling(inLibrary: "here"))
            try FileManager.default.removeItem(at: home)
        }
    }

    /// Two albums are filed and stopped during the second one, while something new lies in the old place of the first song.
    func testASongThatCannotGoBackIsReported() throws {
        let root = try TestAudioFixtures.makeTempDirectory(prefix: "InboxBlocked")
        defer { try? FileManager.default.removeItem(at: root) }
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true), library = root.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        for name in ["Ann - Red - 01 One", "Ann - Red - 02 Two", "Bob - Blue - 01 One", "Bob - Blue - 02 Two"] {
            try name.write(to: downloads.appendingPathComponent("\(name).mp3"), atomically: true, encoding: .utf8)
        }
        let before = try files(in: downloads)
        let service = NewMusicInboxService(), pattern = "%albumartist%/%album%/%track:02d% %title%"
        let groups = try service.scan(watchFolders: [downloads], libraryRoot: library, organizePattern: pattern, existingLibraryTracks: []).albumGroups
        XCTAssertEqual(groups.count, 2)
        let blocked = try XCTUnwrap(groups.first?.tracks.first?.track.filePath)
        XCTAssertThrowsError(try service.fileIntoLibrary(groups: groups, libraryRoot: library, organizePattern: pattern, library: "here") { done, _ in
            guard done == 3 else { return }
            try "new".write(toFile: blocked, atomically: true, encoding: .utf8)
            throw Stopped()
        }) { error in
            let failures = (error as? FileOrganizerRollbackError)?.rollbackFailures ?? []
            XCTAssertEqual(failures.count, 1, "\(error)")
            XCTAssertTrue(failures.first?.contains(URL(fileURLWithPath: blocked).lastPathComponent) == true, "\(failures)")
        }
        // The new file is untouched, the song is still in the library, the other three are back.
        var expected = before
        expected[URL(fileURLWithPath: blocked).lastPathComponent] = "new"
        XCTAssertEqual(try files(in: downloads), expected)
        XCTAssertEqual(try files(in: library).count, 1)
    }

    /// Archives with wrong numbers in them, also the large ones of archives above 4 GB, must be refused, never crash.
    func testDamagedArchivesAreRefused() throws {
        let root = try TestAudioFixtures.makeTempDirectory(prefix: "DamagedZip")
        defer { try? FileManager.default.removeItem(at: root) }
        func number(_ value: UInt64, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> UInt64($0 * 8)) }) }
        /// One stored file "a.txt" with every size and position in the wide fields.
        func archive(size: UInt64 = 5, header: UInt64 = 0, directory: UInt64? = nil, directorySize: UInt64? = nil, end: UInt64? = nil) -> Data {
            let body = Data("hello".utf8), name = Data("a.txt".utf8)
            let crc = number(UInt64(PureSwiftZipExtractor.crc32(body)), 4)
            var zip = number(0x04034b50, 4) + Data(count: 10) + crc + number(5, 4) + number(5, 4) + number(5, 2) + number(0, 2) + name + body
            let start = UInt64(zip.count)
            let wide = number(1, 2) + number(24, 2) + number(5, 8) + number(size, 8) + number(header, 8)
            zip += number(0x02014b50, 4) + Data(count: 12) + crc + number(0xFFFF_FFFF, 4) + number(0xFFFF_FFFF, 4) + number(5, 2)
            zip += number(UInt64(wide.count), 2) + Data(count: 10) + number(0xFFFF_FFFF, 4) + name + wide
            let wideEnd = UInt64(zip.count)
            zip += number(0x06064b50, 4) + number(44, 8) + Data(count: 12) + number(1, 8) + number(1, 8)
            zip += number(directorySize ?? wideEnd - start, 8) + number(directory ?? start, 8)
            zip += number(0x07064b50, 4) + number(0, 4) + number(end ?? wideEnd, 8) + number(1, 4)
            zip += number(0x06054b50, 4) + Data(count: 4) + number(0xFFFF, 2) + number(0xFFFF, 2) + number(0xFFFF_FFFF, 4) + number(0xFFFF_FFFF, 4) + number(0, 2)
            return zip
        }
        func extract(_ data: Data, _ name: String) throws -> Int {
            try PureSwiftZipExtractor.extract(archiveData: data, archiveURL: root.appendingPathComponent("x.zip"), to: root.appendingPathComponent(name)).extractedFiles.count
        }
        XCTAssertEqual(try extract(archive(), "good"), 1)
        let huge = UInt64(Int.max)
        for value in [huge, huge - 20, huge - 60, .max, 1 << 40] {
            XCTAssertThrowsError(try extract(archive(size: value), "size"))
            XCTAssertThrowsError(try extract(archive(header: value), "header"))
            XCTAssertThrowsError(try extract(archive(directory: value), "directory"))
            XCTAssertThrowsError(try extract(archive(directorySize: value), "directory size"))
            XCTAssertThrowsError(try extract(archive(directory: value, directorySize: value), "both"))
            XCTAssertThrowsError(try extract(archive(end: value), "end"))
        }
        let good = archive()
        var random = RandomTagTests.Random(77)
        let rounds = ProcessInfo.processInfo.environment["SONOKEEP_INBOX_ROUNDS"].flatMap(Int.init) ?? 300
        for _ in 0..<rounds {
            var damaged = good
            for _ in 0..<(1 + random.below(6)) { damaged[random.below(damaged.count)] = [0, 0xFF, 0x7F, UInt8(random.below(256))][random.below(4)] }
            if random.chance(20) { damaged = damaged.prefix(random.below(damaged.count)) + damaged.suffix(random.below(120)) }
            _ = try? extract(Data(damaged), "random")
        }
    }
}
