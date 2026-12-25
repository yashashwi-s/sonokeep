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
        await robot.click(try XCTUnwrap(field(value, robot), value))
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
        var failure: Error?
        state.onBeforeSavingTagsForTesting = { [weak state] in
            state?.onBeforeSavingTagsForTesting = nil
            do { try await self.type("Other Album", into: "Album 0", robot) } catch { failure = error }
        }
        _ = await state.inspectorTagsDraftCoordinator.apply()
        XCTAssertNil(failure)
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
}
