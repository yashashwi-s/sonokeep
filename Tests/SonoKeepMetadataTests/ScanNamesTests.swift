import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Names in other scripts, links and hidden places, as a scan and the search for duplicates see them.
final class ScanNamesTests: XCTestCase {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepScanNames-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func write(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: url)
    }

    func testAnExcludedFolderIsExcludedInEverySpelling() {
        for (typed, onDisk) in [("Café", "Cafe\u{301}"), ("Cafe\u{301}", "Café"), ("가나", "가나".decomposedStringWithCanonicalMapping)] {
            let filter = SourceFilter(excludePatterns: ["*/\(typed)/*"])
            XCTAssertFalse(filter.matchesPath("/Music/\(onDisk)/a.mp3"), typed)
            XCTAssertTrue(ExcludePatterns(filter).matches("/Music/\(onDisk)/a.mp3"), typed)
        }
    }

    func testAFolderBehindALinkListsEachSongOnce() async throws {
        let root = try folder()
        try write(root.appendingPathComponent("real/Music/song.mp3"))
        let real = root.appendingPathComponent("real")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: real)
        try FileManager.default.createSymbolicLink(at: real.appendingPathComponent("Music/again"), withDestinationURL: real.appendingPathComponent("Music"))
        let source = LibrarySource(name: "Music", rootPath: root.path + "/link/Music", filter: SourceFilter(followSymlinks: true))
        let expected = [root.path + "/link/Music/song.mp3"]
        let found = try await FolderWatcher.scanSource(source).map(\.path)
        XCTAssertEqual(found, expected)
        XCTAssertEqual(Array(FolderWatcher.snapshotSource(source).keys), expected)
        // The system names a changed file by its real path.
        let alias = FolderWatcher.RootAlias(URL(fileURLWithPath: source.rootPath))
        XCTAssertEqual(alias.asListed(real.appendingPathComponent("Music/song.mp3")).path, expected[0])
        XCTAssertEqual(alias.asListed(root.appendingPathComponent("real/Musical/x.mp3")).path, root.path + "/real/Musical/x.mp3")
    }

    func testFilesInHiddenFoldersAndPackagesAreNotAddedByEvents() async throws {
        let root = try folder()
        var paths = ["Album/a.wav", ".stversions/b.wav", "Album/.cache/deep/c.wav"]
        #if os(macOS)
        paths.append("Mix.app/Contents/d.wav")
        #endif
        for path in paths { try write(root.appendingPathComponent(path)) }
        let source = LibrarySource(name: "Music", rootPath: root.path)
        var hidden = FolderWatcher.HiddenPlaces(root: root, filter: source.filter)
        let listed = try await FolderWatcher.scanSource(source).map(\.path)
        XCTAssertEqual(listed, [root.path + "/Album/a.wav"])
        XCTAssertEqual(paths.map { root.path + "/" + $0 }.filter { !hidden.contain($0) }, listed)
        XCTAssertFalse(hidden.contain(root.path + "/e.wav"))
    }

    func testDifferentSongsAreNoDuplicatesInAnyScript() {
        func song(_ title: String, _ number: Int? = nil, album: String = "Album") -> Track {
            Track(filePath: "/\(UUID().uuidString).mp3", format: .mp3, durationSeconds: 200, title: title, artists: ["X"], album: album, trackNumber: number)
        }
        func groups(_ songs: Track...) -> Int { DuplicateFinder.findDuplicates(tracks: songs, method: .tags).count }
        for (one, other) in [("ハハ", "パパ"), ("काला", "कोलू"), ("ไก่", "ไกี"), ("かき", "がぎ")] {
            XCTAssertEqual(groups(song(one), song(other)), 0, "\(one) \(other)")
        }
        for (one, other) in [("Été", "ete"), ("Caf\u{e9}", "Cafe\u{301}"), ("Song (Remastered 2011)", "Song"), ("ё", "е"), ("が", "か\u{3099}")] {
            XCTAssertEqual(groups(song(one), song(other)), 1, "\(one) \(other)")
        }
        XCTAssertEqual(groups(song("Allegro", 1), song("Allegro", 4)), 0, "two movements of one album")
        XCTAssertEqual(groups(song("Allegro", 1), song("Allegro", 1)), 1)
        XCTAssertEqual(groups(song("Allegro", 1), song("Allegro", 4, album: "Best of")), 1)
        XCTAssertEqual(groups(song("Allegro", 1), song("Allegro", 4), song("Allegro", 1), song("Allegro", 4)), 2)
    }
}
