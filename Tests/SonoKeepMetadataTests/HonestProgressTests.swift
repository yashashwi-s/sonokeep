import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// The numbers a page shows during a long job: they only grow, never pass the total and end on it, and the job can be stopped.
final class HonestProgressTests: XCTestCase {
    private final class Numbers: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Int] = []
        var all: [Int] { lock.withLock { items } }
        func add(_ number: Int) { lock.withLock { items.append(number) } }
    }

    private struct Stopped: Error {}

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepProgress-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder.resolvingSymlinksInPath()
    }

    func testFilesReachedThroughLinksCountOnce() async throws {
        let root = try makeFolder()
        let fm = FileManager.default
        let album = root.appendingPathComponent("Album", isDirectory: true)
        try fm.createDirectory(at: album, withIntermediateDirectories: true)
        for number in 0..<300 { try Data("a".utf8).write(to: album.appendingPathComponent("\(number).flac")) }
        try Data("text".utf8).write(to: album.appendingPathComponent("notes.txt"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("Favourite.flac"), withDestinationURL: album.appendingPathComponent("7.flac"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("Same album"), withDestinationURL: album)
        let source = LibrarySource(name: "Links", rootPath: root.path, filter: SourceFilter(followSymlinks: true))

        let numbers = Numbers()
        let found = try await FolderWatcher.scanSourceDetailed(source, isMacAppStore: false) { numbers.add($0) }
        XCTAssertEqual(found.supportedURLs.count, 300)
        XCTAssertEqual(Set(found.supportedURLs.map(\.path)).count, 300)
        XCTAssertEqual(numbers.all, numbers.all.sorted(), "The number never goes back")
        XCTAssertGreaterThan(numbers.all.count, 1)
        XCTAssertEqual(numbers.all.last, 300)

        do {
            _ = try await FolderWatcher.scanSourceDetailed(source, isMacAppStore: false) { _ in throw Stopped() }
            XCTFail("The search goes on after it was stopped")
        } catch is Stopped {}
    }

    func testReadingFilesForDuplicatesCountsEverySong() async throws {
        let root = try makeFolder()
        let tracks = try (0..<6).map { number -> Track in
            let file = root.appendingPathComponent("\(number).flac")
            // Every third file is gone, the others are the same.
            if number % 3 != 0 { try Data("same".utf8).write(to: file) }
            return Track(filePath: file.path, format: .flac)
        }
        let done = Numbers(), totals = Numbers()
        let result = await DuplicateFinder.findDuplicatesComputingMissing(tracks: tracks, method: .exactHash) {
            done.add($0)
            totals.add($1)
        }
        XCTAssertEqual(done.all, [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(Set(totals.all), [6])
        XCTAssertEqual(result.groups.count, 1)

        let stopped = Task { () -> (groups: [DuplicateGroup], enrichedTracks: [Track]) in
            while !Task.isCancelled { await Task.yield() }
            return await DuplicateFinder.findDuplicatesComputingMissing(tracks: tracks, method: .exactHash)
        }
        stopped.cancel()
        let rest = await stopped.value
        XCTAssertTrue(rest.groups.isEmpty, "Groups with songs missing are no result")
        XCTAssertEqual(rest.enrichedTracks.count, 6)
    }
}
