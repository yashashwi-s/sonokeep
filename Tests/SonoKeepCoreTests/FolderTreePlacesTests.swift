import XCTest
@testable import SonoKeepCore

final class FolderTreePlacesTests: XCTestCase {
    /// However a path names its folder, the song is counted in the same one.
    func testSongsOfOneFolderAreCountedTogether() {
        let source = LibrarySource(name: "Music", rootPath: "/M")
        let paths = [
            "/M/Café/1.flac", "/M/Cafe\u{301}/2.flac", "/M/Café//3.flac", "/M/B/../Café/4.flac", "/M/Café/./5.flac", "/M/Groß/6.flac", "/M/Gross/7.flac",
            "/M/8.flac", "/9.flac", "/Other/10.flac"
        ]
        let songs = (paths + paths).map { Track(sourceID: source.id, filePath: $0) }
        let roots = LibraryDatabase.buildFolderTree(from: songs, sources: [source])
        let music = roots.first { $0.path == "/M" }
        XCTAssertEqual(music?.trackCount, 16)
        XCTAssertEqual(music?.children.first { $0.name == "Café" }?.trackCount, 10)
        XCTAssertEqual(music?.children.first { $0.name == "Groß" }?.trackCount, 2)
        XCTAssertEqual(music?.children.first { $0.name == "Gross" }?.trackCount, 2)
        XCTAssertEqual(music?.children.count, 3)
        XCTAssertEqual(roots.first { $0.path == "/Other" }?.trackCount, 2)
    }
}
