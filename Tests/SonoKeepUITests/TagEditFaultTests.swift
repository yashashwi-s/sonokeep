import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// Edits must never take back what was changed before or meanwhile.
@MainActor
final class TagEditFaultTests: XCTestCase {
    private func library(_ policy: TagWritePolicy = .neverModifyFiles) async throws -> (state: AppState, folder: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepTagFaults-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(
            appDataDirectory: folder.appendingPathComponent("App", isDirectory: true), inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = policy
        state.preferences.hasAnsweredFirstTagEditPrompt = true
        return (state, folder)
    }

    private func draft(_ songs: [Track], _ field: String, _ change: (inout InspectorTagsDraftSnapshot) -> Void) -> InspectorTagsDraftSnapshot {
        var draft = InspectorTagsDraftSnapshot.empty(for: songs)
        draft.dirtyFields = [field]
        change(&draft)
        return draft
    }

    // MARK: - Previews

    /// A preview can stand there for minutes. What is rated or edited meanwhile stays when it is applied.
    func testAPreviewAppliedLaterKeepsWhatHappenedSince() async throws {
        let (state, _) = try await library()
        let songs = (0..<2).map { Track(filePath: "/Music/\($0).flac", format: .flac, isLossless: true, title: "Song \($0)", genres: ["jazz"]) }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        let before = state.allTracks
        let edited = before.map { song in
            var song = song
            song.genres = ["Jazz"]
            return song
        }
        try await state.database.setRating(trackID: songs[0].id, rating: 80)
        var renamed = before.first { $0.id == songs[0].id }!
        renamed.rating = 80
        renamed.title = "New Title"
        let isRenamed = await state.commitTagEdits(updatedTracks: [renamed], operationName: "Title")
        XCTAssertTrue(isRenamed)

        let toSave = await state.ontoRowsNow(edited, madeFrom: before)
        let isApplied = await state.commitTagEdits(updatedTracks: toSave, operationName: "Genre")
        XCTAssertTrue(isApplied)
        let stored = try await state.database.fetchTracks(ids: songs.map(\.id))
        XCTAssertEqual(stored.count, 2)
        XCTAssertTrue(stored.allSatisfy { $0.genres == ["Jazz"] })
        let first = try XCTUnwrap(stored.first { $0.id == songs[0].id })
        XCTAssertEqual(first.rating, 80)
        XCTAssertEqual(first.title, "New Title")
    }

    // MARK: - R-50

    func testTwoLongEditsInALargeLibraryAreBothKept() async throws {
        let (state, _) = try await library()
        state.virtualizationThreshold = 100
        let songs = (0..<600).map {
            Track(filePath: "/Music/\($0).flac", format: .flac, isLossless: true, title: "Song \($0)", artists: ["Artist"], genres: ["Old"])
        }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        XCTAssertTrue(state.isVirtualizedLibraryMode)
        let second = state.makeSecondaryBrowserState()
        let chosen = Array(songs.prefix(501)), ids = Set(chosen.map(\.id))
        for window in [state, second] {
            window.selectedTrackIDs = ids
            let isRead = await eventually { window.resolvedSelectedTracks.count == ids.count }
            XCTAssertTrue(isRead)
        }

        let genre = await state.commitPayload(of: draft(chosen, "genres") { $0.genres = ["New"] })
        let first = try XCTUnwrap(genre)
        let isSaved = await state.commitTagEdits(updatedTracks: first.tracks, operationName: "Genre")
        XCTAssertTrue(isSaved)
        for (name, window) in [("first", state), ("second", second)] {
            XCTAssertTrue(ids.allSatisfy { window.resolvedTrackCache[$0]?.genres == ["New"] }, "the \(name) window holds the new rows")
            let isShown = await eventually { window.resolvedSelectedTracks.count == ids.count && window.resolvedSelectedTracks.allSatisfy { $0.genres == ["New"] } }
            XCTAssertTrue(isShown, "the \(name) window shows them")
        }

        // Changed without telling the windows, as a sync does: the next edit starts from the library, not from a copy.
        try await state.database.setRating(trackID: chosen[0].id, rating: 80)
        let year = await second.commitPayload(of: draft(chosen, "year") { $0.year = "1999" })
        let next = try XCTUnwrap(year)
        let isSavedToo = await second.commitTagEdits(updatedTracks: next.tracks, operationName: "Year")
        XCTAssertTrue(isSavedToo)
        let stored = try await state.database.fetchTracks(ids: chosen.map(\.id))
        XCTAssertEqual(stored.count, 501)
        XCTAssertTrue(stored.allSatisfy { $0.genres == ["New"] && $0.year == 1999 })
        XCTAssertEqual(stored.first?.rating, 80)
    }

    func testASmallEditReachesTheCopiesOfEveryWindow() async throws {
        let (state, _) = try await library()
        state.virtualizationThreshold = 2
        let songs = (0..<6).map { Track(filePath: "/Music/\($0).flac", format: .flac, isLossless: true, title: "Song \($0)") }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        let second = state.makeSecondaryBrowserState()
        second.selectedTrackIDs = [songs[0].id]
        let isRead = await eventually { second.resolvedTrackCache[songs[0].id] != nil }
        XCTAssertTrue(isRead)
        var edited = songs[0]
        edited.title = "Edited"
        let isSaved = await state.commitTagEdits(updatedTracks: [edited], operationName: "Title")
        XCTAssertTrue(isSaved)
        XCTAssertEqual(second.resolvedTrackCache[songs[0].id]?.title, "Edited")
        XCTAssertEqual(second.resolvedSelectedTracks.first?.title, "Edited")
    }

    // MARK: - R-35, R-36, R-37, R-45, R-56

    /// Songs with real files in the library, and Safe Tag Writing turned on.
    private func written(_ count: Int = 1) async throws -> (state: AppState, songs: [Track], undo: UndoManager) {
        let (state, folder) = try await library(.canWriteTags)
        var songs: [Track] = []
        for number in 0..<count {
            let url = folder.appendingPathComponent("song\(number).wav")
            try TestFixtures.writeTaggedWAV(to: url, title: "Old \(number)")
            songs.append(try MetadataIO.readTrack(at: url, sourceID: nil).0)
        }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        let undo = UndoManager()
        state.undoManager = undo
        return (state, songs, undo)
    }

    private func row(_ state: AppState, _ song: Track) async throws -> Track? {
        try await state.database.fetchTracks(ids: [song.id]).first
    }

    /// Runs `action` once, at the moment between writing the files and saving the rows.
    private func meanwhile(_ state: AppState, _ action: @escaping @MainActor () async -> Void) {
        state.onBeforeSavingTagsForTesting = { [weak state] in
            state?.onBeforeSavingTagsForTesting = nil
            await action()
        }
    }

    func testUndoingATagEditKeepsWhatWasRatedWhileItWasWritten() async throws {
        let (state, songs, _) = try await written()
        var edited = songs[0]
        edited.title = "New"
        meanwhile(state) {
            await state.setTrackRating(trackID: songs[0].id, rating: 80)
            await state.setTrackLoved(trackID: songs[0].id, isLoved: true)
        }
        let isSaved = await state.commitTagEdits(updatedTracks: [edited], operationName: "Title")
        XCTAssertTrue(isSaved)
        let transaction = try XCTUnwrap(state.tagTransactions.first)
        let isBack = await state.restoreTagTransaction(transaction)
        XCTAssertTrue(isBack)
        let stored = try await row(state, songs[0])
        XCTAssertEqual(stored?.title, "Old 0")
        XCTAssertEqual(stored?.rating, 80)
        XCTAssertEqual(stored?.isLoved, true)
    }

    func testUndoAndReloadKeepWhatHappensWhileTheyRun() async throws {
        let (state, songs, _) = try await written()
        var edited = songs[0]
        edited.title = "New"
        let isSaved = await state.commitTagEdits(updatedTracks: [edited], operationName: "Title")
        XCTAssertTrue(isSaved)
        let transaction = try XCTUnwrap(state.tagTransactions.first)
        meanwhile(state) { await state.setTrackRating(trackID: songs[0].id, rating: 80) }
        let isBack = await state.restoreTagTransaction(transaction)
        XCTAssertTrue(isBack)
        let undone = try await row(state, songs[0])
        XCTAssertEqual(undone?.title, "Old 0")
        XCTAssertEqual(undone?.rating, 80, "rated during the undo")

        meanwhile(state) { await state.setTrackLoved(trackID: songs[0].id, isLoved: true) }
        let isRead = await state.resyncTracksFromDisk([songs[0].id])
        XCTAssertTrue(isRead)
        let reloaded = try await row(state, songs[0])
        XCTAssertEqual(reloaded?.isLoved, true, "loved during the reload")
        XCTAssertEqual(reloaded?.rating, 80)
    }

    func testThePlaceInALongRecordingSurvivesAnEditAnUndoAndAReload() async throws {
        let (state, songs, _) = try await written()
        var edited = songs[0]
        edited.title = "New"
        for (step, seconds) in [("edit", 2_400.0), ("undo", 2_500), ("reload", 2_600)] {
            meanwhile(state) { try? await state.database.updateResumePosition(trackID: songs[0].id, seconds: seconds) }
            switch step {
            case "edit":
                _ = await state.commitTagEdits(updatedTracks: [edited], operationName: "Title")
            case "undo":
                let transaction = try XCTUnwrap(state.tagTransactions.first)
                _ = await state.restoreTagTransaction(transaction)
            default:
                _ = await state.resyncTracksFromDisk([songs[0].id])
            }
            XCTAssertNil(state.onBeforeSavingTagsForTesting, "\(step) ran")
            let stored = try await row(state, songs[0])
            XCTAssertEqual(stored?.resumePositionSeconds, seconds, step)
        }
    }

    func testASongRemovedWhileItsTagsAreWrittenStaysRemoved() async throws {
        let (state, songs, _) = try await written(2)
        let edited = songs.map { song in
            var song = song
            song.album = "New Album"
            return song
        }
        meanwhile(state) { try? await state.database.deleteTracks(ids: [songs[0].id]) }
        let isSaved = await state.commitTagEdits(updatedTracks: edited, operationName: "Album")
        XCTAssertTrue(isSaved)
        let removed = try await row(state, songs[0]), kept = try await row(state, songs[1])
        XCTAssertNil(removed)
        XCTAssertEqual(kept?.album, "New Album")
    }

    func testAnOlderTitleFromThePhoneLosesAgainstANewerOneInTheFile() async throws {
        for policy in [TagWritePolicy.canWriteTags, .neverModifyFiles] {
            let (state, songs, _) = try await written()
            state.preferences.tagWritePolicy = policy
            let typedOnThePhone = Date().addingTimeInterval(-3_600)
            var edited = songs[0]
            edited.title = "Corrected"
            let isSaved = await state.commitTagEdits(updatedTracks: [edited], operationName: "Title")
            XCTAssertTrue(isSaved)
            let stored = try await row(state, songs[0])
            let incoming = SyncTrackTagEdit(
                trackID: songs[0].id, userEditedFields: ["title"], updatedAt: typedOnThePhone, originDeviceID: "phone", title: "Typo"
            )
            let merged = SyncMergeEngine.mergeTagEdit(
                local: try XCTUnwrap(stored), localOriginDeviceID: "mac", incoming: incoming, writePolicy: policy
            )
            XCTAssertEqual(merged.mergedTrack.title, "Corrected", "\(policy)")
        }
    }

    // MARK: - R-78, R-79, R-81, R-82

    private func fromPhone(_ state: AppState, _ song: Track, _ edit: SyncTrackTagEdit) async throws -> Track {
        let stored = try await row(state, song)
        let history = try await state.database.fetchTagEditTimes(trackID: song.id)
        return SyncMergeEngine.mergeTagEdit(
            local: try XCTUnwrap(stored), localOriginDeviceID: "mac", history: history, incoming: edit, writePolicy: state.preferences.tagWritePolicy
        ).mergedTrack
    }

    /// The phone's edit waits since an hour ago. On the Mac, another field, the same field or both were edited since.
    func testEachFieldIsDecidedByItsOwnDate() async throws {
        for policy in [TagWritePolicy.canWriteTags, .neverModifyFiles] {
            let (state, songs, _) = try await written(2)
            state.preferences.tagWritePolicy = policy
            func waiting(_ song: Track, _ title: String) -> SyncTrackTagEdit {
                SyncTrackTagEdit(
                    trackID: song.id, userEditedFields: ["title"], updatedAt: Date().addingTimeInterval(-3_600), originDeviceID: "phone", title: title
                )
            }
            var genre = songs[0]
            genre.genres = ["Jazz"]
            _ = await state.commitTagEdits(updatedTracks: [genre], operationName: "Genre")
            let both = try await fromPhone(state, songs[0], waiting(songs[0], "From the Phone"))
            XCTAssertEqual(both.title, "From the Phone", "\(policy): a genre says nothing about a title")
            XCTAssertEqual(both.genres, ["Jazz"], "\(policy)")

            // A genre that is only in the library, then a title corrected after the phone's edit.
            state.preferences.tagWritePolicy = .neverModifyFiles
            var libraryOnly = songs[1]
            libraryOnly.genres = ["Soul"]
            _ = await state.commitTagEdits(updatedTracks: [libraryOnly], operationName: "Genre")
            state.preferences.tagWritePolicy = policy
            let now = try await row(state, songs[1])
            var corrected = try XCTUnwrap(now)
            corrected.title = "Corrected"
            _ = await state.commitTagEdits(updatedTracks: [corrected], operationName: "Title")
            let kept = try await fromPhone(state, songs[1], waiting(songs[1], "Typo"))
            XCTAssertEqual(kept.title, "Corrected", "\(policy): the newer title stays")
            XCTAssertEqual(kept.genres, ["Soul"], "\(policy)")
        }
    }

    func testASecondEditDuringTheFirstOneIsKept() async throws {
        let (state, songs, _) = try await written()
        var album = songs[0]
        album.album = "New Album"
        meanwhile(state) {
            guard var row = (try? await state.database.fetchTracks(ids: [songs[0].id]))?.first else { return }
            row.genres = ["Jazz"]
            row.userEditedFields.formUnion(["genre", "genres"])
            _ = try? await state.database.upsertTracks([row])
        }
        let isSaved = await state.commitTagEdits(updatedTracks: [album], operationName: "Album")
        XCTAssertTrue(isSaved)
        var stored = try await row(state, songs[0])
        XCTAssertEqual(stored?.album, "New Album")
        XCTAssertEqual(stored?.genres, ["Jazz"])

        let transaction = try XCTUnwrap(state.tagTransactions.first)
        _ = await state.restoreTagTransaction(transaction)
        stored = try await row(state, songs[0])
        XCTAssertEqual(stored?.album, songs[0].album)
        XCTAssertEqual(stored?.genres, ["Jazz"], "Undo takes back its own edit only")
    }

    func testUndoDoesNotBringBackARemovedSong() async throws {
        for policy in [TagWritePolicy.canWriteTags, .neverModifyFiles] {
            let (state, songs, _) = try await written(2)
            state.preferences.tagWritePolicy = policy
            let edited = songs.map { song in
                var song = song
                song.album = "New Album"
                return song
            }
            _ = await state.commitTagEdits(updatedTracks: edited, operationName: "Album")
            await state.removeTracksFromLibrary([songs[0].id], undoable: false)
            let transaction = try XCTUnwrap(state.tagTransactions.first)
            _ = await state.restoreTagTransaction(transaction)
            let removed = try await row(state, songs[0])
            XCTAssertNil(removed, "\(policy)")
            let other = try await row(state, songs[1])
            XCTAssertEqual(other?.album, songs[1].album, "\(policy)")
        }
    }

    // MARK: - R-38

    func testPromotingFromTheInboxIsAnnouncedAndRecordedBeforeFilesMove() async throws {
        let (state, songs, _) = try await written()
        let library = URL(fileURLWithPath: songs[0].filePath).deletingLastPathComponent().appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let main = LibrarySource(name: "Library", rootPath: library.path, lastScanDate: Date())
        try await state.database.upsertSource(main)
        var announced = 0, records: [TagEditTransaction] = []
        meanwhile(state) {
            announced = state.activeWriteOperationCount
            records = (try? await state.database.fetchTagTransactions(limit: 10)) ?? []
        }
        let isDone = await state.promoteInboxTracks(songs, to: main)
        XCTAssertTrue(isDone)
        XCTAssertEqual(announced, 1, "the library switch and Quit wait")
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.fileMoves.first?.sourcePath, songs[0].filePath)
        XCTAssertEqual(state.activeWriteOperationCount, 0)
        let stored = try await row(state, songs[0])
        XCTAssertEqual(stored?.sourceID, main.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stored?.filePath ?? ""))
    }

    func testFilingFromTheInboxHoldsTheLibrary() async throws {
        let (state, _) = try await library()
        let song = Track(filePath: "/Music/filed.flac", format: .flac, isLossless: true, title: "Filed")
        var announced = 0
        meanwhile(state) { announced = state.activeWriteOperationCount }
        try await state.fileSongs { [song] }
        XCTAssertEqual(announced, 1)
        XCTAssertEqual(state.activeWriteOperationCount, 0)
        XCTAssertEqual(state.allTracks.map(\.title), ["Filed"])
        state.isSwitchingLibrary = true
        defer { state.isSwitchingLibrary = false }
        do {
            try await state.fileSongs { XCTFail("no file moves while a library is opened"); return [] }
            XCTFail("filing during a switch is refused")
        } catch {}
    }

    // MARK: - R-64

    func testAFileThatCannotHoldTagsDoesNotStopTheOthers() async throws {
        let (state, songs, _) = try await written(3)
        // RF64, the form of WAV files over 4 GB: read, but never written.
        let url = URL(fileURLWithPath: songs[1].filePath)
        var bytes = try Data(contentsOf: url)
        bytes.replaceSubrange(0..<4, with: Data("RF64".utf8))
        try bytes.write(to: url)
        let edited = songs.map { song in
            var song = song
            song.album = "New Album"
            return song
        }
        let isSaved = await state.commitTagEdits(updatedTracks: edited, operationName: "Album")
        XCTAssertTrue(isSaved)
        XCTAssertNotEqual(state.toast?.isError, true)
        for (index, song) in songs.enumerated() {
            let stored = try await row(state, song)
            XCTAssertEqual(stored?.album, "New Album")
            XCTAssertEqual(stored?.userEditedFields.contains("album"), index == 1, "a scan must keep the edit that is not in the file")
            let inFile = try MetadataIO.readTrack(at: URL(fileURLWithPath: song.filePath), sourceID: nil).track
            XCTAssertEqual(inFile.album == "New Album", index != 1)
        }
        XCTAssertEqual(try Data(contentsOf: url), bytes, "the file is untouched")

        let transaction = try XCTUnwrap(state.tagTransactions.first)
        let isBack = await state.restoreTagTransaction(transaction)
        XCTAssertTrue(isBack)
        for song in songs {
            let stored = try await row(state, song)
            XCTAssertEqual(stored?.album, song.album)
        }
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    // MARK: - R-54

    func testUndoInAMessageTakesBackItsOwnEditAndNotTheHeartAfterIt() async throws {
        let (state, _) = try await library()
        let undo = UndoManager()
        state.undoManager = undo
        let song = Track(filePath: "/Music/cover.flac", format: .flac, isLossless: true, title: "Old")
        try await state.database.upsertTracks([song])
        await state.reloadTracksFromDatabase()
        var edited = song
        edited.title = "New"
        let isSaved = await state.commitTagEdits(updatedTracks: [edited], operationName: "Title")
        XCTAssertTrue(isSaved)
        let transaction = try XCTUnwrap(state.tagTransactions.first)
        try await Task.sleep(for: .milliseconds(150))
        await state.setTrackLoved(trackID: song.id, isLoved: true)
        try await Task.sleep(for: .milliseconds(150))
        let loveStep = undo.undoActionName

        state.undoToastTransaction(transaction, undoManager: undo)
        let isBack = await eventually { state.tracksByID[song.id]?.title == "Old" }
        XCTAssertTrue(isBack, "the edit is taken back")
        XCTAssertEqual(state.tracksByID[song.id]?.isLoved, true, "the heart stays")
        let isGone = await eventually { state.undoMarkByTransaction.isEmpty }
        XCTAssertTrue(isGone)
        XCTAssertEqual(undo.undoActionName, loveStep)
        undo.undo()
        let isUnloved = await eventually { state.tracksByID[song.id]?.isLoved == false }
        XCTAssertTrue(isUnloved, "Command-Z still takes the heart back")
        XCTAssertFalse(undo.canUndo, "the step of the edit is gone")
    }

    // MARK: - R-39

    func testPlaysOfTrashedDuplicatesGoToTheCopyThatWasKept() {
        let kept = Track(filePath: "/Music/a.flac", title: "Song")
        var trashed = Track(filePath: "/Music/b.mp3", title: "Song"), left = Track(filePath: "/Music/c.mp3", title: "Song")
        trashed.playCount = 7
        trashed.isLoved = true
        left.playCount = 100
        var keptNow = kept
        keptNow.playCount = 1
        // The choice of the start decides, whatever is chosen on the page by now.
        let choice = DuplicateTrashPlan.Choice(keptID: kept.id, duplicates: [trashed, left])
        let merged = DuplicateTrashPlan.mergingPlayStats([choice], keptNow: [kept.id: keptNow], removedIDs: [trashed.id])
        XCTAssertEqual(merged.before, [keptNow])
        XCTAssertEqual(merged.after.map(\.id), [kept.id])
        XCTAssertEqual(merged.after.first?.playCount, 8)
        XCTAssertEqual(merged.after.first?.isLoved, true)
    }

    // MARK: - R-57

    func testMovingFilesIsUndoneInTheWindowThatAskedForIt() async throws {
        let (state, songs, firstUndo) = try await written()
        let second = state.makeSecondaryBrowserState()
        let secondUndo = UndoManager()
        second.undoManager = secondUndo
        // Nobody is in front, as when another app is used while the files move.
        let source = songs[0].filePath
        let move = FileMoveRecord(trackID: songs[0].id, sourcePath: source, destinationPath: source.replacingOccurrences(of: "song0", with: "moved"))
        let count = try await second.executeFileOrganization(moves: [move], removeEmptySourceDirs: false)
        XCTAssertEqual(count, 1)
        XCTAssertTrue(secondUndo.canUndo)
        XCTAssertFalse(firstUndo.canUndo)
        secondUndo.undo()
        let isBack = await eventually { FileManager.default.fileExists(atPath: source) }
        XCTAssertTrue(isBack)
        let isDone = await eventually { state.activeWriteOperationCount == 0 }
        XCTAssertTrue(isDone)
    }

    // MARK: - Undo after a song was deleted

    /// One song of an album edit is deleted in the Finder. The undo of that edit came back for ever, and no older edit
    /// could be undone any more.
    func testADeletedSongDoesNotKeepOlderEditsFromBeingUndone() async throws {
        let (state, songs, undo) = try await written(2)
        var renamed = songs[0]
        renamed.title = "New Title"
        let isRenamed = await state.commitTagEdits(updatedTracks: [renamed], operationName: "Title")
        XCTAssertTrue(isRenamed)
        try? await Task.sleep(for: .milliseconds(150))
        let rows = try await state.database.fetchTracks(ids: songs.map(\.id))
        let isSaved = await state.commitTagEdits(updatedTracks: rows.map { row in
            var row = row
            row.album = "New Album"
            return row
        }, operationName: "Album")
        XCTAssertTrue(isSaved)
        try? await Task.sleep(for: .milliseconds(150))
        try FileManager.default.removeItem(atPath: songs[1].filePath)

        undo.undo()
        let isFirstDone = try await eventually {
            try await self.row(state, songs[0])?.album == songs[0].album && state.activeWriteOperationCount == 0
        }
        XCTAssertTrue(isFirstDone)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(undo.undoActionName, "Title")
        undo.undo()
        let isSecondDone = try await eventually { try await self.row(state, songs[0])?.title == songs[0].title }
        XCTAssertTrue(isSecondDone)
        let inFile = try MetadataIO.readTrack(at: URL(fileURLWithPath: songs[0].filePath), sourceID: nil).track
        XCTAssertEqual(inFile.title, "Old 0")
    }

    /// After a crash, and after resizing the pictures of many songs, only the old tags of the files are written down. Undo
    /// took the rating, the heart and the plays from there too, where they were never written.
    func testUndoOfAnEditFoundOnDiskLeavesAloneWhatOnlyTheLibraryKnows() async throws {
        let (state, songs, _) = try await written()
        var row = songs[0]
        row.rating = 80
        row.playCount = 7
        row.isLoved = true
        row.album = "Only In The Library"
        row.userEditedFields = [TrackMetadataField.album.rawValue]
        row.replayGainTrackDb = -6
        try await state.database.upsertTracks([row])
        await state.reloadTracksFromDatabase()

        var edited = songs[0]
        edited.title = "New"
        let transaction = try state.safeTagWriter.writeTracks([edited], policy: .canWriteTags, operationName: "Title")
        try await state.database.saveTagTransaction(transaction)
        var saved = row
        saved.title = "New"
        try await state.database.upsertTracks([saved])
        await state.reloadTracksFromDatabase()

        let isBack = await state.restoreTagTransaction(transaction)
        XCTAssertTrue(isBack)
        let inFile = try MetadataIO.readTrack(at: URL(fileURLWithPath: songs[0].filePath), sourceID: nil).track
        XCTAssertEqual(inFile.title, "Old 0")
        let now = try await self.row(state, songs[0])
        XCTAssertEqual(now?.title, "Old 0")
        XCTAssertEqual(now?.rating, 80)
        XCTAssertEqual(now?.playCount, 7)
        XCTAssertEqual(now?.isLoved, true)
        XCTAssertEqual(now?.album, "Only In The Library")
        XCTAssertEqual(now?.userEditedFields, [TrackMetadataField.album.rawValue])
        XCTAssertEqual(now?.replayGainTrackDb, -6)
    }

    /// The song was moved after the edit, and another one has its old name now. Undo belongs to the moved one.
    func testUndoFollowsAMovedSongWhenAnotherOneHasItsOldName() async throws {
        let (state, songs, _) = try await written()
        let before = try Data(contentsOf: URL(fileURLWithPath: songs[0].filePath))
        var edited = songs[0]
        edited.title = "New"
        let isSaved = await state.commitTagEdits(updatedTracks: [edited], operationName: "Title")
        XCTAssertTrue(isSaved)
        let transaction = try XCTUnwrap(state.tagTransactions.first)
        let oldPlace = songs[0].filePath
        let newPlace = oldPlace.replacingOccurrences(of: "song0", with: "moved")
        let move = FileMoveRecord(trackID: songs[0].id, sourcePath: oldPlace, destinationPath: newPlace)
        let count = try await state.executeFileOrganization(moves: [move], removeEmptySourceDirs: false)
        XCTAssertEqual(count, 1)
        try TestFixtures.writeTaggedWAV(to: URL(fileURLWithPath: oldPlace), title: "Another Song")
        let other = try Data(contentsOf: URL(fileURLWithPath: oldPlace))

        let isBack = await state.restoreTagTransaction(transaction)
        XCTAssertTrue(isBack)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: newPlace)), before)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: oldPlace)), other)
        let now = try await row(state, songs[0])
        XCTAssertEqual(now?.filePath, newPlace)
        XCTAssertEqual(now?.title, "Old 0")
    }
}
