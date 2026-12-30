import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// From the App Store, SonoKeep may only read after the next start what it kept a bookmark of.
@MainActor
final class KeptAccessTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepAccess-\(UUID().uuidString)", isDirectory: true).standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard (try? root.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)) != nil else {
            throw XCTSkip("Bookmarks are not available here")
        }
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func makeState() async -> AppState {
        let state = AppState(
            appDataDirectory: root.appendingPathComponent("Data"), inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()
        return state
    }

    private func writeSong(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try TestFixtures.writeTaggedWAV(to: url, title: url.lastPathComponent, durationSeconds: 0.05)
        return url
    }

    /// What the next start finds, and where each bookmark leads.
    private func kept() throws -> [String: String] {
        let file = root.appendingPathComponent("Data/kept-access.plist")
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return try PropertyListDecoder().decode([String: Data].self, from: data).mapValues { bookmark in
            var isStale = false
            return try URL(
                resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &isStale
            ).standardizedFileURL.path
        }
    }

    func testSongsDroppedOneByOneCanStillBeReadAfterTheNextStart() async throws {
        let state = await makeState()
        let inFolder = try writeSong("Music/in.wav"), first = try writeSong("Desktop/one.wav"), second = try writeSong("Desktop/two.wav")
        await state.addSource(url: root.appendingPathComponent("Music", isDirectory: true))
        await state.importDroppedURLs([first, inFolder], isMacAppStore: true)
        await state.importDroppedURLs([second], isMacAppStore: true)
        XCTAssertEqual(try kept(), [first.path: first.path, second.path: second.path], "the music folder has its own access")
    }

    func testSongsThatStayWhenTheirFolderIsRemovedCanStillBeRead() async throws {
        let state = await makeState()
        _ = try writeSong("Music/in.wav")
        let music = root.appendingPathComponent("Music", isDirectory: true)
        await state.addSource(url: music)
        await state.removeSource(try XCTUnwrap(state.sources.first), deleteTracks: false)
        XCTAssertEqual(state.allTracks.count, 1)
        XCTAssertEqual(try kept(), [music.path: music.path])
    }

    func testAFolderRemovedWithItsSongsIsForgotten() async throws {
        let state = await makeState()
        _ = try writeSong("Music/in.wav")
        await state.addSource(url: root.appendingPathComponent("Music", isDirectory: true))
        await state.removeSource(try XCTUnwrap(state.sources.first), deleteTracks: true)
        XCTAssertEqual(try kept(), [:])
    }
}
