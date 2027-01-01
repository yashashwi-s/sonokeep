import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

/// What Auto-Tag for whole albums writes, with real files: all in one step, and one Undo takes it back.
@MainActor
final class AlbumTagWritingTests: XCTestCase {
    private var folder: URL!
    /// The app state does not keep it alive.
    private let undoManager = UndoManager()

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("AlbumTagWriting-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    /// Two albums with three songs each in the library and on disk, and everything found.
    private func found(_ policy: TagWritePolicy) async throws -> (AppState, AlbumTagSession, [Track]) {
        let songs = (0..<2).flatMap { AlbumTagService.songs(ofAlbum: $0, folder: folder.path) }.map { song in
            var song = song
            (song.format, song.genres, song.rating) = (.wav, ["Jazz"], 80)
            return song
        }
        for song in songs {
            try FileManager.default.createDirectory(at: URL(fileURLWithPath: song.filePath).deletingLastPathComponent(), withIntermediateDirectories: true)
            try TestFixtures.writeTaggedWAV(
                to: URL(fileURLWithPath: song.filePath), title: song.title, artist: "The Band", album: song.album, year: nil, trackNumber: song.trackNumber
            )
        }
        let state = AppState(appDataDirectory: folder.appendingPathComponent("AppData"), inMemory: true)
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = policy
        state.preferences.hasAnsweredFirstTagEditPrompt = true
        state.undoManager = undoManager
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        let session = AlbumTagService().session()
        await session.load(songs)
        session.search()
        await session.task?.value
        XCTAssertEqual(session.ticked.count, 2)
        return (state, session, songs)
    }

    private func until(_ what: String, _ isTrue: () async -> Bool) async {
        for _ in 0..<400 {
            if await isTrue() { return }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail(what)
    }

    func testReadOnlyKeepsTheFilesAndOneUndoTakesEverythingBack() async throws {
        let (state, session, songs) = try await found(.neverModifyFiles)
        let before = try songs.map { try Data(contentsOf: URL(fileURLWithPath: $0.filePath)) }
        // Loved while the window was open
        var loved = songs[0]
        loved.isLoved = true
        try await state.database.upsertTracks([loved])
        await state.reloadTracksFromDatabase()
        await session.apply(using: state)

        var rows = try await state.database.fetchTracks(ids: songs.map(\.id))
        XCTAssertEqual(Set(rows.map(\.title)), ["One", "Two", "Three"])
        XCTAssertEqual(Set(rows.map(\.year)), [1970])
        XCTAssertEqual(Set(rows.map(\.genres)), [["Jazz"]], "MusicBrainz named no genre, and the own one stays")
        XCTAssertEqual(Set(rows.map(\.rating)), [80])
        XCTAssertEqual(rows.filter(\.isLoved).map(\.id), [songs[0].id], "Loved meanwhile, and it stays")
        XCTAssertTrue(rows.allSatisfy { $0.hasFrontCover && $0.artworkHash?.isEmpty == false })
        XCTAssertEqual(try songs.map { try Data(contentsOf: URL(fileURLWithPath: $0.filePath)) }, before, "Read-only: no file is touched")
        XCTAssertEqual(state.tagTransactions.count, 1, "Both albums are one step")
        await until("The page shows that it is written") { session.albums.allSatisfy { $0.state == .applied && !$0.isTicked } }

        undoManager.undo()
        await until("One Undo takes back both albums") {
            let now = (try? await state.database.fetchTracks(ids: songs.map(\.id))) ?? []
            return now.count == songs.count && now.allSatisfy { $0.title.hasPrefix("Track ") && $0.year == nil && !$0.hasFrontCover }
        }
        rows = try await state.database.fetchTracks(ids: songs.map(\.id))
        XCTAssertEqual(rows.filter(\.isLoved).count, 1)
    }

    func testSafeTagWritingWritesTagsAndCoversAndUndoRestoresTheFiles() async throws {
        let (state, session, songs) = try await found(.canWriteTags)
        let left = songs[5]
        let second = try XCTUnwrap(session.albums.last)
        session.edit(second.id) { $0.plan?.setIncluded(false, song: left.id) }
        session.edit(second.id) { $0.plan?.setShared(.albumArtist, value: "The Other Band") }
        let untouched = try Data(contentsOf: URL(fileURLWithPath: left.filePath))
        await session.apply(using: state)

        func read(_ song: Track) throws -> (track: Track, pictures: [EmbeddedArtwork]) {
            let file = try MetadataIO.readTrack(at: URL(fileURLWithPath: song.filePath))
            return (file.track, file.artworks)
        }
        for (place, song) in songs.enumerated() where song.id != left.id {
            let file = try read(song)
            XCTAssertEqual(file.track.title, AlbumTagService.titles[place % 3])
            XCTAssertEqual(file.track.albumArtists, [place < 3 ? "The Band" : "The Other Band"])
            XCTAssertEqual(file.pictures.map(\.data), [AlbumTagService.picture])
        }
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: left.filePath)), untouched, "Left out")

        undoManager.undo()
        await until("One Undo restores every file") {
            songs.allSatisfy { song in (try? read(song)).map { $0.track.title.hasPrefix("Track ") && $0.pictures.isEmpty } ?? false }
        }
    }
}
