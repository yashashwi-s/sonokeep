import AppKit
import UniformTypeIdentifiers
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Songs that are dragged, dropped, found by name or moved, and the way back with Undo and Redo.
@MainActor
final class SongHandlingTests: XCTestCase {
    private typealias Table = AppKitTrackTableRepresentable.Coordinator
    private let (a, b, c, d) = (UUID(), UUID(), UUID(), UUID())

    private func library(_ tracks: [Track]) async throws -> AppState {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepSongs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()
        return state
    }

    // MARK: Changing the order of a playlist

    func testOnlyTheDraggedCopyOfASongMoves() {
        XCTAssertEqual(Table.reordered([a, b, a, c], shown: [a, b, a, c], moving: [2], to: 4), [a, b, c, a])
        XCTAssertEqual(Table.reordered([a, b, a, c], shown: [a, b, a, c], moving: [0], to: 2), [b, a, a, c])
    }

    func testSeveralSongsKeepTheirOrder() {
        XCTAssertEqual(Table.reordered([a, b, c, d], shown: [a, b, c, d], moving: [0, 2], to: 4), [b, d, a, c])
        XCTAssertEqual(Table.reordered([a, b, c, d], shown: [a, b, c, d], moving: [1, 3], to: 0), [b, d, a, c])
        XCTAssertEqual(Table.reordered([a, b, c, d], shown: [a, b, c, d], moving: [1], to: 1), [a, b, c, d])
    }

    func testSongsTheTableDoesNotShowStayInThePlaylist() {
        XCTAssertEqual(Table.reordered([a, b, c, d], shown: [a, c, d], moving: [2], to: 1), [a, b, d, c])
        XCTAssertNil(Table.reordered([a, b], shown: [a, c], moving: [0], to: 2), "another list than the playlist")
    }

    // MARK: Finding a song by its name

    func testTheFirstLineOfATypedName() async throws {
        let titles = ["Zebra", "Éclair", "The Wall", "Echo", "Wall of Sound"]
        let state = try await library(titles.enumerated().map { index, title in
            Track(filePath: "/Records/\(index).flac", title: title, artists: ["Artist \(9 - index)"], album: "Album")
        })
        let store = state.virtualizedTrackStore
        for (typed, expected) in [("ecl", "Éclair"), ("the w", "The Wall"), ("wall", "Wall of Sound"), ("Z", "Zebra")] {
            let sort = TrackSortSpec(field: "title", ascending: true)
            let line = try await store.rowIndex(startingWith: typed, sort: sort, query: "", sourceID: nil, virtualTags: [])
            let row = try XCTUnwrap(line, typed)
            let page = try await store.fetchPage(offset: row, limit: 1, sort: sort, query: "", sourceID: nil, virtualTags: [])
            XCTAssertEqual(page.first?.title, expected, typed)
            XCTAssertEqual(page.first?.filePath.hasPrefix("/Records/"), true)
        }
        let byArtist = TrackSortSpec(field: "artist", ascending: true)
        let artist = try await store.rowIndex(startingWith: "artist 7", sort: byArtist, query: "", sourceID: nil, virtualTags: [])
        XCTAssertEqual(artist, 2)
        let nothing = try await store.rowIndex(startingWith: "xylo", sort: byArtist, query: "", sourceID: nil, virtualTags: [])
        XCTAssertNil(nothing)
    }

    // MARK: Undo and Redo

    func testAPlaylistMovesIntoAFolderAndBack() async throws {
        let state = try await library([])
        let undo = UndoManager()
        await state.createPlaylistFolder(name: "Evenings")
        await state.createManualPlaylist(name: "Slow")
        state.undoManager = undo
        let folder = try XCTUnwrap(state.playlistFolders.first?.id), playlist = try XCTUnwrap(state.manualPlaylists.first?.id)
        func place() -> UUID? { state.manualPlaylists.first { $0.id == playlist }?.folderID }
        await state.moveManualPlaylist(id: playlist, toFolder: folder)
        XCTAssertEqual(place(), folder)
        undo.undo()
        let isBack = await eventually { place() == nil }
        XCTAssertTrue(isBack)
        undo.redo()
        let isThere = await eventually { place() == folder }
        XCTAssertTrue(isThere)
    }

    func testAQueueEditCanBeUndoneAndRedoneFromTheEditMenu() async throws {
        let songs = MacRobot.songs(4)
        let state = try await library(songs)
        let undo = UndoManager()
        state.undoManager = undo
        state.appendToQueue(songs)
        let full = state.queueTrackIDs
        await Task.yield()
        undo.removeAllActions()
        state.removeQueueItem(at: 1)
        let shorter = state.queueTrackIDs
        XCTAssertEqual(shorter.count, 3)
        for _ in 0..<2 {
            undo.undo()
            let isFull = await eventually { state.queueTrackIDs == full }
            XCTAssertTrue(isFull)
            XCTAssertTrue(undo.canRedo)
            undo.redo()
            let isShorter = await eventually { state.queueTrackIDs == shorter }
            XCTAssertTrue(isShorter)
        }
    }

    // MARK: Drops

    func testDroppedSongsAlbumsAndFilesAreRead() async throws {
        let songs = MacRobot.songs(4, albums: 2)
        let state = try await library(songs)
        let row = NSItemProvider()
        let id = songs[3].id.uuidString
        row.registerDataRepresentation(forTypeIdentifier: UTType.sonoKeepTrackID.identifier, visibility: .all) { done in
            done(Data(id.utf8), nil)
            return nil
        }
        let album = AlbumDragPayload.text(title: "Album 0000", artist: "", trackIDs: [songs[0].id, songs[1].id], representativeTrackID: nil)
        let file = URL(fileURLWithPath: "/Records/new.flac")
        let dropped = await DroppedSongs(
            [row, NSItemProvider(object: album as NSString), NSItemProvider(object: file as NSURL), NSItemProvider(object: "just words" as NSString)], in: state
        )
        XCTAssertEqual(dropped.songs, [songs[3].id, songs[0].id, songs[1].id])
        XCTAssertEqual(dropped.files.map(\.path), ["/Records/new.flac"])
    }
}
