import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// A library file that takes no changes, as on a full disk: nothing may look done, and what was done to a song's file has a way back.
@MainActor
final class LibraryFileRefusesTests: XCTestCase {
    private func library(songs count: Int = 0, as format: String = "wav") async throws -> (state: AppState, songs: [Track], undo: UndoManager) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepRefuses-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(
            appDataDirectory: folder.appendingPathComponent("App", isDirectory: true), inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = .canWriteTags
        state.preferences.hasAnsweredFirstTagEditPrompt = true
        var songs: [Track] = []
        for number in 0..<count {
            let url = folder.appendingPathComponent("song\(number).\(format)")
            if format == "flac" { try writeFLAC(to: url, title: "Old \(number)") } else {
                try TestFixtures.writeTaggedWAV(to: url, title: "Old \(number)")
            }
            songs.append(try MetadataIO.readTrack(at: url, sourceID: nil).0)
        }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        let undo = UndoManager()
        state.undoManager = undo
        state.toast = nil
        return (state, songs, undo)
    }

    /// A FLAC file with a title and no sound. Raw tags cannot be written into WAV.
    private func writeFLAC(to url: URL, title: String) throws {
        func little(_ number: Int) -> Data { Data([UInt8(number & 0xFF), UInt8(number >> 8), 0, 0]) }
        let vendor = Data("libFLAC".utf8), comment = Data("TITLE=\(title)".utf8)
        var comments = little(vendor.count)
        comments.append(vendor)
        comments.append(little(1))
        comments.append(little(comment.count))
        comments.append(comment)
        var streamInfo = Data(count: 34)
        streamInfo[0] = 0x10
        streamInfo[2] = 0x10
        streamInfo.replaceSubrange(10..<14, with: [0x0A, 0xC4, 0x42, 0xF0])
        var file = Data("fLaC".utf8)
        file.append(contentsOf: [0, 0, 0, 34])
        file.append(streamInfo)
        file.append(contentsOf: [0x84, 0, 0, UInt8(comments.count)])
        file.append(comments)
        file.append(contentsOf: [0xFF, 0xF8, 0x69, 0x02, 0, 0x11, 0x22, 0x33])
        try file.write(to: url)
    }

    private func refuse(_ table: String, in state: AppState) async throws {
        for change in ["INSERT", "UPDATE", "DELETE"] {
            try await state.database.execute(
                "CREATE TRIGGER refuse_\(table)_\(change) BEFORE \(change) ON \(table) BEGIN SELECT RAISE(ABORT, 'disk full'); END;"
            )
        }
    }

    private func accept(_ table: String, in state: AppState) async throws {
        for change in ["INSERT", "UPDATE", "DELETE"] { try await state.database.execute("DROP TRIGGER refuse_\(table)_\(change);") }
    }

    private func titleInFile(_ song: Track) throws -> String {
        try MetadataIO.readTrack(at: URL(fileURLWithPath: song.filePath), sourceID: nil).0.title
    }

    private func titleInLibrary(_ song: Track, _ state: AppState) async throws -> String? {
        try await state.database.fetchTracks(ids: [song.id]).first?.title
    }

    // MARK: - Saved, but a list cannot be read again

    func testAnImportThatIsSavedIsNotCalledFailed() async throws {
        let (state, _, _) = try await library()
        try await state.database.execute("DROP TABLE playlist_folders;")
        let result = try await state.importLibrary(ITunesImportResult(tracks: [Track(filePath: "/Elsewhere/New.mp3", title: "New")]))
        XCTAssertEqual(result.addedTracks.map(\.title), ["New"])
        let titles = try await state.database.fetchAllTracks().map(\.title)
        XCTAssertEqual(titles, ["New"])
    }

    func testAnEditThatIsTakenBackIsNotCalledFailed() async throws {
        let (state, songs, _) = try await library(songs: 1)
        state.preferences.tagWritePolicy = .neverModifyFiles
        var song = songs[0]
        song.title = "New"
        let isDone = await state.commitTagEdits(updatedTracks: [song], operationName: "Title")
        XCTAssertTrue(isDone)
        let edit = try XCTUnwrap(state.tagTransactions.first)
        try await state.database.execute("DROP TABLE tag_snapshots;")
        let isBack = await state.restoreTagTransaction(edit)
        XCTAssertTrue(isBack)
        let title = try await titleInLibrary(songs[0], state)
        XCTAssertEqual(title, "Old 0")
    }

    // MARK: - Files with new tags

