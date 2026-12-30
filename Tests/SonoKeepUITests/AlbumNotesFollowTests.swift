import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Notes are kept under artist and album name. Correcting the name of an album made its note disappear.
@MainActor
final class AlbumNotesFollowTests: XCTestCase {
    private func library() async throws -> (AppState, [Track]) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepNotes-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = .neverModifyFiles
        let songs = (1...3).map { number in
            Track(filePath: "/Music/Album/\(number).flac", format: .flac, isLossless: true, title: "Song \(number)",
                  artists: ["Miles Davis"], album: "Knd of Blue", albumArtists: ["Miles Davis"], trackNumber: number)
        }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        _ = try await state.albumNotesStore.save(
            albumKey: LocalAlbumNotesStore.albumKey(for: songs[0]), albumTitle: "Knd of Blue", albumArtist: "Miles Davis",
            note: "Mono pressing", acquiredNote: "Berlin 2019"
        )
        return (state, songs)
    }

    private func renamed(_ songs: [Track], _ album: String) -> [Track] {
        songs.map { song in
            var song = song
            song.album = album
            return song
        }
    }

    func testTheNoteFollowsTheAlbumAndUndoTakesItBack() async throws {
        let (state, songs) = try await library()
        let new = renamed(songs, "Kind of Blue")
        let done = await state.commitTagEdits(updatedTracks: new, operationName: "Edit Album")
        XCTAssertTrue(done)
        let moved = await state.albumNotesStore.note(for: new[0])
        XCTAssertEqual(moved?.note, "Mono pressing")
        XCTAssertEqual(moved?.acquiredNote, "Berlin 2019")
        XCTAssertEqual(moved?.albumTitle, "Kind of Blue")
        let left = await state.albumNotesStore.note(for: songs[0])
        XCTAssertNil(left, "one album, one note")

        let transaction = try XCTUnwrap(state.tagTransactions.first)
        let undone = await state.restoreTagTransaction(transaction)
        XCTAssertTrue(undone)
        let back = await state.albumNotesStore.note(for: songs[0])
        XCTAssertEqual(back?.note, "Mono pressing")
    }

    /// The note was written on an iPhone whose clock is five minutes ahead. Its place under the wrong name is deleted later
    /// than that, so the note that Undo puts back there has to be later still.
    func testUndoKeepsTheNoteOfAPhoneWhoseClockRunsAhead() async throws {
        let (state, songs) = try await library()
        let key = LocalAlbumNotesStore.albumKey(for: songs[0])
        _ = try await state.albumNotesStore.save(
            albumKey: key, albumTitle: "Knd of Blue", albumArtist: "Miles Davis", note: "From the phone", updatedAt: Date().addingTimeInterval(300)
        )
        let done = await state.commitTagEdits(updatedTracks: renamed(songs, "Kind of Blue"), operationName: "Edit Album")
        XCTAssertTrue(done)
        let transaction = try XCTUnwrap(state.tagTransactions.first)
        let undone = await state.restoreTagTransaction(transaction)
        XCTAssertTrue(undone)
        let note = await state.albumNotesStore.note(forKey: key)
        let deletions = try await state.database.fetchSidecarTombstones()
        let deletion = try XCTUnwrap(deletions.first { $0.entityID == key.lowercased() })
        XCTAssertEqual(note?.note, "From the phone")
        XCTAssertGreaterThan(try XCTUnwrap(note).updatedAt, deletion.deletedAt)
    }

    func testTheNoteStaysUntilTheLastSongHasTheNewName() async throws {
        let (state, songs) = try await library()
        let new = renamed(songs, "Kind of Blue")
        _ = await state.commitTagEdits(updatedTracks: [new[0], new[1]], operationName: "Edit Album")
        let stays = await state.albumNotesStore.note(for: songs[2])
        XCTAssertEqual(stays?.note, "Mono pressing")
        _ = await state.commitTagEdits(updatedTracks: [new[2]], operationName: "Edit Album")
        let moved = await state.albumNotesStore.note(for: new[2])
        XCTAssertEqual(moved?.note, "Mono pressing")
    }

    func testAnAlbumWithANoteOfItsOwnKeepsIt() async throws {
        let (state, songs) = try await library()
        let new = renamed(songs, "Kind of Blue")
        _ = try await state.albumNotesStore.save(
            albumKey: LocalAlbumNotesStore.albumKey(for: new[0]), albumTitle: "Kind of Blue", albumArtist: "Miles Davis", note: "The right one"
        )
        _ = await state.commitTagEdits(updatedTracks: new, operationName: "Edit Album")
        let kept = await state.albumNotesStore.note(for: new[0])
        XCTAssertEqual(kept?.note, "The right one")
        let old = await state.albumNotesStore.note(for: songs[0])
        XCTAssertEqual(old?.note, "Mono pressing", "nothing is thrown away")
    }

    /// Two spellings of one album, each with a note: the note of one was replaced by the other and gone.
    func testNoNoteIsLostWhenTwoAlbumsBecomeOne() async throws {
        let (state, songs) = try await library()
        let others = (4...5).map { number in
            Track(filePath: "/Music/Other/\(number).flac", format: .flac, isLossless: true, title: "Song \(number)",
                  artists: ["Miles Davis"], album: "KOB", albumArtists: ["Miles Davis"], trackNumber: number)
        }
        try await state.database.upsertTracks(others)
        await state.reloadTracksFromDatabase()
        _ = try await state.albumNotesStore.save(
            albumKey: LocalAlbumNotesStore.albumKey(for: others[0]), albumTitle: "KOB", albumArtist: "Miles Davis", note: "From my aunt"
        )
        let done = await state.commitTagEdits(updatedTracks: renamed(songs + others, "Kind of Blue"), operationName: "Edit Album")
        XCTAssertTrue(done)
        let kept = await state.albumNotesStore.allNotes()
        XCTAssertEqual(Set(kept.map(\.note)), ["Mono pressing", "From my aunt"])

        let transaction = try XCTUnwrap(state.tagTransactions.first)
        let undone = await state.restoreTagTransaction(transaction)
        XCTAssertTrue(undone)
        let first = await state.albumNotesStore.note(for: songs[0]), second = await state.albumNotesStore.note(for: others[0])
        XCTAssertEqual(first?.note, "Mono pressing")
        XCTAssertEqual(second?.note, "From my aunt")
    }

    /// Two albums became one, and only the first had a note. After Undo it was often the note of the second.
    func testUndoTakesTheNoteBackToTheAlbumItCameFrom() async throws {
        let (state, songs) = try await library()
        let others = (4...6).map { number in
            Track(filePath: "/Music/Other/\(number).flac", format: .flac, isLossless: true, title: "Song \(number)",
                  artists: ["Miles Davis"], album: "KOB", albumArtists: ["Miles Davis"], trackNumber: number)
        }
        try await state.database.upsertTracks(others)
        await state.reloadTracksFromDatabase()
        // Both get a new name, and then only the first takes the name of the second, which is still there.
        for (edited, name) in [(songs + others, "Kind of Blue"), (songs, "KOB")] {
            let done = await state.commitTagEdits(updatedTracks: renamed(edited, name), operationName: "Edit Album")
            XCTAssertTrue(done)
            let there = await state.albumNotesStore.note(for: renamed(songs, name)[0])
            XCTAssertEqual(there?.note, "Mono pressing")
            let transaction = try XCTUnwrap(state.tagTransactions.first { !$0.isRestored })
            let undone = await state.restoreTagTransaction(transaction)
            XCTAssertTrue(undone)
            let all = await state.albumNotesStore.allNotes()
            XCTAssertEqual(all.map(\.albumTitle), ["Knd of Blue"])
        }
    }
}
