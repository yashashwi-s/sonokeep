import AppKit
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// What is typed into the inspector is saved to the right song, and nothing typed gets lost.
@MainActor
final class InspectorEditTests: XCTestCase {
    /// A field typed again in other letters used to look saved, and its old value came back.
    func testACustomFieldTypedInOtherLettersIsSaved() throws {
        var song = Track(filePath: "/Music/1.flac", format: .flac, title: "Song")
        song.customFields = ["Mood Color": ["Red"]]
        var draft = InspectorTagsDraftSnapshot.empty(for: [song])
        let key = InspectorTagsDraftSnapshot.customKey(for: "MOOD COLOR", among: ["Mood Color"])
        draft.customRows = [.init(key: key, value: "Blue")]
        draft.dirtyFields = ["custom:\(key)"]
        let saved = try XCTUnwrap(draft.buildCommitPayload(tracksByID: [:])?.tracks.first)
        XCTAssertEqual(saved.customFields, ["Mood Color": ["Blue"]])
        XCTAssertEqual(InspectorTagsDraftSnapshot.customKey(for: "New", among: ["Mood Color"]), "New")
    }

    /// The songs of a CUE album share one file. "Save .lrc" put the words of one beside it, and every other song showed them.
    func testWordsOfASongInACueAlbumGetNoFileOfTheirOwn() {
        var song = Track(filePath: "/Music/Album.flac", format: .flac, title: "Song")
        XCTAssertTrue(InspectorLyricsTab.canHaveOwnFile(song))
        song.cueSheetPath = "/Music/Album.cue"
        song.cueTrackNumber = 2
        XCTAssertFalse(InspectorLyricsTab.canHaveOwnFile(song))
    }

    func testAGainWithoutAPeakShowsNoPeak() {
        XCTAssertEqual(InspectorDetailsAndQualityTab.gainText(-6.5, peak: nil), shownNumber("%+.2f dB", -6.5))
        XCTAssertEqual(InspectorDetailsAndQualityTab.gainText(-6.5, peak: 0.5), shownNumber("%+.2f dB (pk %.4f)", -6.5, 0.5))
    }

    /// "abc" as the year was dropped, the old year came back, and the message said that the edit was saved.
    func testTextThatIsNoNumberIsNotSavedWithoutAWord() {
        var draft = InspectorTagsDraftSnapshot.empty(for: [Track(filePath: "/Music/1.flac", format: .flac, title: "Song")])
        draft.year = "'99"
        XCTAssertNil(draft.fieldWithoutValidNumber, "nobody typed there")
        draft.dirtyFields = ["year"]
        XCTAssertEqual(draft.fieldWithoutValidNumber, String(localized: "Year"))
        for (text, isValid) in [("1999", true), ("1999-05-01", true), (" 1999 ", true), ("", true), ("  ", true), ("nineteen", false)] {
            draft.year = text
            XCTAssertEqual(draft.fieldWithoutValidNumber == nil, isValid, text)
        }
        draft.dirtyFields = ["trackNumber", "bpm"]
        draft.trackNumber = "3/12"
        draft.bpm = "120,5"
        XCTAssertNil(draft.fieldWithoutValidNumber)
        draft.bpm = "fast"
        XCTAssertEqual(draft.fieldWithoutValidNumber, "BPM")
        draft.trackNumber = "A1"
        XCTAssertNotEqual(draft.fieldWithoutValidNumber, "BPM")
        XCTAssertNotNil(draft.fieldWithoutValidNumber)
    }

    // MARK: - While the files are written

    func testOnlyWhatWasTypedAfterSavingStaysUnsaved() throws {
        let song = Track(filePath: "/Music/1.flac", format: .flac, title: "Song", album: "Album", genres: ["Rock"])
        var saved = InspectorTagsDraftSnapshot.empty(for: [song])
        saved.title = "New"
        saved.genres = ["Jazz"]
        saved.dirtyFields = ["title", "genres"]
        saved.mixedFields = ["title", "year"]
        XCTAssertNil(saved.editsMade(since: saved))

        var now = saved
        now.album = "Other"
        now.genres = ["Jazz", "Blues"]
        now.dirtyFields = ["title", "genres", "album"]
        let rest = try XCTUnwrap(now.editsMade(since: saved))
        XCTAssertEqual(rest.dirtyFields, ["genres", "album"])
        XCTAssertEqual(rest.mixedFields, ["year"], "all songs have the same title now")
        let next = try XCTUnwrap(rest.buildCommitPayload(tracksByID: [:])?.tracks.first)
        XCTAssertEqual(next.title, "Song", "the title is saved already")
        XCTAssertEqual(next.album, "Other")
        XCTAssertEqual(next.genres, ["Jazz", "Blues"])
    }