    func testUndoPutsBackTheFilesOfAnEditTheLibraryDidNotTake() async throws {
        let (state, songs, undo) = try await library(songs: 2)
        let edited = songs.map { song in
            var song = song
            song.title = "New"
            return song
        }
        state.onBeforeSavingTagsForTesting = { [weak state] in
            guard let state else { return }
            state.onBeforeSavingTagsForTesting = nil
            try? await self.refuse("tracks", in: state)
        }
        let isDone = await state.commitTagEdits(updatedTracks: edited, operationName: "Title")
        XCTAssertFalse(isDone)
        XCTAssertEqual(state.toast?.isError, true)
        XCTAssertEqual(try titleInFile(songs[0]), "New")
        XCTAssertTrue(undo.canUndo)
        guard undo.canUndo else { return }

        try await accept("tracks", in: state)
        try await state.database.setRating(trackID: songs[0].id, rating: 60)
        undo.undo()
        let isBack = try await eventually { try titleInFile(songs[0]) == "Old 0" && titleInFile(songs[1]) == "Old 1" && state.activeWriteOperationCount == 0 }
        XCTAssertTrue(isBack)
        for song in songs {
            let title = try await titleInLibrary(song, state)
            XCTAssertEqual(title, song.title)
        }
        let rated = try await state.database.fetchTracks(ids: [songs[0].id]).first
        XCTAssertEqual(rated?.rating, 60, "given after the edit")

        XCTAssertTrue(undo.canRedo)
        undo.redo()
        let isNew = try await eventually { try await titleInLibrary(songs[1], state) == "New" }
        XCTAssertTrue(isNew)
        XCTAssertEqual(try titleInFile(songs[1]), "New")
    }

    /// "Resize" on several songs. Their files kept the smaller covers, and nothing knew how they were before.
    func testFilesWithSmallerCoversGoBackWhenTheLibraryDidNotTakeThem() async throws {
        let (state, songs, _) = try await library(songs: 2)
        func write() throws -> (songs: [Track], edit: TagEditTransaction) {
            var edit = TagEditTransaction(operationName: "Resize"), written: [Track] = []
            // A new title stands for the new cover: a test has no large pictures at hand.
            for song in songs {
                var new = song
                new.title = "New"
                new.artworkHash = "small"
                edit.snapshots.append(try state.safeTagWriter.writeDiff(
                    base: song, updated: new, policy: .canWriteTags, operationName: "Resize", transactionID: edit.id
                ))
                written.append(new)
            }
            return (written, edit)
        }
        // The last of the three things to save.
        try await refuse("tag_transactions", in: state)
        let refused = try write()
        XCTAssertEqual(try titleInFile(songs[0]), "New")
        do {
            _ = try await state.saveResizedCovers(refused.songs, as: refused.edit)
            XCTFail("The library took no change")
        } catch {}
        XCTAssertEqual(try titleInFile(songs[0]), "Old 0")
        XCTAssertEqual(try titleInFile(songs[1]), "Old 1")
        let untouched = try await state.database.fetchTracks(ids: songs.map(\.id))
        XCTAssertEqual(untouched.map(\.artworkHash), [nil, nil])

        try await accept("tag_transactions", in: state)
        let taken = try write()
        let rows = try await state.saveResizedCovers(taken.songs, as: taken.edit)
        XCTAssertEqual(rows.map(\.artworkHash), ["small", "small"])
        XCTAssertEqual(try titleInFile(songs[1]), "New")
        let steps = try await state.database.fetchTagTransactions(limit: 10)
        XCTAssertEqual(steps.map(\.id), [taken.edit.id])
    }

    func testUndoPutsBackAFileWhoseRawTagTheLibraryDidNotTake() async throws {
        let (state, songs, undo) = try await library(songs: 1, as: "flac")
        state.onBeforeSavingTagsForTesting = { [weak state] in
            guard let state else { return }
            state.onBeforeSavingTagsForTesting = nil
            try? await self.refuse("tracks", in: state)
        }
        do {
            _ = try await state.applyRawTagChanges(for: songs[0], changes: [
                RawTagStagedChange(kind: .modify, frameIdentifier: "TITLE", occurrenceIndex: 1, beforeValue: "Old 0", afterValue: "New")
            ])
            XCTFail("The library took no change")
        } catch {}
        XCTAssertEqual(try titleInFile(songs[0]), "New")
        XCTAssertTrue(undo.canUndo)
        try await accept("tracks", in: state)
        undo.undo()
        let isBack = try await eventually { try titleInFile(songs[0]) == "Old 0" }
        XCTAssertTrue(isBack)
        let title = try await titleInLibrary(songs[0], state)
        XCTAssertEqual(title, "Old 0")
    }

