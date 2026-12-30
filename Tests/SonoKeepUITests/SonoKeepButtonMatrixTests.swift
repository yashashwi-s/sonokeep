import Foundation
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepAudio
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

@MainActor
final class SonoKeepButtonMatrixTests: XCTestCase {

    private func makeIsolatedAppState() async throws -> (AppState, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepButtonMatrix-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let state = AppState(appDataDirectory: dir, inMemory: false)
        await state.ensureBootstrapped()
        return (state, dir)
    }

    // MARK: - 1. P0 CUE Sub-Track Disk Write Guard

    func testCueSubTrackEditStaysLibraryOnlyEvenUnderSafeTagWriting() async throws {
        let (state, dir) = try await makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Create a real backing WAV file and record its exact bytes
        let audioURL = dir.appendingPathComponent("album_image.wav")
        var wav = Data("RIFF".utf8)
        wav.append(contentsOf: [36, 0, 0, 0])
        wav.append(Data("WAVEfmt ".utf8))
        wav.append(contentsOf: [16, 0, 0, 0, 1, 0, 2, 0, 0x44, 0xAC, 0, 0, 0x10, 0xB1, 2, 0, 4, 0, 16, 0])
        wav.append(Data("data".utf8))
        wav.append(contentsOf: [0, 0, 0, 0])
        try wav.write(to: audioURL)
        let originalBytes = try Data(contentsOf: audioURL)

        let cueTrack = Track(
            filePath: audioURL.path,
            format: .wav,
            sampleRate: 44100,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 180,
            isLossless: true,
            cueSheetPath: dir.appendingPathComponent("album_image.cue").path,
            cueTrackNumber: 2,
            cueStartSeconds: 30,
            cueEndSeconds: 90,
            title: "Original Movement II",
            artists: ["Berlin Studio"],
            album: "Live Set"
        )
        try await state.database.upsertTrack(cueTrack)
        await state.reloadTracksFromDatabase()

        // Enable Safe Tag Writing
        state.preferences.tagWritePolicy = .canWriteTags

        // Direct SafeTagWriter call must refuse CUE sub-track
        let writer = SafeTagWriter(snapshotDirectory: dir.appendingPathComponent("Snaps"), backupMode: .tagRegionOnly)
        XCTAssertThrowsError(
            try writer.writeTrack(cueTrack, policy: .canWriteTags, operationName: "Direct CUE Write")
        ) { err in
            guard case SonoKeepError.readOnlyPolicyViolation = err else {
                XCTFail("Expected readOnlyPolicyViolation for CUE sub-track, got \(err)")
                return
            }
        }

        // AppState.commitTagEdits must partition CUE tracks into library-only, succeed, and leave disk untouched
        var edited = cueTrack
        edited.title = "Updated Movement II"
        let ok = await state.commitTagEdits(updatedTracks: [edited], operationName: "Edit Title")
        XCTAssertTrue(ok)
        XCTAssertEqual(state.tracksByID[cueTrack.id]?.title, "Updated Movement II")
        XCTAssertEqual(try Data(contentsOf: audioURL), originalBytes, "Shared CUE audio file must never be modified")
        XCTAssertEqual(state.tagTransactions.first?.modifiedFilesOnDisk, false)
    }

    // MARK: - 2. Domain UndoManager Integration (Edit -> Undo / Redo)

