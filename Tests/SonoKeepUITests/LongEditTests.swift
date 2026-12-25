import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// One edit of very many songs is worked out away from the main thread. The app can be used meanwhile, and what happens
/// then has to stay.
@MainActor
final class LongEditTests: XCTestCase {
    private func library(_ count: Int = 600) async throws -> (state: AppState, songs: [Track]) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepLongEdit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = .neverModifyFiles
        state.preferences.hasAnsweredFirstTagEditPrompt = true
        let songs = (0..<count).map {
            Track(filePath: "/Music/\($0).flac", format: .flac, isLossless: true, title: "Song \($0)", artists: ["Artist"],
                  album: "Album", albumArtists: ["Artist"], genres: ["Old"], trackNumber: $0 + 1)
        }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        return (state, songs)
    }

    private func genreDraft(_ songs: [Track]) -> InspectorTagsDraftSnapshot {
        var draft = InspectorTagsDraftSnapshot.empty(for: songs)
        draft.dirtyFields = ["genres"]
        draft.genres = ["New"]
        return draft
    }

    /// Runs `action` once, when the next long edit was worked out and is about to be used.
    private func meanwhile(_ state: AppState, _ action: @escaping @MainActor () async -> Void) {
        state.onLongEditWorkedOutForTesting = { [weak state] in
            state?.onLongEditWorkedOutForTesting = nil
            await action()
        }
    }

    func testWhatHappensWhileALongEditIsWorkedOutStays() async throws {
        let (state, songs) = try await library()
        let payload = await state.commitPayload(of: genreDraft(songs))
        let edited = try XCTUnwrap(payload?.tracks)
        XCTAssertEqual(edited.map(\.id), songs.map(\.id), "the order of the songs")
        meanwhile(state) {
            await state.setTrackRating(trackID: songs[1].id, rating: 80)
            await state.setTrackLoved(trackID: songs[2].id, isLoved: true)
            var titled = state.tracksByID[songs[3].id] ?? songs[3]
            titled.title = "Second Edit"
            let isSaved = await state.commitTagEdits(updatedTracks: [titled], operationName: "Title")
            XCTAssertTrue(isSaved)
            try? await state.database.deleteTracks(ids: [songs[4].id])
        }
        let isSaved = await state.commitTagEdits(updatedTracks: edited, operationName: "Genre")
        XCTAssertTrue(isSaved)
        XCTAssertNil(state.onLongEditWorkedOutForTesting, "it was not worked out away from the main thread")

        let stored = try await state.database.fetchTracks(ids: songs.map(\.id))
        XCTAssertEqual(stored.count, 599, "a removed song came back")
        XCTAssertTrue(stored.allSatisfy { $0.genres == ["New"] })
        XCTAssertEqual(stored.first { $0.id == songs[1].id }?.rating, 80)
        XCTAssertEqual(stored.first { $0.id == songs[2].id }?.isLoved, true)
        XCTAssertEqual(stored.first { $0.id == songs[3].id }?.title, "Second Edit")
        XCTAssertEqual(state.tracksByID[songs[1].id]?.rating, 80)

        // The undo takes back the genre and nothing else.
        let transaction = try XCTUnwrap(state.tagTransactions.first { $0.operationName == "Genre" })
        let isBack = await state.restoreTagTransaction(transaction)
        XCTAssertTrue(isBack)
        let undone = try await state.database.fetchTracks(ids: songs.map(\.id))
        XCTAssertTrue(undone.allSatisfy { $0.genres == ["Old"] })
        XCTAssertEqual(undone.first { $0.id == songs[1].id }?.rating, 80)
        XCTAssertEqual(undone.first { $0.id == songs[3].id }?.title, "Second Edit")
    }

    func testARatingWhileTheEditIsPutTogetherStays() async throws {
        let (state, songs) = try await library()
        meanwhile(state) { await state.setTrackRating(trackID: songs[1].id, rating: 80) }
        let payload = await state.commitPayload(of: genreDraft(songs))
        XCTAssertNil(state.onLongEditWorkedOutForTesting)
        XCTAssertEqual(payload?.tracks[1].rating, 80)
        let isSaved = await state.commitTagEdits(updatedTracks: try XCTUnwrap(payload?.tracks), operationName: "Genre")
        XCTAssertTrue(isSaved)
        let stored = try await state.database.fetchTracks(ids: [songs[1].id]).first
        XCTAssertEqual(stored?.rating, 80)
        XCTAssertEqual(stored?.genres, ["New"])
    }

    /// Somebody who rates one song after the other must not keep the edit from being saved.
    func testALongEditIsSavedAlthoughSomethingAlwaysHappens() async throws {
        let (state, songs) = try await library()
        let payload = await state.commitPayload(of: genreDraft(songs))
        var turns = 0
        state.onLongEditWorkedOutForTesting = {
            turns += 1
            await state.setTrackRating(trackID: songs[turns].id, rating: 60)
        }
        let isSaved = await state.commitTagEdits(updatedTracks: try XCTUnwrap(payload?.tracks), operationName: "Genre")
        state.onLongEditWorkedOutForTesting = nil
        XCTAssertTrue(isSaved)
        XCTAssertEqual(turns, 3)
        let stored = try await state.database.fetchTracks(ids: songs.map(\.id))
        XCTAssertTrue(stored.allSatisfy { $0.genres == ["New"] })
        XCTAssertEqual(stored.filter { $0.rating == 60 }.count, 3)
    }

    /// The same edit of few and of many songs gives the same rows and the same undo.
    func testFewAndManySongsGiveTheSameResult() async throws {
        var results: [[String]] = []
        for count in [20, 600] {
            let (state, songs) = try await library(count)
            let undo = UndoManager()
            state.undoManager = undo
            _ = try await state.albumNotesStore.save(
                albumKey: LocalAlbumNotesStore.albumKey(for: songs[0]), albumTitle: "Album", albumArtist: "Artist", note: "Mono", acquiredNote: ""
            )
            var draft = InspectorTagsDraftSnapshot.empty(for: songs)
            draft.dirtyFields = ["album"]
            draft.album = "Right Name"
            let payload = await state.commitPayload(of: draft)
            let isSaved = await state.commitTagEdits(updatedTracks: try XCTUnwrap(payload?.tracks), operationName: "Album")
            XCTAssertTrue(isSaved)
            let row = try await state.database.fetchTracks(ids: [songs[5].id]).first
            let snapshot = state.tagTransactions.first?.snapshots.first { $0.trackID == songs[5].id }
            let note = await state.albumNotesStore.note(for: try XCTUnwrap(row))
            results.append([
                row?.album ?? "", "\(row?.userEditedFields.sorted() ?? [])", "\(row?.tagsUpdatedAt != nil)",
                snapshot?.previousTrack.album ?? "", snapshot?.operationName ?? "", note?.note ?? "",
                "\(undo.undoActionName) \(state.tagTransactions.first?.snapshots.count == count)",
            ])
        }
        XCTAssertEqual(results[0], results[1])
        XCTAssertEqual(results[0].first, "Right Name")
        XCTAssertEqual(results[0][5], "Mono")
    }

    func testTheLibraryKnowsWhenItWasWritten() async throws {
        let (state, songs) = try await library(3)
        let database = state.database
        let read = try await database.fetchTracksAndWriteCount(ids: songs.map(\.id), includeBlobs: false)
        XCTAssertEqual(read.tracks.count, 3)
        let same = try await database.writeCount()
        XCTAssertEqual(same, read.writes, "reading is not writing")
        try await database.setRating(trackID: songs[0].id, rating: 20)
        var edited = songs[1]
        edited.title = "Not Saved"
        let isSaved = try await database.upsertTracks([edited], ifWriteCountIs: read.writes)
        XCTAssertFalse(isSaved)
        let stored = try await database.fetchTracks(ids: [songs[1].id]).first
        XCTAssertEqual(stored?.title, "Song 1")
    }
}
