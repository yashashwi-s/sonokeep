import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// An undo that is stopped in the middle: files that went back already return, and it can be done again.
final class StoppedUndoTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepStoppedUndo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func everything(in name: String) -> Set<String> {
        Set((try? FileManager.default.subpathsOfDirectory(atPath: folder.appendingPathComponent(name).path)) ?? [])
    }

    private func songs(_ count: Int, in place: String) throws -> [Track] {
        let album = folder.appendingPathComponent(place, isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        return try (1...count).map { number in
            let url = album.appendingPathComponent("\(number).wav")
            try Data("song \(number)".utf8).write(to: url)
            return Track(filePath: url.path, format: .wav, durationSeconds: 1, title: "Song \(number)", artists: ["A"], album: "One")
        }
    }

    func testAStoppedUndoOfAMovePutsTheFilesBackWhereTheyWere() throws {
        let tracks = try songs(4, in: "Old/Artist/Album")
        let moves = tracks.map { track in
            FileMoveRecord(
                trackID: track.id, sourcePath: track.filePath,
                destinationPath: folder.appendingPathComponent("New/\(URL(fileURLWithPath: track.filePath).lastPathComponent)").path
            )
        }
        _ = try FileOrganizer.executeMoves(moves, policy: .canWriteTags)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Old"))
        let id = UUID()
        let edit = TagEditTransaction(
            id: id, operationName: "Move",
            snapshots: tracks.map { TagSnapshot(transactionID: id, trackID: $0.id, filePath: $0.filePath, operationName: "Move", previousTrack: $0) },
            fileMoves: moves
        )
        let writer = SafeTagWriter(snapshotDirectory: folder.appendingPathComponent("Snapshots", isDirectory: true))
        let moved = everything(in: "New")
        XCTAssertEqual(moved.count, 4)

        XCTAssertThrowsError(try writer.restoreTransactionCollectingErrors(edit, policy: .canWriteTags) { done, _ in
            if done == 2 { throw CancellationError() }
        }) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertEqual(everything(in: "New"), moved)
        XCTAssertEqual(everything(in: "Old"), [], "No empty folders stay behind")

        final class Heard: @unchecked Sendable { var counts: [[Int]] = [] }
        let heard = Heard()
        let result = try writer.restoreTransactionCollectingErrors(edit, policy: .canWriteTags) { heard.counts.append([$0, $1]) }
        XCTAssertEqual(result.errors, [])
        XCTAssertEqual(heard.counts.first, [0, 4])
        XCTAssertEqual(heard.counts.last, [4, 4])
        XCTAssertEqual(heard.counts.map { $0[0] }, heard.counts.map { $0[0] }.sorted(), "It only goes up")
        for track in tracks { XCTAssertTrue(FileManager.default.fileExists(atPath: track.filePath)) }
    }

    func testAStoppedUndoOfAFilingLeavesTheAlbumsInTheLibrary() throws {
        let service = NewMusicInboxService()
        let inbox = folder.appendingPathComponent("Inbox"), music = folder.appendingPathComponent("Music")
        let items = try songs(3, in: "Inbox/One").map { track -> InboxTrackItem in
            let url = URL(fileURLWithPath: track.filePath)
            return InboxTrackItem(track: track, sourceURL: url, proposedDestinationURL: url)
        }
        try Data("cover".utf8).write(to: inbox.appendingPathComponent("One/cover.jpg"))
        let groups = [InboxAlbumGroup(
            artist: "A", album: "One", sourceDirectory: inbox.appendingPathComponent("One"), tracks: items,
            sidecarArtworkURLs: [inbox.appendingPathComponent("One/cover.jpg")]
        )]
        try service.fileIntoLibrary(groups: groups, libraryRoot: music, removeEmptySourceDirs: true)
        let filed = everything(in: "Music"), left = everything(in: "Inbox")
        let fileCount = 4

        for stop in 0..<fileCount {
            XCTAssertThrowsError(try service.undoLastFiling { done, _ in
                if done == stop { throw CancellationError() }
            }) { XCTAssertTrue($0 is CancellationError, "\($0)") }
            XCTAssertEqual(everything(in: "Music"), filed, "stopped at \(stop)")
            XCTAssertEqual(everything(in: "Inbox"), left, "stopped at \(stop)")
        }

        var last: [Int] = []
        let undone = try service.undoLastFiling { last = [$0, $1] }
        XCTAssertEqual(undone.count, groups.count)
        XCTAssertEqual(last, [fileCount, fileCount])
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.appendingPathComponent("One/cover.jpg").path))
        XCTAssertEqual(everything(in: "Inbox").filter { $0.hasSuffix(".wav") }.count, 3)
    }
}