    func testUndoManagerReversesRatingLoveTagEditsAndPlaylistMutations() async throws {
        let (state, dir) = try await makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let undo = UndoManager()
        undo.groupsByEvent = false
        state.undoManager = undo

        let t1 = Track(filePath: dir.appendingPathComponent("t1.flac").path, format: .flac, title: "Alpha", artists: ["Artist A"], album: "Album 1", rating: 20, isLoved: false)
        let t2 = Track(filePath: dir.appendingPathComponent("t2.flac").path, format: .flac, title: "Beta", artists: ["Artist A"], album: "Album 1", rating: 40, isLoved: false)
        try await state.database.upsertTracks([t1, t2])
        await state.reloadTracksFromDatabase()

        // 1. Rating undo
        undo.beginUndoGrouping()
        await state.setTracksRating(trackIDs: [t1.id], rating: 100)
        undo.endUndoGrouping()
        XCTAssertEqual(state.tracksByID[t1.id]?.rating, 100)
        XCTAssertTrue(undo.canUndo)

        undo.undo()
        await eventually { state.tracksByID[t1.id]?.rating == 20 }
        XCTAssertEqual(state.tracksByID[t1.id]?.rating, 20)

        // 2. Love undo
        undo.beginUndoGrouping()
        await state.setTracksLoved(trackIDs: [t1.id], isLoved: true)
        undo.endUndoGrouping()
        XCTAssertEqual(state.tracksByID[t1.id]?.isLoved, true)

        undo.undo()
        await eventually { state.tracksByID[t1.id]?.isLoved == false }
        XCTAssertEqual(state.tracksByID[t1.id]?.isLoved, false)

        // 3. Tag edit undo (Library Only)
        var renamed = t1
        renamed.title = "Alpha Remastered"
        undo.beginUndoGrouping()
        let saved = await state.commitTagEdits(updatedTracks: [renamed], operationName: "Edit Title")
        undo.endUndoGrouping()
        XCTAssertTrue(saved)
        XCTAssertEqual(state.tracksByID[t1.id]?.title, "Alpha Remastered")

        undo.undo()
        await eventually { state.tracksByID[t1.id]?.title == "Alpha" }
        XCTAssertEqual(state.tracksByID[t1.id]?.title, "Alpha")

        // 4. Playlist add / reorder / remove undo
        await state.createManualPlaylist(name: "Test Mix", trackIDs: [t1.id])
        let playlistID = try XCTUnwrap(state.manualPlaylists.first?.id)

        undo.beginUndoGrouping()
        await state.addTracks([t2.id], toManualPlaylist: playlistID)
        undo.endUndoGrouping()
        XCTAssertEqual(state.manualPlaylists.first(where: { $0.id == playlistID })?.trackIDs, [t1.id, t2.id])

        undo.beginUndoGrouping()
        await state.reorderManualPlaylistTracks(playlistID: playlistID, orderedTrackIDs: [t2.id, t1.id])
        undo.endUndoGrouping()
        XCTAssertEqual(state.manualPlaylists.first(where: { $0.id == playlistID })?.trackIDs, [t2.id, t1.id])

        undo.undo()
        await eventually { state.manualPlaylists.first(where: { $0.id == playlistID })?.trackIDs == [t1.id, t2.id] }
        XCTAssertEqual(state.manualPlaylists.first(where: { $0.id == playlistID })?.trackIDs, [t1.id, t2.id])

        undo.undo()
        await eventually { state.manualPlaylists.first(where: { $0.id == playlistID })?.trackIDs == [t1.id] }
        XCTAssertEqual(state.manualPlaylists.first(where: { $0.id == playlistID })?.trackIDs, [t1.id])
    }

    // MARK: - 3. Cross-Window Forwarding & Layout Sheets

    func testSecondaryWindowDynamicCallbackForwardingAndSaveLayout() async throws {
        let (primary, dir) = try await makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Create secondary BEFORE delegate installs callbacks on primary
        let secondary = primary.makeSecondaryBrowserState()

        var miniPlayerToggled = 0
        var browserFronted = 0
        primary.onToggleMiniPlayerRequested = { miniPlayerToggled += 1 }
        primary.onOpenBrowserWindowRequested = { browserFronted += 1 }

        secondary.toggleMiniPlayer()
        secondary.openOrFrontBrowserWindow()

        XCTAssertEqual(miniPlayerToggled, 1, "Secondary window must forward toggleMiniPlayer dynamically to primary")
        XCTAssertEqual(browserFronted, 1, "Secondary window must forward openOrFrontBrowserWindow dynamically to primary")

        // ActiveSheet.saveLayout & layout persistence
        primary.activeSheet = .saveLayout
        XCTAssertEqual(primary.activeSheet, .saveLayout)
        await primary.saveCurrentAsLayout(name: "Mastering Desk")
        XCTAssertTrue(primary.savedLayouts.contains(where: { $0.name == "Mastering Desk" }))
    }

    // MARK: - 4. Help Book, Shortcut Catalog & Zero-Em-Dash Invariant

    func testHelpTopicsShortcutCatalogAndZeroEmDashPolicy() {
        XCTAssertGreaterThanOrEqual(HelpTopic.allCases.count, 9)
        for topic in HelpTopic.allCases {
            XCTAssertFalse(topic.title.isEmpty)
            XCTAssertFalse(topic.icon.isEmpty)
            XCTAssertFalse(topic.summary.isEmpty)
            XCTAssertFalse(topic.title.contains("\u{2014}") || topic.title.contains("\u{2013}"))
            XCTAssertFalse(topic.summary.contains("\u{2014}") || topic.summary.contains("\u{2013}"))
        }

        XCTAssertGreaterThanOrEqual(ShortcutCatalog.all.count, 30)
        let uniqueIDs = Set(ShortcutCatalog.all.map(\.id))
        XCTAssertEqual(uniqueIDs.count, ShortcutCatalog.all.count, "ShortcutCatalog entries must have unique IDs")
        for entry in ShortcutCatalog.all {
            XCTAssertFalse(entry.action.isEmpty)
            XCTAssertFalse(entry.keys.isEmpty)
            XCTAssertFalse(entry.action.contains("\u{2014}") || entry.action.contains("\u{2013}"))
            XCTAssertFalse(entry.note.contains("\u{2014}") || entry.note.contains("\u{2013}"))
        }

        let layouts = ShortcutCatalog.all.first { $0.keys.contains("⌃⌘1") }
        for kind in BuiltInLayoutKind.allCases {
            XCTAssertTrue(layouts?.note.contains(kind.displayName) == true, "Help does not name the layout \(kind.displayName)")
        }

        for token in SearchScopeToken.builtIns {
            XCTAssertFalse(token.description.contains("\u{2014}") || token.description.contains("\u{2013}"))
        }
    }
}