    /// Redo has no step of Undo of its own when it fails. The files kept the new tags, the next Redo took those for the old
    /// ones, and Undo changed nothing any more.
    func testARedoTheLibraryDidNotTakeLeavesTheFilesAsTheyWere() async throws {
        let (state, songs, undo) = try await library(songs: 1)
        var song = songs[0]
        song.title = "New"
        let isDone = await state.commitTagEdits(updatedTracks: [song], operationName: "Title")
        XCTAssertTrue(isDone)
        undo.undo()
        let isUndone = try await eventually { try await titleInLibrary(songs[0], state) == "Old 0" && undo.canRedo && state.activeWriteOperationCount == 0 }
        XCTAssertTrue(isUndone)
        guard isUndone else { return }

        state.toast = nil
        state.onBeforeSavingTagsForTesting = { [weak state] in
            guard let state else { return }
            state.onBeforeSavingTagsForTesting = nil
            try? await self.refuse("tracks", in: state)
        }
        undo.redo()
        let isRefused = await eventually { state.toast?.isError == true && undo.canRedo && state.activeWriteOperationCount == 0 }
        XCTAssertTrue(isRefused)
        XCTAssertEqual(try titleInFile(songs[0]), "Old 0")
        guard isRefused else { return }

        try await accept("tracks", in: state)
        undo.redo()
        let isNew = try await eventually { try await titleInLibrary(songs[0], state) == "New" && state.activeWriteOperationCount == 0 }
        XCTAssertTrue(isNew)
        guard undo.canUndo else { return XCTFail("The edit has no way back") }
        undo.undo()
        let isBack = try await eventually { try await titleInLibrary(songs[0], state) == "Old 0" }
        XCTAssertTrue(isBack)
        XCTAssertEqual(try titleInFile(songs[0]), "Old 0")
    }

    /// The songs were saved and then the record for Undo was not: "Save Failed", but the edit was there after the next start,
    /// and Undo left the songs of a CUE sheet with it.
    func testAnEditIsSavedWithItsUndoRecordOrNotAtAll() async throws {
        let (state, songs, undo) = try await library(songs: 1)
        var cue = songs[0]
        cue.id = UUID()
        cue.title = "Part"
        cue.cueSheetPath = songs[0].filePath + ".cue"
        cue.cueTrackNumber = 1
        try await state.database.upsertTracks([cue])
        state.onBeforeSavingTagsForTesting = { [weak state] in
            guard let state else { return }
            state.onBeforeSavingTagsForTesting = nil
            try? await self.refuse("tag_transactions", in: state)
        }
        let edited = [songs[0], cue].map { song in
            var song = song
            song.title = "New"
            return song
        }
        let isDone = await state.commitTagEdits(updatedTracks: edited, operationName: "Title")
        XCTAssertFalse(isDone)
        for song in [songs[0], cue] {
            let title = try await titleInLibrary(song, state)
            XCTAssertEqual(title, song.title)
        }
        try await accept("tag_transactions", in: state)
        XCTAssertTrue(undo.canUndo)
        guard undo.canUndo else { return }
        undo.undo()
        let isBack = try await eventually { try titleInFile(songs[0]) == "Old 0" }
        XCTAssertTrue(isBack)
    }

    // MARK: - Things only the library has

    func testABookmarkThatCouldNotBeDeletedStaysAndSaysSo() async throws {
        let (state, songs, undo) = try await library(songs: 1)
        let bookmark = TrackBookmark(trackID: songs[0].id, trackPath: songs[0].filePath, positionSeconds: 1, name: "Solo")
        try await state.database.upsertBookmark(bookmark)
        await state.reloadBookmarksCaches()
        try await refuse("track_bookmarks", in: state)
        await state.deleteBookmark(id: bookmark.id)
        XCTAssertEqual(state.toast?.isError, true)
        XCTAssertFalse(undo.canUndo, "Nothing was deleted")
        XCTAssertEqual(state.allBookmarks.map(\.id), [bookmark.id])
        let deletions = try await state.database.fetchSidecarTombstones()
        XCTAssertTrue(deletions.isEmpty, "The next sync would delete it on the iPhone")
    }

    func testARecordThatCouldNotBeDeletedStaysAndSaysSo() async throws {
        let (state, _, undo) = try await library()
        let record = PhysicalEdition(artist: "Miles Davis", title: "Kind of Blue", format: .lp12)
        let isSaved = await state.savePhysicalEdition(record, linkedTrackIDs: [])
        XCTAssertTrue(isSaved)
        try await refuse("physical_editions", in: state)
        await state.deletePhysicalEdition(id: record.id)
        XCTAssertEqual(state.toast?.isError, true)
        XCTAssertFalse(undo.canUndo)
        XCTAssertEqual(state.physicalEditions.map(\.id), [record.id])
        let deletions = try await state.database.fetchSidecarTombstones()
        XCTAssertTrue(deletions.isEmpty)
    }

