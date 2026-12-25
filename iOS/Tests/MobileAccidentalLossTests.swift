import XCTest
@testable import SonoKeepAudio
import SonoKeepCore
@testable import SonoKeep

/// Things a person lost by accident: with Undo, with a name used twice, with one careless tap.
@MainActor
final class MobileAccidentalLossTests: XCTestCase {
    private func makePlayer() throws -> MobilePlaybackController {
        MobilePlaybackController(
            database: try LibraryDatabase(inMemory: true),
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: FileManager.default.temporaryDirectory,
            userDefaults: try XCTUnwrap(UserDefaults(suiteName: "audio.sonokeep.tests.loss.\(UUID().uuidString)")),
            enableSystemIntegration: false
        )
    }

    private func sound(_ preamp: Double) -> EQSettings {
        EQSettings(isEnabled: true, presetID: "custom", preampDb: preamp)
    }

    /// Two headphones, only the first with a sound of its own. Undo there took the sound of the second one back too.
    func testUndoForOneHeadphoneLeavesTheSoundOfTheOthersAlone() throws {
        let player = try makePlayer()
        player.updateEQSettings(sound(-1), for: .bluetooth)
        player.setUseDeviceEQOverride(true, forDeviceName: "First", fallbackRoute: .bluetooth)
        player.updateEQSettings(sound(-2), for: .bluetooth, deviceName: "First")
        player.updateEQSettings(sound(-5), for: .bluetooth, deviceName: "Second")

        player.undoLastEQChange(for: .bluetooth, deviceName: "First")
        XCTAssertEqual(player.perRouteEQ.settings(for: .bluetooth, deviceName: "First").preampDb, -1)
        XCTAssertEqual(player.perRouteEQ.settings(for: .bluetooth, deviceName: "Second").preampDb, -5)

        // The first change was the sound of its own. It goes, and the one of the route stays as it is now.
        player.undoLastEQChange(for: .bluetooth, deviceName: "First")
        XCTAssertFalse(player.hasDeviceEQOverride(for: "First"))
        XCTAssertEqual(player.perRouteEQ.settings(for: .bluetooth).preampDb, -5)

        player.undoLastEQChange(for: .bluetooth)
        XCTAssertEqual(player.perRouteEQ.settings(for: .bluetooth).preampDb, -1)
    }

    /// Saving under a name that is taken replaced the older preset without a word. The page asks when this finds one.
    func testAPresetNameThatIsTakenIsNoticed() throws {
        let player = try makePlayer()
        XCTAssertNil(player.customEQPreset(named: "Kitchen"))
        let kitchen = player.saveCustomEQPreset(name: "Kitchen", from: sound(-3))
        XCTAssertEqual(player.customEQPreset(named: " kitchen ")?.id, kitchen.id)
        XCTAssertNil(player.customEQPreset(named: "Kitchen 2"))

        XCTAssertNil(player.customEQPreset(named: " "))
        let unnamed = player.saveCustomEQPreset(name: "", from: sound(-4))
        XCTAssertEqual(player.customEQPreset(named: " ")?.id, unnamed.id)
    }

    /// A note written after an album was renamed was gone from its page when the new name was undone.
    func testANoteWrittenUnderTheNewNameSurvivesUndo() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let song = Track(filePath: "/a.flac", title: "Song", artists: ["Artist"], album: "Low Tyde", albumArtists: ["Artist"])
        try await database.upsertTracks([song])
        let suite = "audio.sonokeep.tests.loss.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MobileLibraryStore(database: database, inMemory: true, userDefaults: defaults)
        await store.reload()
        let notes = store.albumNotesStore
        let old = try XCTUnwrap(store.album(containing: song.id))
        _ = try await notes.save(
            albumKey: old.id, albumTitle: old.title, albumArtist: old.albumArtist, note: "Bought in Lisbon",
            updatedAt: Date(timeIntervalSinceNow: -60)
        )

        var draft = MobileTagEditDraft()
        draft.album = .set("Low Tide")
        try await store.applyTagEdits(draft, to: [song.id])
        let renamed = try XCTUnwrap(store.album(containing: song.id))
        XCTAssertNotEqual(renamed.id, old.id)
        _ = try await notes.save(
            albumKey: renamed.id, albumTitle: renamed.title, albumArtist: renamed.albumArtist,
            note: "Bought in Lisbon, first pressing", updatedAt: Date(timeIntervalSinceNow: 60)
        )

        try await store.undoTagEdit(try XCTUnwrap(store.tagUndo.edits.last))
        XCTAssertEqual(store.album(containing: song.id)?.id, old.id)
        let shown = await notes.note(forKey: old.id)
        XCTAssertEqual(shown?.note, "Bought in Lisbon, first pressing")
    }

    /// The Mac may have changed the note under the old name. The older copy must not win over it.
    func testUndoKeepsANewerNoteUnderTheOldName() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let song = Track(filePath: "/a.flac", title: "Song", artists: ["Artist"], album: "Low Tyde", albumArtists: ["Artist"])
        try await database.upsertTracks([song])
        let suite = "audio.sonokeep.tests.loss.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MobileLibraryStore(database: database, inMemory: true, userDefaults: defaults)
        await store.reload()
        let notes = store.albumNotesStore
        let old = try XCTUnwrap(store.album(containing: song.id))
        _ = try await notes.save(albumKey: old.id, albumTitle: old.title, albumArtist: old.albumArtist, note: "First")

        var draft = MobileTagEditDraft()
        draft.album = .set("Low Tide")
        try await store.applyTagEdits(draft, to: [song.id])
        _ = try await notes.save(
            albumKey: old.id, albumTitle: old.title, albumArtist: old.albumArtist, note: "From the Mac",
            updatedAt: Date(timeIntervalSinceNow: 60)
        )
        try await store.undoTagEdit(try XCTUnwrap(store.tagUndo.edits.last))
        let shown = await notes.note(forKey: old.id)
        XCTAssertEqual(shown?.note, "From the Mac")
    }
}
