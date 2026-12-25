import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Other apps replace, cut, delete and rename songs while SonoKeep reads or writes them. Nothing may crash, the other songs
/// still arrive, and what the other app wrote is never overwritten with old contents.
///
/// `SONOKEEP_CHANGING_SECONDS` runs longer.
final class ChangingFilesTests: XCTestCase {
    private typealias Random = RandomTagTests.Random
    private var folder: URL!
    private var seconds: Double { ProcessInfo.processInfo.environment["SONOKEEP_CHANGING_SECONDS"].flatMap(Double.init) ?? 0.4 }

    override func setUpWithError() throws { folder = try TestAudioFixtures.makeTempDirectory(prefix: "ChangingFiles") }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func mp3(_ title: String, frames: Int = 1_000, fill: UInt8 = 0x55) throws -> Data {
        let frame = Data([0xFF, 0xFB, 0x90, 0x44]) + Data(repeating: fill, count: 413)
        let sound = (0..<frames).reduce(into: Data()) { data, _ in data.append(frame) }
        return try ID3TagCodec.writeMP3(originalData: sound, track: Track(filePath: "/a.mp3", title: title), artworks: [])
    }

    private func flac(_ title: String, fill: UInt8) throws -> Data {
        var info = Data([0x10, 0, 0x10, 0, 0, 0, 0, 0, 0, 0, 0x0A, 0xC4, 0x42, 0xF0, 0, 6, 0xBA, 0xA8])
        info.append(Data(count: 16))
        let plain = Data("fLaC".utf8) + Data([0x80, 0, 0, 34]) + info + Data([0xFF, 0xF8]) + Data(repeating: fill, count: 300_000)
        return try FLACVorbisCodec.writeFLACData(originalData: plain, track: Track(filePath: "/a.flac", title: title), artworks: [])
    }

