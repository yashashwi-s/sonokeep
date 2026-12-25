import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Sorts folders full of songs into new ones, with accidents, and moves them back. Whatever happens, no file may be lost.
///
/// `SONOKEEP_ORGANIZE_ROUNDS` runs more rounds.
final class RandomOrganizeTests: XCTestCase {
    private struct Stopped: Error {}
    private var root: URL!

    override func setUpWithError() throws {
        root = try TestAudioFixtures.makeTempDirectory(prefix: "RandomOrganize")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Path and content of every file below `folder`.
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

    func testOrganizingAndUndoNeverLoseAFile() throws {
        let names = ["Song", "song", "SONG", "a/b", "AC/DC", "...", ".hidden", "CON", "", " ", "日本語", "e\u{301}", "\u{E9}", "x\ny", "🎧", "1. Song", String(repeating: "long ", count: 80)]
        let rounds = ProcessInfo.processInfo.environment["SONOKEEP_ORGANIZE_ROUNDS"].flatMap(Int.init) ?? 60
        for round in 0..<rounds {
            var random = RandomTagTests.Random(round + 900)
            let folder = root.appendingPathComponent("\(round)")
            var tracks: [Track] = []
            for number in 0..<(1 + random.below(10)) {
                let place = folder.appendingPathComponent(["In", "in 2", "In/CD 1", "Artist/Album"][random.below(4)])
                try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
                let url = place.appendingPathComponent("\(number).\(["flac", "mp3"][random.below(2)])")
                try "song \(number)".write(to: url, atomically: true, encoding: .utf8)
                if random.chance(30) { try "lyrics \(number)".write(to: url.deletingPathExtension().appendingPathExtension("lrc"), atomically: true, encoding: .utf8) }
                if random.chance(30) { try "cover \(place.lastPathComponent)".write(to: place.appendingPathComponent("cover.jpg"), atomically: true, encoding: .utf8) }
                tracks.append(Track(filePath: url.path, format: .flac, title: names[random.below(names.count)], artists: [names[random.below(names.count)]],
                                    album: names[random.below(names.count)], trackNumber: random.chance(50) ? random.below(3) : nil))
            }
            let before = try files(in: folder)
            let pattern = ["%artist%/%album%/%track% %title%", "%title%", "Artist/%album%/%title%", "In/%title%"][random.below(4)]
            let moves = FileOrganizer.previewOrganize(tracks: tracks, rootDirectory: folder, pattern: pattern)
            let label = "round \(round), \(pattern)"

            // A song disappears between the preview and the move: nothing may have moved in the end.
            if random.chance(30), let victim = moves.last {
                let away = root.appendingPathComponent("away")
                try FileManager.default.moveItem(at: URL(fileURLWithPath: victim.sourcePath), to: away)
                XCTAssertThrowsError(try FileOrganizer.executeMoves(moves, removeEmptySourceDirs: true), label)
                try FileManager.default.createDirectory(at: URL(fileURLWithPath: victim.sourcePath).deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: away, to: URL(fileURLWithPath: victim.sourcePath))
                XCTAssertEqual(try files(in: folder), before, label)
            }

            // The user stops after any song: every file and every folder is as it was.
            if let stop = moves.indices.randomElement(using: &random) {
                let folders = try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted()
                XCTAssertThrowsError(try FileOrganizer.executeMoves(moves, removeEmptySourceDirs: true) { done, _ in
                    if done > stop { throw Stopped() }
                }, label) { XCTAssertTrue($0 is Stopped, "\(label): \($0)") }
                XCTAssertEqual(try files(in: folder), before, "\(label): stopped after \(stop + 1)")
                XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted(), folders, "\(label): folders")
            }

            var steps: [Int] = []
            let done = try FileOrganizer.executeMoves(moves, removeEmptySourceDirs: random.chance(50)) { done, total in
                XCTAssertEqual(total, moves.count, label)
                steps.append(done)
            }
            XCTAssertEqual(steps, Array(moves.indices.map { $0 + 1 }), label)
            XCTAssertEqual(try files(in: folder).values.sorted(), before.values.sorted(), "\(label): after the move")
            for move in moves { XCTAssertTrue(FileManager.default.fileExists(atPath: move.destinationPath), "\(label): \(move.destinationPath)") }

            // Somebody has put another file where a song came from. Everything else still goes back, and trying again
            // when the place is free finishes it.
            if random.chance(50), let blocked = done.randomElement(using: &random) {
                let place = URL(fileURLWithPath: blocked.sourcePath)
                guard !FileManager.default.fileExists(atPath: place.path) else { continue }
                try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
                try "in the way".write(to: place, atomically: true, encoding: .utf8)
                XCTAssertThrowsError(try FileOrganizer.undoMoves(done), label)
                let now = try files(in: folder)
                XCTAssertEqual(now.values.filter { $0 == "in the way" }.count, 1, label)
                let back = before.filter { now[$0.key] == $0.value }.count
                XCTAssertEqual(back, before.count - 1, "\(label): the other files are back")
                try FileManager.default.removeItem(at: place)
            }
            // A stopped undo loses nothing either, and doing it again finishes it.
            if done.count > 1 {
                let stop = 1 + random.below(done.count - 1)
                XCTAssertThrowsError(try FileOrganizer.undoMoves(done) { number, _ in if number >= stop { throw Stopped() } }, label)
                XCTAssertEqual(try files(in: folder).values.sorted(), before.values.sorted(), "\(label): undo stopped after \(stop)")
            }
            steps = []
            XCTAssertNoThrow(try FileOrganizer.undoMoves(done) { number, _ in steps.append(number) }, label)
            XCTAssertEqual(steps, Array(done.indices.map { $0 + 1 }), label)
            XCTAssertEqual(try files(in: folder), before, "\(label): after undo")
            if testRun?.failureCount ?? 0 > 0 { return }
        }
    }
}