    func testVirtualTagsAndLayoutsThatWereNotSavedDoNotLookSaved() async throws {
        let (state, _, _) = try await library()
        let tag = VirtualTagDefinition(id: UUID(), key: "mine", displayName: "Mine", expression: "title", isBuiltIn: false)
        await state.upsertVirtualTag(tag)
        let kept = await state.saveCurrentAsLayout(name: "Kept")
        let layout = try XCTUnwrap(kept)
        let undo = UndoManager()
        state.undoManager = undo
        try await refuse("virtual_tags", in: state)
        try await refuse("saved_layouts", in: state)

        var changed = tag
        changed.expression = "album"
        for change in ["save", "delete"] {
            state.toast = nil
            let isDone = change == "save" ? await state.upsertVirtualTag(changed) : await state.deleteVirtualTag(id: tag.id)
            XCTAssertFalse(isDone, change)
            XCTAssertEqual(state.toast?.isError, true, change)
            XCTAssertEqual(state.virtualTags.first { $0.id == tag.id }?.expression, "title", change)
        }
        for change in ["save", "update", "rename", "duplicate", "delete"] {
            state.toast = nil
            switch change {
            case "save":
                let made = await state.saveCurrentAsLayout(name: "Lost")
                XCTAssertNil(made)
            case "update": await state.updateLayout(id: layout.id)
            case "rename": await state.renameLayout(id: layout.id, to: "Other")
            case "duplicate":
                let copy = await state.duplicateLayout(id: layout.id)
                XCTAssertNil(copy)
            default:
                let isDeleted = await state.deleteLayout(id: layout.id)
                XCTAssertFalse(isDeleted)
            }
            XCTAssertEqual(state.toast?.isError, true, change)
            XCTAssertEqual(state.savedLayouts.filter { !$0.isBuiltIn }.map(\.name), ["Kept"], change)
            XCTAssertEqual(state.activeLayout.id, layout.id, change)
            XCTAssertFalse(undo.canUndo, change)
        }
    }

    /// "Action Group Saved" was said of a group that was not saved, and a new name for a bookmark was gone without a word.
    func testNamesAndActionGroupsThatWereNotSavedDoNotLookSaved() async throws {
        let (state, songs, undo) = try await library(songs: 1)
        let bookmark = TrackBookmark(trackID: songs[0].id, trackPath: songs[0].filePath, positionSeconds: 1, name: "Solo")
        try await state.database.upsertBookmark(bookmark)
        await state.reloadBookmarksCaches()
        let group = TagActionGroup(name: "Mine", description: "", steps: [], isBuiltIn: false)
        let isKept = await state.upsertTagActionGroup(group)
        XCTAssertTrue(isKept)
        try await refuse("track_bookmarks", in: state)
        try await refuse("tag_action_groups", in: state)

        await state.renameBookmark(id: bookmark.id, newName: "Bridge")
        XCTAssertEqual(state.toast?.isError, true)
        XCTAssertEqual(state.allBookmarks.map(\.name), ["Solo"])
        XCTAssertFalse(undo.canUndo)

        var changed = group
        changed.name = "Other"
        for change in ["save", "delete"] {
            state.toast = nil
            let isDone = change == "save" ? await state.upsertTagActionGroup(changed) : await state.deleteTagActionGroup(id: group.id)
            XCTAssertFalse(isDone, change)
            XCTAssertEqual(state.toast?.isError, true, change)
            XCTAssertEqual(state.tagActionGroups.first { $0.id == group.id }?.name, "Mine", change)
        }
    }

    // MARK: - Reload Tags from File

    func testReloadSaysWhichSongsItCouldNotRead() async throws {
        let (state, songs, _) = try await library(songs: 3)
        try FileManager.default.removeItem(atPath: songs[0].filePath)
        await state.reloadTagsFromFiles(songs.map(\.id))
        XCTAssertEqual(state.toast?.isError, false)
        XCTAssertEqual(state.toast?.detail, "Synced 2 tracks from disk\nCould not be read: 1 track.")

        await state.reloadTagsFromFiles([songs[1].id, songs[2].id])
        XCTAssertEqual(state.toast?.detail, "Synced 2 tracks from disk")

        for song in songs[1...] { try FileManager.default.removeItem(atPath: song.filePath) }
        state.toast = nil
        await state.reloadTagsFromFiles(songs.map(\.id))
        XCTAssertEqual(state.toast?.isError, true, "It said nothing at all")
        XCTAssertEqual(state.toast?.detail, "Could not be read: 3 tracks.")
    }
}