    /// Another app changes the file between the moment SonoKeep has read it and the moment it writes.
    func testAWriteNeverReplacesWhatAnotherAppHasJustSaved() throws {
        let writer = SafeTagWriter(snapshotDirectory: folder.appendingPathComponent("Snapshots"), backupMode: .tagRegionOnly)
        for kind in ["mp3", "flac"] {
            func song(_ title: String, fill: UInt8) throws -> Data { kind == "mp3" ? try mp3(title, fill: fill) : try flac(title, fill: fill) }
            for change in ["replaced", "cut", "deleted", "renamed"] {
                let first = folder.appendingPathComponent("first \(change).\(kind)"), url = folder.appendingPathComponent("\(change).\(kind)")
                let moved = folder.appendingPathComponent("moved \(change).\(kind)")
                try song("First", fill: 1).write(to: first)
                try song("Old", fill: 1).write(to: url)
                let untouched = try Data(contentsOf: first)
                let other = try song("From the other app", fill: 2)
                let edits = [first, url].map { Track(filePath: $0.path, title: "Edited") }
                let isDone = Flag()
                XCTAssertThrowsError(try writer.writeTracks(edits, policy: .canWriteTags, operationName: "Edit", onTransactionPersisted: { transaction in
                    // The second song is prepared and will be written next.
                    guard transaction.snapshots.count == 2, isDone.setOnce() else { return }
                    switch change {
                    case "replaced": try? other.write(to: url, options: .atomic)
                    case "cut": truncate(url.path, 200_000)
                    case "deleted": try? FileManager.default.removeItem(at: url)
                    default: try? FileManager.default.moveItem(at: url, to: moved)
                    }
                }), "\(kind) \(change)")
                XCTAssertTrue(isDone.isSet)
                switch change {
                case "replaced": XCTAssertEqual(try Data(contentsOf: url), other, "\(kind): the other app's song stays")
                case "cut": XCTAssertEqual(try Data(contentsOf: url).count, 200_000, kind)
                case "deleted": XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "\(kind): a deleted song does not come back")
                default:
                    XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "\(kind): a renamed song is not there twice")
                    XCTAssertEqual(try MetadataIO.readTrack(at: moved).track.title, "Old")
                }
                XCTAssertEqual(try Data(contentsOf: first), untouched, "\(kind) \(change): the song written before is back as it was")
                let rest = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".") }
                XCTAssertEqual(rest, [], "\(kind) \(change)")
            }
        }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        /// True for the first caller only.
        func setOnce() -> Bool { lock.withLock { defer { value = true }; return !value } }
    }

    /// Reads and lists a folder without pause while another thread works on the songs in it.
    func testReadingWhileSongsAreReplacedCutDeletedAndRenamed() async throws {
        let long = try mp3("Long", frames: 3_000), short = try mp3("Short", frames: 30), other = try flac("Flac", fill: 3)
        let calm = folder.appendingPathComponent("Calm"), busy = folder.appendingPathComponent("Busy")
        for place in [calm, busy] { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
        for number in 0..<5 { try long.write(to: calm.appendingPathComponent("\(number).mp3")) }
        let stop = Flag()
        let worker = Thread {
            var random = Random(4)
            let fm = FileManager.default
            while !stop.isSet {
                let name = "\(random.below(4)).mp3", url = busy.appendingPathComponent(name)
                switch random.below(7) {
                case 0: try? short.write(to: url, options: .atomic)
                case 1: try? long.write(to: url)
                case 2: truncate(url.path, off_t(random.below(long.count)))
                case 3: try? fm.removeItem(at: url)
                case 4: try? other.write(to: url)
                case 5: rename(url.path, busy.appendingPathComponent("\(random.below(4)).mp3").path)
                default:
                    let away = busy.path + " away"
                    rename(busy.path, away)
                    rename(away, busy.path)
                }
            }
        }
        worker.start()
        defer { _ = stop.setOnce() }
        let source = LibrarySource(name: "Changing", rootPath: folder.path)
        let end = Date().addingTimeInterval(seconds)
        var rounds = 0
        while Date() < end || rounds < 3 {
            rounds += 1
            let urls = try await FolderWatcher.scanSource(source)
            XCTAssertEqual(urls.filter { $0.path.contains("/Calm/") }.count, 5)
            for url in urls {
                let track = try? MetadataIO.readTrack(at: url).track
                if url.path.contains("/Calm/") {
                    XCTAssertEqual(track?.title, "Long")
                    XCTAssertEqual(track?.isCorrupt, false)
                } else if let track, !track.title.isEmpty {
                    XCTAssertTrue(["Long", "Short", "Flac"].contains(track.title), track.title)
                }
                _ = MetadataIO.validateFileIntegrity(at: url)
            }
        }
    }

    /// Two apps edit the same song. SonoKeep either writes its edit into the newest file or refuses.
    func testWritingWhileAnotherAppSaves() throws {
        let url = folder.appendingPathComponent("song.mp3")
        let versions = try (0..<8).map { try mp3("Version \($0)", frames: 700 + $0 * 10, fill: UInt8($0 + 1)) }
        try versions[0].write(to: url)
        let writer = SafeTagWriter(snapshotDirectory: folder.appendingPathComponent("Snapshots"), backupMode: .tagRegionOnly)
        let end = Date().addingTimeInterval(seconds)
        var random = Random(9), refused = 0, written = 0, round = 0
        while Date() < end {
            round += 1
            let version = versions[random.below(8)]
            let saved = DispatchSemaphore(value: 0)
            let wait = UInt32(random.below(3_000))
            Thread.detachNewThread {
                usleep(wait)
                try? version.write(to: url, options: .atomic)
                saved.signal()
            }
            var edit = Track(filePath: url.path, title: "Edit \(round)")
            edit.comment = "Comment"
            do {
                try writer.writeTrack(edit, policy: .canWriteTags, operationName: "Edit")
                written += 1
            } catch {
                refused += 1
            }
            XCTAssertEqual(saved.wait(timeout: .now() + 10), .success)
            let track = try MetadataIO.readTrack(at: url).track
            XCTAssertFalse(track.isCorrupt)
            // The sound is of one version from its first to its last frame, and of one that was there.
            let data = try Data(contentsOf: url)
            let fill = data[data.count - 1]
            XCTAssertEqual(data.suffix(versions[Int(fill) - 1].count - 5_000), versions[Int(fill) - 1].suffix(versions[Int(fill) - 1].count - 5_000))
        }
        XCTAssertGreaterThan(written, 0)
    }

    /// Another app deletes the original at the moment the copy on the other drive is complete.
    func testTheCopyOnAnotherDriveStaysWhenTheOriginalIsGone() throws {
        final class Files: FileManager, @unchecked Sendable {
            var song: URL?
            var isTakenAway = false
            override func removeItem(at url: URL) throws {
                guard url == song else { return try super.removeItem(at: url) }
                if isTakenAway { try super.removeItem(at: url) }
                throw CocoaError(isTakenAway ? .fileNoSuchFile : .fileWriteNoPermission)
            }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepMove-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let song = folder.appendingPathComponent("a.flac"), copy = folder.appendingPathComponent("b.flac")
        let files = Files()
        files.song = song

        try Data("music".utf8).write(to: song)
        XCTAssertThrowsError(try FileOrganizer.moveItemSafely(from: song, to: copy, fileManager: files, acrossDrives: true))
        XCTAssertTrue(FileManager.default.fileExists(atPath: song.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path), "One song, not two")

        files.isTakenAway = true
        try FileOrganizer.moveItemSafely(from: song, to: copy, fileManager: files, acrossDrives: true)
        XCTAssertEqual(try Data(contentsOf: copy), Data("music".utf8))
    }
}