    /// Two songs with real files, the first one selected, and the inspector's tags beside them.
    private func inspector() async throws -> (robot: MacRobot, songs: [Track]) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepInspector-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let songs = try ["First Song", "Second Song"].enumerated().map { number, title -> Track in
            let url = folder.appendingPathComponent("song\(number).wav")
            try TestFixtures.writeTaggedWAV(to: url, title: title, album: "Album \(number)")
            return try MetadataIO.readTrack(at: url, sourceID: nil).0
        }
        let robot = try await MacRobot(tracks: songs) { state in
            state.preferences.tagWritePolicy = .canWriteTags
            state.preferences.hasAnsweredFirstTagEditPrompt = true
            state.destination = .allTracks
            state.inspectorTab = .tags
        }
        // Fields take the keyboard only in a window that is on the screen.
        await robot.show()
        robot.state.selectedTrackIDs = [songs[0].id]
        robot.state.setStudioRightPanel(.artworkInspector)
        let isOpen = await eventually { await robot.settle(0.05); return field("First Song", robot) != nil }
        XCTAssertTrue(isOpen)
        return (robot, songs)
    }

    /// The inspector's field that says `text`.
    private func field(_ text: String, _ robot: MacRobot) -> NSTextField? {
        robot.views(NSTextField.self).first { field in
            guard field.isEditable, field.stringValue == text else { return false }
            var parent = field.superview
            while let view = parent {
                if view is NSTableView { return false }
                parent = view.superview
            }
            return true
        }
    }

    private func type(_ text: String, into value: String, _ robot: MacRobot) async throws {
        XCTAssertTrue(robot.window.makeFirstResponder(try XCTUnwrap(field(value, robot), value)))
        let editor = try XCTUnwrap(robot.window.firstResponder as? NSTextView, robot.focus)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        await robot.settle(0.1)
    }

    /// Save, then a click on the next song before the file is written: the first song's tags used to stay under the
    /// second song's name.
    func testTheNextSongClickedWhileSavingShowsItsOwnTags() async throws {
        let (robot, songs) = try await inspector()
        defer { robot.close() }
        let state = robot.state
        try await type("Renamed", into: "First Song", robot)
        XCTAssertTrue(state.inspectorTagsDraftCoordinator.hasUnsavedChanges)
        state.onBeforeSavingTagsForTesting = { [weak state] in
            state?.onBeforeSavingTagsForTesting = nil
            state?.selectedTrackIDs = [songs[1].id]
            await robot.settle(0.2)
        }
        _ = await state.inspectorTagsDraftCoordinator.apply()
        XCTAssertNil(state.onBeforeSavingTagsForTesting, "the file was written")
        await robot.settle(0.4)
        XCTAssertNotNil(field("Second Song", robot))
        XCTAssertNil(field("Renamed", robot))
        XCTAssertFalse(state.inspectorTagsDraftCoordinator.hasUnsavedChanges)
        let stored = try await state.database.fetchTracks(ids: songs.map(\.id))
        XCTAssertEqual(Set(stored.map(\.title)), ["Renamed", "Second Song"])
    }

    /// What is typed while the file is written used to disappear when the writing was done.
    func testWhatIsTypedWhileSavingIsKept() async throws {
        let (robot, songs) = try await inspector()
        defer { robot.close() }
        let state = robot.state
        try await type("Renamed", into: "First Song", robot)
        state.onBeforeSavingTagsForTesting = { [weak state] in
            state?.onBeforeSavingTagsForTesting = nil
            do { try await self.type("Other Album", into: "Album 0", robot) } catch { XCTFail("\(error)") }
        }
        _ = await state.inspectorTagsDraftCoordinator.apply()
        await robot.settle(0.4)
        XCTAssertNotNil(field("Other Album", robot))
        XCTAssertEqual(state.inspectorTagsDraftCoordinator.currentDraft?()?.dirtyFields, ["album"])
        XCTAssertTrue(state.inspectorTagsDraftCoordinator.hasUnsavedChanges)

        _ = await state.inspectorTagsDraftCoordinator.apply()
        await robot.settle(0.2)
        XCTAssertFalse(state.inspectorTagsDraftCoordinator.hasUnsavedChanges)
        let stored = try await state.database.fetchTracks(ids: [songs[0].id]).first
        XCTAssertEqual(stored?.title, "Renamed")
        XCTAssertEqual(stored?.album, "Other Album")
    }

    /// A song with unsaved tags can still be rated in the list or the player. The old stars used to stay.
    func testStarsAndHeartFollowWhileTagsAreUnsaved() async throws {
        let (robot, songs) = try await inspector()
        defer { robot.close() }
        let state = robot.state
        try await type("Renamed", into: "First Song", robot)
        await state.setTrackRating(trackID: songs[0].id, rating: 80)
        await state.setTrackLoved(trackID: songs[0].id, isLoved: true)
        await robot.settle(0.3)
        let draft = try XCTUnwrap(state.inspectorTagsDraftCoordinator.currentDraft?())
        XCTAssertEqual(draft.rating, 80)
        XCTAssertTrue(draft.isLoved)
        XCTAssertEqual(draft.title, "Renamed")
        XCTAssertEqual(draft.dirtyFields, ["title"])
    }

    // MARK: - Songs removed while they are edited

    private func library(_ count: Int, virtualized: Bool = false) async throws -> (state: AppState, songs: [Track]) {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = .neverModifyFiles
        state.preferences.hasAnsweredFirstTagEditPrompt = true
        if virtualized { state.virtualizationThreshold = 2 }
        let songs = (0..<count).map { Track(filePath: "/Music/\($0).flac", format: .flac, isLossless: true, title: "Song \($0)") }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        return (state, songs)
    }

    /// Saving held edits used to put a removed song back into the library, without its playlists.
    func testEditsOfARemovedSongDoNotBringItBack() async throws {
        let (state, songs) = try await library(3)
        var draft = InspectorTagsDraftSnapshot.empty(for: Array(songs.prefix(2)))
        draft.album = "New Album"
        draft.dirtyFields = ["album"]
        await state.removeTracksFromLibrary([songs[0].id])

        let both = await state.commitPayload(of: draft)
        let payload = try XCTUnwrap(both)
        XCTAssertEqual(payload.tracks.map(\.id), [songs[1].id])
        let isSaved = await state.commitTagEdits(updatedTracks: payload.tracks, operationName: "Album")
        XCTAssertTrue(isSaved)
        let left = try await state.database.fetchTracks(ids: songs.map(\.id))
        XCTAssertEqual(Set(left.map(\.id)), [songs[1].id, songs[2].id])

        draft.heldTracks = [songs[0]]
        let none = await state.commitPayload(of: draft)
        XCTAssertNil(none)
        let gone = await state.rowToEdit(songs[0])
        XCTAssertNil(gone, "the same for its lyrics")
        let kept = await state.rowToEdit(songs[1])
        XCTAssertEqual(kept?.album, "New Album")
    }

    /// In a large library a second window kept removed songs selected, and its inspector went on showing them.
    func testRemovedSongsLeaveTheSelectionOfEveryWindow() async throws {
        let (state, songs) = try await library(6, virtualized: true)
        XCTAssertTrue(state.isVirtualizedLibraryMode)
        let second = state.makeSecondaryBrowserState()
        for window in [state, second] {
            window.selectedTrackIDs = [songs[0].id, songs[1].id]
            let isRead = await eventually { window.resolvedSelectedTracks.count == 2 }
            XCTAssertTrue(isRead)
        }
        await second.removeTracksFromLibrary([songs[0].id])
        for (name, window) in [("first", state), ("second", second)] {
            XCTAssertEqual(window.selectedTrackIDs, [songs[1].id], name)
            XCTAssertNil(window.resolvedTrackCache[songs[0].id], name)
            XCTAssertEqual(window.selectedTracks.map(\.id), [songs[1].id], name)
        }
    }

    // MARK: - Editing in the list

    /// In a large library, a heart given while a title was edited in the list was taken back when the editing ended.
    func testAnEditInTheListKeepsWhatHappenedMeanwhile() async throws {
        let songs = (0..<4).map { Track(filePath: "/Music/\($0).flac", format: .flac, isLossless: true, title: "Song \($0)", genres: ["Rock"]) }
        let robot = try await MacRobot(tracks: songs) { state in
            state.preferences.tagWritePolicy = .neverModifyFiles
            state.preferences.hasAnsweredFirstTagEditPrompt = true
            state.virtualizationThreshold = 2
            state.sortSpec = TrackSortSpec(field: "title", ascending: true)
            state.destination = .allTracks
            await state.reloadTracksFromDatabase()
        }
        defer { robot.close() }
        let state = robot.state
        let isShown = await eventually { await robot.settle(0.05); return robot.table?.numberOfRows == 4 }
        XCTAssertTrue(isShown)
        await robot.show()
        var table = try XCTUnwrap(robot.table)
        let first = table
        // The page can put a new table in place of the first one while the songs are read. The old one no longer answers.
        var isEditing = false
        for _ in 0..<5 where !isEditing {
            table = try XCTUnwrap(robot.table)
            robot.window.makeFirstResponder(table)
            table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            await robot.settle(0.2)
            table.onOptionReturnPressed?()
            isEditing = await eventually(within: 2) { await robot.settle(0.05); return robot.isTyping }
        }
        XCTAssertTrue(isEditing, "\(robot.focus), rows \(table.numberOfRows), selected \(table.selectedRow), "
            + "in the window \(table.window != nil), another table \(table !== first), "
            + "edited \(table.editedRow), editing \(table.isEditingInline?() ?? false)")
        await state.setTrackLoved(trackID: songs[1].id, isLoved: true)
        var elsewhere = songs[1]
        elsewhere.isLoved = true
        elsewhere.genres = ["Jazz"]
        try await state.database.upsertTracks([elsewhere])

        let editor = try XCTUnwrap(robot.window.firstResponder as? NSTextView, robot.focus)
        editor.selectAll(nil)
        editor.insertText("Renamed", replacementRange: editor.selectedRange())
        robot.window.makeFirstResponder(table)
        var stored: Track?
        for _ in 0..<100 {
            await robot.settle(0.05)
            stored = try await state.database.fetchTrack(id: songs[1].id)
            if stored?.title == "Renamed" { break }
        }
        XCTAssertEqual(stored?.title, "Renamed")
        XCTAssertEqual(stored?.isLoved, true)
        XCTAssertEqual(stored?.genres, ["Jazz"])
    }

    // MARK: - Physical editions

    /// Editing the notes of a record used to change what its songs are to it, and gave it a purchase date.
    func testEditingAnEditionKeepsItsLinksAndItsDate() async throws {
        let (state, songs) = try await library(1)
        let edition = PhysicalEdition(artist: "Artist", title: "Record", format: .lp12)
        await state.savePhysicalEdition(edition, linkedTrackIDs: [songs[0].id], role: .needleDrop)
        XCTAssertEqual(PhysicalEditionEditorSheet.linkRole(of: edition, in: state.physicalEditionLinksByEditionID), .needleDrop)
        XCTAssertEqual(PhysicalEditionEditorSheet.linkRole(of: nil, in: state.physicalEditionLinksByEditionID), .matchedRelease)
        var undated = edition
        undated.acquiredOn = nil
        XCTAssertNil(PhysicalEditionEditorSheet.acquiredOn(undated))
        XCTAssertNotNil(PhysicalEditionEditorSheet.acquiredOn(nil))
    }

    func testATempoWithADecimalPlaceIsSaved() {
        let song = Track(filePath: "/Music/1.flac", format: .flac, title: "Song")
        for (typed, expected) in [("128", 128), ("120.5", 121), ("99,4", 99), ("inf", nil), ("fast", nil)] as [(String, Int?)] {
            var draft = InspectorTagsDraftSnapshot.empty(for: [song])
            draft.bpm = typed
            draft.dirtyFields = ["bpm"]
            XCTAssertEqual(draft.buildCommitPayload(tracksByID: [:])?.tracks.first?.bpm, expected, typed)
        }
    }
}
