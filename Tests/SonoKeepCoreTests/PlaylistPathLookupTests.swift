import XCTest
@testable import SonoKeepCore

final class PlaylistPathLookupTests: XCTestCase {
    /// Paths in playlist files come in small letters, "Ä" too. A path that two songs share names neither.
    func testPlaylistPathsWithCapitalUmlautsAreFound() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("paths-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try LibraryDatabase(url: folder.appendingPathComponent("library.sqlite"))
        let songs = ["/Musik/Die Ärzte/Ölsardine.flac", "/Musik/A.flac", "/Musik/Twice.flac", "/musik/twice.flac"].map { Track(filePath: $0) }
            + (0..<900).map { Track(filePath: "/Musik/Viele/\($0).flac") }
        try await database.upsertTracks(songs)
        let paths = songs.map { $0.filePath.lowercased() } + ["", "/musik/none.flac"]
        let found = try await database.fetchTrackIDsByLowercasedPaths(paths)
        XCTAssertEqual(found.count, 902)
        XCTAssertEqual(found["/musik/die ärzte/ölsardine.flac"], songs[0].id)
        XCTAssertEqual(found["/musik/a.flac"], songs[1].id)
        XCTAssertNil(found["/musik/twice.flac"])
        await database.close()
    }

    /// What is found is what making every path small and comparing it finds.
    func testFindsWhatComparingEveryPathFinds() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("paths-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try LibraryDatabase(url: folder.appendingPathComponent("library.sqlite"))
        let names = ["Groß", "GROSS", "Café", "Cafe\u{301}", "CAFÉ", "\u{212A}ing", "king", "İstanbul", "ẞ", "１２", "12", "Ärzte", "a", "A", "1/2", "≠"]
        func path() -> String { "/M/\(names.randomElement()!)/\(Int.random(in: 0...30)) \(names.randomElement()!).flac" }
        let songs = (0..<1_500).map { _ in Track(filePath: path()) }
        try await database.upsertTracks(songs)
        var expected: [String: [UUID]] = [:]
        for song in try await database.fetchAllTracks() { expected[song.filePath.lowercased(), default: []].append(song.id) }
        let wanted = (0..<900).map { _ in path().lowercased() }
        let found = try await database.fetchTrackIDsByLowercasedPaths(wanted)
        XCTAssertFalse(found.isEmpty)
        for key in wanted { XCTAssertEqual(found[key], expected[key].flatMap { $0.count == 1 ? $0[0] : nil }, key) }
        await database.close()
    }
}
