import AppKit
import Combine
import SonoKeepTestSupport
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// Bugs found by the audit of 23 December 2026 in the Mac app's everyday actions.
@MainActor
final class EverydayUseRegressionTests: XCTestCase {

    private func makeState(songs: Int) async throws -> (AppState, [Track]) {
        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()
        let tracks = (1...songs).map { Track(filePath: "/Music/everyday/\($0).flac", title: "Song \($0)") }
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()
        return (state, tracks)
    }

    func testRemovedSongsLeaveThePlayQueue() async throws {
        let (state, songs) = try await makeState(songs: 5)
        state.queueManager.replaceQueue(songs.map(\.id), startAt: 0)
        state.syncQueueSnapshot()
        await state.removeTracksFromLibrary([songs[1].id, songs[2].id, songs[3].id])
        XCTAssertEqual(state.queueManager.queue, [songs[0].id, songs[4].id])
        XCTAssertEqual(state.queueTrackIDs, [songs[0].id, songs[4].id])
        XCTAssertEqual(state.queueManager.currentIndex, 0)
    }

    func testQueueUndoKeepsTheSongPlayingNowAndTheRepeatMode() async throws {
        let (state, songs) = try await makeState(songs: 6)
        let firstFive = Array(songs.prefix(5).map(\.id))
        state.queueManager.replaceQueue(firstFive, startAt: 0)
        state.syncQueueSnapshot()
        state.currentTrack = songs[0]
        state.appendToQueue([songs[5]])
        XCTAssertEqual(state.queueManager.queue.count, 6)
        _ = state.queueManager.jumpTo(index: 3)
        state.syncQueueSnapshot()
        state.currentTrack = songs[3]
        state.repeatMode = .all
        let undone = await state.undoQueueMutation()
        XCTAssertTrue(undone)
        XCTAssertEqual(state.queueManager.queue, firstFive)
        XCTAssertEqual(state.queueManager.currentIndex, 3, "Undo must not move the play position")
        XCTAssertEqual(state.queueManager.repeatMode, .all)
    }

    func testTheQueuesUndoButtonAndCommandZMeanTheSameEdit() async throws {
        let (state, songs) = try await makeState(songs: 5)
        let undo = UndoManager()
        undo.groupsByEvent = false
        state.undoManager = undo
        func order() -> [Int] { state.queueManager.queue.compactMap { id in songs.firstIndex { $0.id == id } } }
        func add(_ index: Int) {
            undo.beginUndoGrouping()
            state.appendToQueue([songs[index]])
            undo.endUndoGrouping()
        }
        state.queueManager.replaceQueue([songs[0].id, songs[1].id], startAt: 0)
        state.syncQueueSnapshot()
        add(2)
        add(3)
        add(4)

        undo.undo()
        _ = await eventually { order() == [0, 1, 2, 3] }
        XCTAssertEqual(order(), [0, 1, 2, 3])
        undo.redo()
        _ = await eventually { order() == [0, 1, 2, 3, 4] }
        XCTAssertEqual(order(), [0, 1, 2, 3, 4])

        // The button takes back the last edit, so Command-Z must take back the one before it, and nothing older after that.
        let undone = await state.undoQueueMutation()
        XCTAssertTrue(undone)
        XCTAssertEqual(order(), [0, 1, 2, 3])
        undo.undo()
        _ = await eventually { order() == [0, 1, 2] }
        XCTAssertEqual(order(), [0, 1, 2])
        undo.undo()
        _ = await eventually { order() == [0, 1] }
        XCTAssertEqual(order(), [0, 1])
        XCTAssertFalse(undo.canUndo)
    }

    func testEveryWindowAndTabLeavesAPlaylistThatIsDeleted() async throws {
        let (state, songs) = try await makeState(songs: 3)
        await state.createManualPlaylist(name: "Slow", trackIDs: [songs[0].id])
        let playlist = try XCTUnwrap(state.manualPlaylists.first?.id)
        let other = state.makeSecondaryBrowserState()
        other.destination = .manualPlaylist(playlist)
        state.destination = .manualPlaylist(playlist)
        let first = state.activeTabID
        state.openNewTab(destination: .albums)

        await state.renameManualPlaylist(id: playlist, to: "Quiet")
        XCTAssertEqual(state.tabs.first { $0.id == first }?.title, "Quiet")

        await state.deleteManualPlaylist(id: playlist)
        XCTAssertEqual(state.destination, .albums)
        XCTAssertEqual(state.tabs.first { $0.id == first }?.destination, .allTracks)
        XCTAssertEqual(state.tabs.first { $0.id == first }?.title, SidebarDestination.allTracks.title)
        let left = await eventually { other.destination == .allTracks }
        XCTAssertTrue(left, "\(other.destination)")
    }

    func testTheLookCanBeChangedInASecondWindow() async throws {
        let (state, _) = try await makeState(songs: 1)
        state.hasStudioPassEntitlement = true
        let other = state.makeSecondaryBrowserState()
        other.hasStudioPassEntitlement = true
        other.editDetails {
            $0.patch.appearance = StudioAppearancePreferences(skin: .graphite, scheme: .dark)
            $0.text = .large
            $0.density = .compact
            $0.syncedArtworkFrame = .keyline
        }
        for window in [other, state] {
            XCTAssertEqual(window.preferences.studioAppearance?.skin, .graphite)
            XCTAssertEqual(window.preferences.textSize, .large)
            XCTAssertEqual(window.preferences.rowDensity, .compact)
            XCTAssertEqual(window.preferences.syncedStudioArtworkFrame, .keyline)
        }
        let profile = other.saveCurrentAsSyncedStudioProfile(named: "Evening")
        XCTAssertEqual(state.preferences.syncedStudioProfiles.map(\.id), [profile.id])
        XCTAssertEqual(other.preferences.activeSyncedStudioProfileID, profile.id)
        other.deleteSyncedStudioProfile(id: profile.id)
        XCTAssertTrue(state.preferences.syncedStudioProfiles.isEmpty)
        XCTAssertTrue(other.preferences.syncedStudioProfiles.isEmpty)
    }

    func testALayoutRenamedOrDeletedInAnotherWindowStaysThatWay() async throws {
        let (state, _) = try await makeState(songs: 1)
        let undo = UndoManager()
        undo.groupsByEvent = false
        let saved = await state.saveCurrentAsLayout(name: "Desk")
        let layout = try XCTUnwrap(saved)
        let other = state.makeSecondaryBrowserState()
        other.undoManager = undo

        await other.renameLayout(id: layout.id, to: "Table")
        state.showColumnBrowser.toggle()
        state.persistActiveLayoutEdits()
        await state.activeLayoutPersistTask?.value
        var names = try await state.database.fetchSavedLayouts().map(\.name)
        XCTAssertTrue(names.contains("Table"), "\(names)")
        XCTAssertFalse(names.contains("Desk"), "\(names)")

        undo.undo()
        let old = await eventually { other.savedLayouts.contains { $0.name == "Desk" } }
        XCTAssertTrue(old)
        XCTAssertTrue(undo.canRedo)
        undo.redo()
        let new = await eventually { other.savedLayouts.contains { $0.name == "Table" } }
        XCTAssertTrue(new)

        _ = await other.deleteLayout(id: layout.id)
        XCTAssertNotEqual(state.activeLayout.id, layout.id)
        state.persistActiveLayoutEdits()
        await state.activeLayoutPersistTask?.value
        names = try await state.database.fetchSavedLayouts().map(\.name)
        XCTAssertFalse(names.contains("Table"), "\(names)")

        undo.undo()
        let back = await eventually { state.activeLayout.id == layout.id && other.activeLayout.id == layout.id }
        XCTAssertTrue(back)
        XCTAssertTrue(state.savedLayouts.contains { $0.id == layout.id && $0.name == "Table" })
    }

    func testAnImportedSetupShowsAtOnceAndCanBeUndone() async throws {
        let (state, _) = try await makeState(songs: 1)
        let undo = UndoManager()
        undo.groupsByEvent = false
        state.undoManager = undo
        let layouts = state.savedLayouts, shortcuts = state.preferences.shortcutAssignments, look = state.studioAppearance
        let filters = state.activeLayout.showColumnBrowser
        state.showColumnBrowser = filters

        var setup = state.exportPortableSetupBundle()
        let shown = try XCTUnwrap(setup.savedLayouts.firstIndex { $0.id == state.activeLayout.id })
        setup.savedLayouts[shown].showColumnBrowser = !filters
        setup.smartPlaylists.append(SmartPlaylist(name: "From the other Mac"))
        setup.shortcutAssignments = [:]
        setup.studioAppearance = StudioAppearancePreferences(skin: .graphite, scheme: .dark)
        _ = try await state.importPortableSetupData(setup.encodeJSON())
        XCTAssertEqual(state.activeLayout.showColumnBrowser, !filters)
        XCTAssertEqual(state.showColumnBrowser, !filters)
        XCTAssertEqual(state.studioAppearance.skin, .graphite)

        undo.undo()
        let back = await eventually {
            state.showColumnBrowser == filters && !state.smartPlaylists.contains { $0.name == "From the other Mac" }
                && state.preferences.shortcutAssignments == shortcuts && state.studioAppearance.skin == look.skin
        }
        XCTAssertTrue(back)
        XCTAssertEqual(state.savedLayouts.map(\.showColumnBrowser), layouts.map(\.showColumnBrowser))
        undo.redo()
        let again = await eventually { state.showColumnBrowser == !filters && state.studioAppearance.skin == .graphite }
        XCTAssertTrue(again)
    }

    func testAnImportedLookCanBeUndone() async throws {
        let (state, _) = try await makeState(songs: 1)
        let undo = UndoManager()
        undo.groupsByEvent = false
        state.undoManager = undo
        let before = state.studioAppearance.skin
        XCTAssertNotEqual(before, .graphite)
        let look = StudioThemeDocument(name: "Night", appearance: StudioAppearancePreferences(skin: .graphite, scheme: .dark))
        _ = try state.importShareableSkinData(ShareableSkinBundle(theme: look).encodeJSON())
        XCTAssertEqual(state.studioAppearance.skin, .graphite)
        undo.undo()
        XCTAssertEqual(state.studioAppearance.skin, before)

        // One that needs the Studio Pass is a preview, and dropping it leaves nothing.
        let paid = StudioThemeDocument(name: "Record", appearance: StudioAppearancePreferences(skin: .vinyl, scheme: .dark))
        _ = try state.importShareableSkinData(ShareableSkinBundle(theme: paid).encodeJSON())
        XCTAssertNotNil(state.studioDraft)
        state.revertStudioPreview()
        XCTAssertEqual(state.studioAppearance.skin, before)
    }

    func testUndoingASetupTakesItsLayoutOutOfTheList() async throws {
        let (first, _) = try await makeState(songs: 1)
        for state in [first, first.makeSecondaryBrowserState()] {
            let undo = UndoManager()
            undo.groupsByEvent = false
            state.undoManager = undo
            let before = first.savedLayouts.map(\.id)
            state.trySetup(.minimalHiFiDeck, accent: false, size: true)
            state.commitStudioPreview()
            let made = state.activeLayout.id
            XCTAssertFalse(before.contains(made))
            let listed = await eventually { first.savedLayouts.contains { $0.id == made } && state.savedLayouts.contains { $0.id == made } }
            XCTAssertTrue(listed, "second window: \(state.isSecondaryWindow)")
            undo.undo()
            let gone = await eventually { first.savedLayouts.map(\.id) == before && state.savedLayouts.map(\.id) == before }
            XCTAssertTrue(gone, "second window: \(state.isSecondaryWindow)")
            undo.redo()
            let again = await eventually { first.savedLayouts.contains { $0.id == made } }
            XCTAssertTrue(again, "second window: \(state.isSecondaryWindow)")
        }
    }

    func testUndoingASmallChangeLeavesTheLayoutOfASetupAlone() async throws {
        let (state, _) = try await makeState(songs: 1)
        state.trySetup(.minimalHiFiDeck, accent: false, size: true)
        state.commitStudioPreview()
        let made = state.activeLayout.id
        let listed = await eventually { state.savedLayouts.contains { $0.id == made } }
        XCTAssertTrue(listed)
        state.applyBuiltInLayout(.songs, recordUndo: false)
        let filters = state.showColumnBrowser
        state.editDetails { $0.filters = !filters }
        state.commitStudioPreview()
        XCTAssertEqual(state.showColumnBrowser, !filters)
        let layout = try XCTUnwrap(state.savedLayouts.first { $0.id == made })
        state.applyLayout(layout, recordUndo: false)

        state.undoStudio()
        XCTAssertEqual(state.showColumnBrowser, filters)
        await state.activeLayoutPersistTask?.value
        await state.savedLayoutsTask?.value
        let kept = try await state.database.fetchSavedLayouts()
        XCTAssertTrue(kept.contains { $0.id == made }, "the setup's own layout is gone")
    }

    func testAnUndoneSetupDoesNotComeBackFromAnotherWindow() async throws {
        let (state, _) = try await makeState(songs: 1)
        let other = state.makeSecondaryBrowserState()
        let undo = UndoManager()
        undo.groupsByEvent = false
        other.undoManager = undo
        other.trySetup(.minimalHiFiDeck, accent: false, size: true)
        other.commitStudioPreview()
        let made = other.activeLayout
        let listed = await eventually { state.savedLayouts.contains { $0.id == made.id } }
        XCTAssertTrue(listed)
        state.applyLayout(made, recordUndo: false)
        undo.undo()
        await other.savedLayoutsTask?.value
        state.sortSpec = TrackSortSpec(field: "title", ascending: false)
        state.persistActiveLayoutEdits()
        await state.activeLayoutPersistTask?.value
        let left = try await state.database.fetchSavedLayouts()
        XCTAssertFalse(left.contains { $0.id == made.id })
    }

    func testRenamingABookmarkInASecondWindowKeepsTheStrip() async throws {
        let (state, songs) = try await makeState(songs: 1)
        state.currentTrack = songs[0]
        let other = state.makeSecondaryBrowserState()
        _ = await other.addBookmarkAtCurrentPosition()
        XCTAssertNotNil(state.bookmarkConfirmationDismissTask)
        other.keepBookmarkConfirmation()
        XCTAssertNil(state.bookmarkConfirmationDismissTask)
        XCTAssertNotNil(state.lastBookmarkConfirmation)
    }

    func testASecondWindowShowsWhatItAskedFor() async throws {
        let (state, songs) = try await makeState(songs: 3)
        state.latestHealthReport = nil
        let other = state.makeSecondaryBrowserState()
        state.queueManager.replaceQueue(songs.map(\.id), startAt: 0, tracksByID: state.tracksByID)
        state.syncQueueSnapshot()

        let saved = await other.saveCurrentQueueAsSession(name: "Evening")
        XCTAssertEqual(other.savedListeningSessions.map(\.id), [saved?.id])
        let third = state.makeSecondaryBrowserState()
        XCTAssertEqual(third.savedListeningSessions.map(\.id), [saved?.id], "A window opened later shows it as well")

        let keeps = other.keepPlayingInMenuBarOnClose
        other.setKeepPlayingInMenuBarOnClose(!keeps)
        XCTAssertEqual(other.keepPlayingInMenuBarOnClose, !keeps)
        XCTAssertEqual(state.keepPlayingInMenuBarOnClose, !keeps)
        other.setKeepPlayingInMenuBarOnClose(keeps)

        other.runHealthScan()
        XCTAssertTrue(other.isHealthScanning)
        let scanned = await eventually { other.latestHealthReport != nil && !other.isHealthScanning && state.latestHealthReport != nil }
        XCTAssertTrue(scanned)

        state.destination = .allTracks
        other.openTrackInRawTagWorkbench(songs[1])
        XCTAssertEqual(other.destination, .tagWorkbench)
        XCTAssertEqual(state.destination, .allTracks)
        other.openAudioUnitsChain()
        XCTAssertEqual(other.destination, .eqAndDSP)
        XCTAssertEqual(state.destination, .allTracks)

        state.isAnalyzingSonicLibrary = true
        XCTAssertTrue(other.isAnalyzingSonicLibrary)
        other.cancelSonicLibraryAnalysis()
        XCTAssertFalse(state.isAnalyzingSonicLibrary)
        XCTAssertFalse(other.isAnalyzingSonicLibrary)
    }

    func testACommandReachesOnlyTheWindowItWasGivenIn() async throws {
        let (state, _) = try await makeState(songs: 1)
        let other = state.makeSecondaryBrowserState()
        let note = Notification(name: .commandPaletteFileInbox, userInfo: ["stateID": ObjectIdentifier(other)])
        XCTAssertTrue(note.isMeant(for: other))
        XCTAssertFalse(note.isMeant(for: state))
        // No page may listen without asking.
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/SonoKeepUI")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.contains("publisher(for: .commandPalette") {
                XCTAssertTrue(lines[index + 1].contains("isMeant(for: appState)"), "\(file.lastPathComponent):\(index + 1)")
            }
        }
    }

    func testAHealthCheckAskedForDuringAnotherLooksAgain() async throws {
        let (state, _) = try await makeState(songs: 2)
        state.runHealthScan()
        XCTAssertTrue(state.isHealthScanning)
        state.allTracks = []
        state.runHealthScan()
        let done = await eventually { !state.isHealthScanning && state.latestHealthReport?.scannedTrackCount == 0 }
        XCTAssertTrue(done, "\(String(describing: state.latestHealthReport?.scannedTrackCount))")
    }

    func testAStoppedHealthCheckKeepsTheOldAnswer() throws {
        let songs = MacRobot.songs(200)
        let work = WorkCounter(total: songs.count)
        let found = try XCTUnwrap(AppState.checkHealth(of: songs, options: HealthScanOptions(), work: work))
        XCTAssertEqual(found.missing.count, 200)
        XCTAssertEqual(work.count.done, 200)
        let stopped = WorkCounter(total: songs.count)
        stopped.requestStop()
        XCTAssertNil(AppState.checkHealth(of: songs, options: HealthScanOptions(), work: stopped))
    }

    func testEveryColumnSortsBothWays() throws {
        var songs = MacRobot.songs(12)
        for index in songs.indices {
            let step = (index * 5) % 12 // every number once, in another order
            songs[index].title = "Song \(100 + step)"
            songs[index].artists = ["Artist \(step)"]
            songs[index].albumArtists = ["Band \(step)"]
            songs[index].album = "Album \(step)"
            songs[index].genres = ["Genre \(step)"]
            songs[index].composers = ["Composer \(step)"]
            songs[index].work = "Work \(step)"
            songs[index].discNumber = 1
            songs[index].trackNumber = step
            songs[index].year = 1_980 + step
            songs[index].durationSeconds = Double(60 + step)
            songs[index].rating = step
            songs[index].playCount = step
            songs[index].bitrateKbps = 100 + step
            songs[index].dateAdded = Date(timeIntervalSince1970: Double(step))
        }
        let titles = songs.map(\.title).sorted()
        for field in ["title", "artist", "albumArtist", "album", "genre", "composer", "work", "trackNumber", "year", "duration", "rating", "playCount", "bitrate", "dateAdded"] {
            for ascending in [true, false] {
                let sorted = AppState.staticSortTracks(songs, by: TrackSortSpec(field: field, ascending: ascending), virtualTags: [])
                XCTAssertEqual(sorted.map(\.title), ascending ? titles : titles.reversed(), "\(field) \(ascending)")
                XCTAssertEqual(AppState.staticSortTracks(sorted, by: TrackSortSpec(field: field, ascending: ascending), virtualTags: []).map(\.id), sorted.map(\.id))
            }
        }
        // Songs that are equal in the column are ordered by their title, whichever way the column goes.
        for index in songs.indices { songs[index].rating = 60 }
        for ascending in [true, false] {
            XCTAssertEqual(AppState.staticSortTracks(songs, by: TrackSortSpec(field: "rating", ascending: ascending), virtualTags: []).map(\.title), titles)
        }
    }

    func testSwitchingToCalmModeCanBeUndone() async throws {
        let (state, _) = try await makeState(songs: 1)
        let undo = UndoManager()
        undo.groupsByEvent = false
        state.undoManager = undo
        state.preferences.workspaceComplexityMode = .studio
        state.preferences.sidebarConfig.hiddenSections = [.browse]
        let sidebar = state.preferences.sidebarConfig
        state.applyWorkspaceComplexityMode(.standard)
        XCTAssertNotEqual(state.preferences.sidebarConfig, sidebar)
        undo.undo()
        XCTAssertEqual(state.preferences.workspaceComplexityMode, .studio)
        XCTAssertEqual(state.preferences.sidebarConfig, sidebar)
        undo.redo()
        XCTAssertEqual(state.preferences.workspaceComplexityMode, .standard)
        XCTAssertTrue(state.preferences.sidebarConfig.hiddenSections.contains(.tools))
    }

    func testNotesLoopsRecordsPresetsAndStationsComeBackWithUndo() async throws {
        let (state, songs) = try await makeState(songs: 2)
        let undo = UndoManager()
        undo.groupsByEvent = false
        state.undoManager = undo
        state.currentTrack = songs[0]

        let added = await state.addTrackMarginalia(trackID: songs[0].id, timestampSeconds: 12, note: "Listen to the bass")
        let note = try XCTUnwrap(added)
        await state.deleteTrackMarginalia(id: note.id, trackID: songs[0].id)
        XCTAssertTrue(state.trackMarginalia.isEmpty)
        undo.undo()
        let noteIsBack = await eventually { state.trackMarginalia.map(\.note) == ["Listen to the bass"] }
        XCTAssertTrue(noteIsBack)
        undo.redo()
        let noteIsGone = await eventually { state.trackMarginalia.isEmpty }
        XCTAssertTrue(noteIsGone)

        let edition = PhysicalEdition(albumKey: "band|night", artist: "Band", title: "Night", format: .reel, formatDescription: "LP")
        await state.savePhysicalEdition(edition, linkedTrackIDs: [songs[1].id])
        await state.deletePhysicalEdition(id: edition.id)
        XCTAssertTrue(state.physicalEditions.isEmpty)
        undo.undo()
        let recordIsBack = await eventually { state.physicalEditions.map(\.id) == [edition.id] && state.physicalEditionLinksByEditionID[edition.id]?.map(\.trackID) == [songs[1].id] }
        XCTAssertTrue(recordIsBack)

        let loop = TrackPracticeLoop(trackID: songs[0].id, trackPath: songs[0].filePath, name: "Solo", startSeconds: 1, endSeconds: 5)
        try await state.database.upsertPracticeLoop(loop)
        await state.deletePracticeLoop(id: loop.id)
        XCTAssertTrue(state.currentTrackPracticeLoops.isEmpty)
        undo.undo()
        let loopIsBack = await eventually { state.currentTrackPracticeLoops.map(\.name) == ["Solo"] }
        XCTAssertTrue(loopIsBack)

        var preset = try XCTUnwrap(state.eqPresets.first)
        preset.id = "own-preset"
        preset.name = "Living Room"
        preset.isBuiltIn = false
        state.eqPresets.append(preset)
        state.preferences.selectedEQPresetID = preset.id
        state.deleteEQPreset(id: preset.id)
        XCTAssertFalse(state.eqPresets.contains { $0.id == preset.id })
        undo.undo()
        XCTAssertEqual(state.eqPresets.last, preset)
        XCTAssertEqual(state.preferences.selectedEQPresetID, preset.id)
        undo.redo()
        XCTAssertFalse(state.eqPresets.contains { $0.id == preset.id })

        let name = "SonoKeepStationTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let station = try XCTUnwrap(InternetRadioStation.curatedDefaults.first)
        InternetRadioTunerView.changeStations(shown: [station], in: defaults) { $0.removeAll() }
        XCTAssertEqual(InternetRadioTunerView.putBack(station, at: 3, in: defaults).map(\.id), [station.id])
        XCTAssertEqual(InternetRadioTunerView.putBack(station, at: 0, in: defaults).map(\.id), [station.id], "Only once")
    }

    func testWhatComesBackWithUndoIsNewerThanItsDeletion() async throws {
        let (state, songs) = try await makeState(songs: 1)
        let undo = UndoManager()
        undo.groupsByEvent = false
        state.undoManager = undo
        state.currentTrack = songs[0]
        let long = Date(timeIntervalSince1970: 1_700_000_000)

        let loop = TrackPracticeLoop(trackID: songs[0].id, trackPath: songs[0].filePath, name: "Solo", startSeconds: 1, endSeconds: 5)
        try await state.database.upsertPracticeLoop(loop)
        let added = await state.addTrackMarginalia(trackID: songs[0].id, timestampSeconds: 12, note: "Listen to the bass")
        let note = try XCTUnwrap(added)
        let bookmark = TrackBookmark(trackID: songs[0].id, trackPath: songs[0].filePath, positionSeconds: 3, name: "Here", createdAt: long)
        try await state.database.upsertBookmark(bookmark)
        await state.reloadBookmarksCaches()

        let deleted = Date()
        await state.deletePracticeLoop(id: loop.id)
        undo.undo()
        let loopIsBack = await eventually { state.currentTrackPracticeLoops.contains { $0.id == loop.id && $0.updatedAt >= deleted } }
        XCTAssertTrue(loopIsBack)
        await state.deleteTrackMarginalia(id: note.id, trackID: songs[0].id)
        undo.undo()
        let noteIsBack = await eventually { state.trackMarginalia.contains { $0.id == note.id && $0.updatedAt >= deleted } }
        XCTAssertTrue(noteIsBack)
        undo.beginUndoGrouping()
        await state.deleteBookmark(id: bookmark.id)
        undo.endUndoGrouping()
        undo.undo()
        let bookmarkIsBack = await eventually { state.allBookmarks.contains { $0.id == bookmark.id && $0.createdAt >= deleted } }
        XCTAssertTrue(bookmarkIsBack)

        // Deleted a second time by an iPhone whose clock is five minutes ahead, before Undo was chosen here.
        let ahead = Date().addingTimeInterval(300)
        await state.deletePracticeLoop(id: loop.id)
        try await state.database.upsertSidecarTombstone(SidecarTombstone(
            entityKind: SidecarMergeEngine.EntityKind.practiceLoop, entityID: loop.id.uuidString, deletedAt: ahead, trackID: songs[0].id
        ))
        undo.undo()
        let isLaterThanThePhone = await eventually { state.currentTrackPracticeLoops.contains { $0.id == loop.id && $0.updatedAt > ahead } }
        XCTAssertTrue(isLaterThanThePhone)
    }

    func testUndoOfADeletedPresetKeepsRulesMadeSince() async throws {
        let (state, _) = try await makeState(songs: 1)
        let undo = UndoManager()
        undo.groupsByEvent = false
        state.undoManager = undo
        var preset = try XCTUnwrap(state.eqPresets.first)
        preset.id = "own-preset"
        preset.name = "Living Room"
        preset.isBuiltIn = false
        state.eqPresets.append(preset)
        state.addGenreEQRule(genreName: "Jazz", presetID: preset.id)
        state.deleteEQPreset(id: preset.id)
        XCTAssertFalse(state.preferences.autoEQRouting.genreRules.contains { $0.genreName == "Jazz" })
        state.undoManager = nil
        state.addGenreEQRule(genreName: "Rock", presetID: "flat")
        undo.undo()
        let genres = Set(state.preferences.autoEQRouting.genreRules.map(\.genreName))
        XCTAssertTrue(genres.isSuperset(of: ["Jazz", "Rock"]), "\(genres)")
    }

    func testATagEditKeepsWhatWasRatedOrPlayedMeanwhile() {
        let old = Track(filePath: "/Music/a.flac", title: "A")
        var now = old
        now.rating = 80
        now.isLoved = true
        now.playCount = 3
        now.lastPlayed = Date(timeIntervalSince1970: 1_700_000_000)
        var edited = old
        edited.title = "B"
        edited.keepWhatHappenedMeanwhile(since: old, now: now)
        XCTAssertEqual(edited.title, "B")
        XCTAssertEqual(edited.rating, 80)
        XCTAssertTrue(edited.isLoved)
        XCTAssertEqual(edited.playCount, 3)
        XCTAssertEqual(edited.lastPlayed, now.lastPlayed)
        var rated = old
        rated.rating = 40
        rated.keepWhatHappenedMeanwhile(since: old, now: now)
        XCTAssertEqual(rated.rating, 40, "The edit itself is about the rating")
    }

    func testARemovedEqualizerRuleComesBackWithUndo() async throws {
        let (state, _) = try await makeState(songs: 1)
        let undo = UndoManager()
        undo.groupsByEvent = false
        state.undoManager = undo
        state.addGenreEQRule(genreName: "Jazz", presetID: "flat")
        let rules = state.preferences.autoEQRouting.genreRules
        let rule = try XCTUnwrap(rules.first { $0.genreName == "Jazz" })
        state.removeGenreEQRule(id: rule.id)
        XCTAssertFalse(state.preferences.autoEQRouting.genreRules.contains { $0.id == rule.id })
        undo.undo()
        XCTAssertEqual(state.preferences.autoEQRouting.genreRules, rules)
        undo.redo()
        XCTAssertFalse(state.preferences.autoEQRouting.genreRules.contains { $0.id == rule.id })
    }

    func testTheKeyDialCountsTheKeysOfTheLibrary() async throws {
        let (state, songs) = try await makeState(songs: 3)
        var tagged = songs
        tagged[0].musicalKey = "8A"
        tagged[1].musicalKey = "8A"
        state.allTracks = tagged
        let counts = await state.makeSecondaryBrowserState().libraryHarmonicKeyCounts()
        XCTAssertEqual(counts, [HarmonicKey(camelotNumber: 8, isMajor: false): 2])
    }

    func testTheQueuePageOpensQuicklyWithTheWholeLibraryInTheQueue() async throws {
        XCTAssertEqual(FlowStripView.shownPlaces(count: 0, playing: nil), 0..<0)
        XCTAssertEqual(FlowStripView.shownPlaces(count: 100, playing: 99), 0..<100)
        XCTAssertEqual(FlowStripView.shownPlaces(count: 5_000, playing: nil), 0..<100)
        XCTAssertEqual(FlowStripView.shownPlaces(count: 5_000, playing: 2_000), 1_995..<2_095)
        XCTAssertEqual(FlowStripView.shownPlaces(count: 5_000, playing: 4_999), 4_900..<5_000)

        let robot = try await MacRobot(tracks: MacRobot.songs(5_000)) { state in
            state.destination = .allTracks
            state.queueManager.replaceQueue(state.allTracks.map(\.id), startAt: 20, tracksByID: state.tracksByID)
            state.syncQueueSnapshot()
        }
        defer { robot.close() }
        XCTAssertEqual(robot.state.queueTrackIDs.count, 5_000)
        let clock = ContinuousClock()
        let time = await clock.measure {
            robot.state.destination = .playQueue
            await robot.settle(0.3)
            robot.window.contentView?.layoutSubtreeIfNeeded()
        }
        XCTAssertLessThan(time, .seconds(4), "It took 5,000 columns, one for each song")
    }

    func testADroppedPlaylistSaysHowManySongsWereFound() async throws {
        let (state, songs) = try await makeState(songs: 2)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Trip-\(UUID().uuidString).m3u8")
        defer { try? FileManager.default.removeItem(at: file) }
        try "#EXTM3U\n\(songs[0].filePath)\n/Nowhere/Unknown Artist/Lost Song.flac\n".write(to: file, atomically: true, encoding: .utf8)
        await state.importPlaylistFile(file)
        XCTAssertEqual(state.manualPlaylists.first?.trackIDs, [songs[0].id])
        XCTAssertEqual(state.toast?.detail, "Matched 1 of 2 songs in your library.")
    }

    func testAPageOfARemovedMusicFolderIsLeft() async throws {
        let (state, _) = try await makeState(songs: 1)
        let source = LibrarySource(name: "Drive", rootPath: "/Volumes/Drive/Music")
        try await state.database.upsertSource(source)
        state.sources = try await state.database.fetchSources()
        state.destination = .source(source.id)
        await state.removeSource(source, deleteTracks: false)
        XCTAssertEqual(state.destination, .allTracks)
    }

    func testRemovingAFolderFromALargeLibraryEmptiesTheQueueToo() async throws {
        let state = AppState(inMemory: true)
        state.virtualizationThreshold = 3
        await state.ensureBootstrapped()
        let source = LibrarySource(name: "Drive", rootPath: "/Volumes/Drive/Music")
        try await state.database.upsertSource(source)
        let going = (1...4).map { number in
            var song = Track(filePath: "/Volumes/Drive/Music/\(number).flac", title: "Going \(number)")
            song.sourceID = source.id
            return song
        }
        let staying = Track(filePath: "/Music/stays.flac", title: "Stays")
        try await state.database.upsertTracks(going + [staying])
        await state.reloadTracksFromDatabase()
        XCTAssertTrue(state.isVirtualizedLibraryMode)
        state.queueManager.replaceQueue([going[0].id, staying.id, going[1].id], startAt: 1)
        state.syncQueueSnapshot()
        state.selectedTrackIDs = [going[2].id]
        await state.removeSource(source, deleteTracks: true)
        XCTAssertEqual(state.queueTrackIDs, [staying.id])
        XCTAssertTrue(state.selectedTrackIDs.isEmpty)
        XCTAssertEqual(state.libraryStats.totalTracks, 1)
        XCTAssertFalse(state.isVirtualizedLibraryMode)
        XCTAssertEqual(state.allTracks.map(\.id), [staying.id])
    }

    func testWhatSeveralSongsHaveInCommon() {
        var a = Track(filePath: "/a.flac", title: "A", artists: ["Ann", "Bob"]), b = Track(filePath: "/b.flac", title: "B", artists: ["Bob", "Cy"])
        a.album = "One"
        b.album = "One"
        XCTAssertEqual(SharedTrackValues.value(in: [a, b]) { $0.pointee.album }, "One")
        XCTAssertNil(SharedTrackValues.value(in: [a, b]) { $0.pointee.title })
        XCTAssertNil(SharedTrackValues.value(in: []) { $0.pointee.title })
        XCTAssertEqual(SharedTrackValues.value(in: [a, b]) { $0.pointee.comment ?? "" }, "")
        let artists = SharedTrackValues.list(in: [a, b]) { $0.pointee.artists }
        XCTAssertEqual(artists.common, ["Bob"])
        XCTAssertTrue(artists.isMixed)
        let genres = SharedTrackValues.list(in: [a, b]) { $0.pointee.genres }
        XCTAssertEqual(genres.common, [])
        XCTAssertFalse(genres.isMixed)
    }

    func testAStartingSongDoesNotPublishTheWholeLibrary() async throws {
        let (state, songs) = try await makeState(songs: 3)
        try await state.database.updateWaveform(trackID: songs[0].id, peaks: [Float](repeating: 0.5, count: 360))
        var published = 0
        let watching = state.$allTracks.dropFirst().sink { _ in published += 1 }
        defer { watching.cancel() }
        state.currentTrack = songs[0]
        state.loadWaveformAsync(for: songs[0])
        let isThere = await eventually { state.playbackProgress.currentWaveform.count == 360 }
        XCTAssertTrue(isThere)
        XCTAssertEqual(state.currentTrack?.waveformPeaks.count, 360)
        XCTAssertEqual(published, 0)
        state.loadWaveformAsync(for: songs[1])
        XCTAssertTrue(state.playbackProgress.currentWaveform.isEmpty)
        state.loadWaveformAsync(for: songs[0])
        XCTAssertEqual(state.playbackProgress.currentWaveform.count, 360, "A song played before shows its waveform at once")
    }

    func testADeletedListeningSessionComesBackWithUndo() async throws {
        let (state, songs) = try await makeState(songs: 3)
        let undo = UndoManager()
        state.undoManager = undo
        state.queueManager.replaceQueue(songs.map(\.id), startAt: 1)
        state.syncQueueSnapshot()
        let made = await state.saveCurrentQueueAsSession(name: "Evening")
        let session = try XCTUnwrap(made)
        await state.deleteListeningSession(id: session.id)
        XCTAssertTrue(state.savedListeningSessions.isEmpty)
        undo.undo()
        let isBack = await eventually { !state.savedListeningSessions.isEmpty }
        XCTAssertTrue(isBack)
        XCTAssertEqual(state.savedListeningSessions.first?.name, "Evening")
        XCTAssertEqual(state.savedListeningSessions.first?.trackIDs, songs.map(\.id))
        XCTAssertEqual(state.activeListeningSessionID, session.id)
    }

    func testAFoundCoverIsDecodedAtTheSizeItIsShown() throws {
        let large = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3_000, pixelsHigh: 2_000, bitsPerSample: 8, samplesPerPixel: 3,
                                                   hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let data = try XCTUnwrap(large.representation(using: .jpeg, properties: [:]))
        let shown = try XCTUnwrap(CoverDataImage.decode(data, maxPixels: 360))
        XCTAssertEqual(shown.width, 360)
        XCTAssertEqual(shown.height, 240)
        XCTAssertNil(CoverDataImage.decode(Data("no picture".utf8), maxPixels: 360))
        // Decoded already, and never made larger than it is.
        let small = try XCTUnwrap(CoverDataImage.image(data, maxPixels: 360))
        XCTAssertLessThanOrEqual(max(small.size.width, small.size.height), 360)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("cover-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        XCTAssertNotNil(CoverDataImage.image(at: file, maxPixels: 100_000))
        XCTAssertNil(CoverDataImage.image(at: file.appendingPathExtension("missing"), maxPixels: 100))
    }

    func testDraggedSongsDoNotLightUpTheSidePanel() {
        let board = NSPasteboard(name: NSPasteboard.Name("SonoKeepTests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString(UUID().uuidString, forType: .sonoKeepTrackID)
        board.setString(UUID().uuidString, forType: .string)
        XCTAssertFalse(RightSidePanelView.canBeATab(board))
        board.clearContents()
        board.setString("0:\(UUID().uuidString)", forType: .string)
        XCTAssertTrue(RightSidePanelView.canBeATab(board))
    }

    func testRemovingFromTheLibraryAsksUnlessThatIsSwitchedOff() async throws {
        let (state, _) = try await makeState(songs: 1)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var removed = 0
        state.preferences.confirmBeforeRemovingFromLibrary = true
        state.askBeforeRemovingFromLibrary(count: 1, title: "Song 1", in: window) { removed += 1 }
        let question = try XCTUnwrap(window.attachedSheet)
        XCTAssertEqual(removed, 0)
        window.endSheet(question, returnCode: .alertFirstButtonReturn)
        let isRemoved = await eventually { removed == 1 }
        XCTAssertTrue(isRemoved)
        state.preferences.confirmBeforeRemovingFromLibrary = false
        state.askBeforeRemovingFromLibrary(count: 1, title: "Song 1", in: window) { removed += 1 }
        XCTAssertEqual(removed, 2)
    }

    func testOptionAndControlShortcutsLeaveTypingAlone() {
        XCTAssertFalse(SKGlobalKeyMonitorPolicy.allowsAppShortcut(modifierFlags: .option, isEditingText: true))
        XCTAssertFalse(SKGlobalKeyMonitorPolicy.allowsAppShortcut(modifierFlags: [.control, .shift], isEditingText: true))
        XCTAssertTrue(SKGlobalKeyMonitorPolicy.allowsAppShortcut(modifierFlags: [.command, .option], isEditingText: true))
        XCTAssertTrue(SKGlobalKeyMonitorPolicy.allowsAppShortcut(modifierFlags: .option, isEditingText: false))
    }

    func testOptionCommandMIsTheMiniPlayer() throws {
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                           context: nil, characters: "m", charactersIgnoringModifiers: "m", isARepeat: false, keyCode: code))
        }
        XCTAssertTrue(SKGlobalKeyMonitorPolicy.isMiniPlayerKey(try key(46, [.command, .option])))
        XCTAssertFalse(SKGlobalKeyMonitorPolicy.isMiniPlayerKey(try key(46, .command)))
        XCTAssertFalse(SKGlobalKeyMonitorPolicy.isMiniPlayerKey(try key(45, [.command, .option])))
    }

    /// Play used to put the whole list, or the selected song, in place of the songs just added.
    func testPlayStartsTheSongsAddedToAnEmptyQueue() async throws {
        for withPlayNext in [false, true] {
            let (state, songs) = try await makeState(songs: 6)
            state.selectedTrackIDs = [songs[4].id]
            if withPlayNext {
                state.playNext([songs[4]])
            } else {
                state.appendToQueue([songs[4]])
                state.selectedTrackIDs = [songs[2].id]
                state.appendToQueue([songs[2]])
            }
            let added = state.queueManager.queue
            XCTAssertNil(state.queueManager.currentTrackID)
            state.togglePlayPause()
            for _ in 0..<100 where state.queueManager.currentTrackID == nil { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertNotNil(state.queueManager.currentTrackID, "Play has to start the queue")
            XCTAssertEqual(state.queueManager.queue, added)
        }
    }

    func testAnotherSongSelectedAfterwardsIsStillPlayed() async throws {
        let (state, songs) = try await makeState(songs: 6)
        state.selectedTrackIDs = [songs[4].id]
        state.appendToQueue([songs[4]])
        XCTAssertFalse(state.selectionChangedSinceStop)
        state.selectedTrackIDs = [songs[1].id]
        XCTAssertTrue(state.selectionChangedSinceStop)
    }

    func testMixedFieldAddedThenRemovedLeavesEverySongsArtistsAlone() {
        var a = Track(filePath: "/tmp/a.flac"); a.artists = ["Alice"]
        var b = Track(filePath: "/tmp/b.flac"); b.artists = ["Bob"]
        var draft = InspectorTagsDraftSnapshot.empty(for: [a, b])
        draft.artists = []
        draft.mixedFields = ["artists"]
        draft.dirtyFields = ["artists"] // "Carol" typed, then removed again
        draft.addedMultiValues = ["artists": []]
        draft.removedMultiValues = ["artists": []]
        let payload = draft.buildCommitPayload(tracksByID: [a.id: a, b.id: b])
        XCTAssertEqual(payload?.tracks.map(\.artists) ?? [["Alice"], ["Bob"]], [["Alice"], ["Bob"]])
    }

    func testTrackNumberWithTotalAndFullDateAreUnderstood() throws {
        let track = Track(filePath: "/tmp/a.flac")
        var draft = InspectorTagsDraftSnapshot.empty(for: [track])
        draft.trackNumber = "3/12"
        draft.year = "1959-08-17"
        draft.dirtyFields = ["trackNumber", "year"]
        let saved = try XCTUnwrap(draft.buildCommitPayload(tracksByID: [track.id: track])?.tracks.first)
        XCTAssertEqual(saved.trackNumber, 3)
        XCTAssertEqual(saved.trackTotal, 12)
        XCTAssertEqual(saved.year, 1959)
    }

    func testOnlyWholeLibraryPagesShareTheirList() {
        XCTAssertTrue(SidebarDestination.allTracks.listsWholeLibrary)
        XCTAssertTrue(SidebarDestination.albums.listsWholeLibrary)
        XCTAssertFalse(SidebarDestination.inbox.listsWholeLibrary)
        XCTAssertFalse(SidebarDestination.recentlyAdded.listsWholeLibrary)
        XCTAssertFalse(SidebarDestination.manualPlaylist(UUID()).listsWholeLibrary)
    }

    func testPlayAfterStopIsForTheQueueUnlessOtherSongsWereSelected() async throws {
        let (state, songs) = try await makeState(songs: 3)
        XCTAssertFalse(state.continueStoppedQueue(), "Nothing was playing")
        state.queueManager.replaceQueue(songs.map(\.id), startAt: 1)
        XCTAssertFalse(state.selectionChangedSinceStop)
        state.selectedTrackIDs = [songs[2].id]
        XCTAssertTrue(state.selectionChangedSinceStop)
    }

    func testPlaylistFileWithoutKnownSongsMakesNoEmptyPlaylist() async throws {
        let (state, songs) = try await makeState(songs: 2)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m3u8")
        defer { try? FileManager.default.removeItem(at: file) }
        try "#EXTM3U\n/Elsewhere/unknown.mp3\n".write(to: file, atomically: true, encoding: .utf8)
        let before = state.manualPlaylists.count
        await state.importPlaylistFile(file)
        XCTAssertEqual(state.manualPlaylists.count, before)
        try "#EXTM3U\n/Elsewhere/everyday/2.flac\n".write(to: file, atomically: true, encoding: .utf8)
        await state.importPlaylistFile(file)
        XCTAssertEqual(state.manualPlaylists.last?.trackIDs, [songs[1].id])
    }

    func testSongPickersFindByTitleArtistAlbumAndFormat() {
        let songs = MacRobot.songs(300)
        XCTAssertEqual(songsFound(for: "", in: songs, limit: 40).map(\.id), songs.prefix(40).map(\.id))
        XCTAssertEqual(songsFound(for: "track 00123", in: songs, limit: 40).map(\.id), [songs[123].id])
        XCTAssertEqual(songsFound(for: "artist 39", in: songs, limit: 40).count, 7)
        XCTAssertEqual(songsFound(for: "album 0002", in: songs, limit: 5).map(\.id), songs[24..<29].map(\.id))
        XCTAssertEqual(songsFound(for: "flac", in: songs, limit: 40).count, 40)
        XCTAssertTrue(songsFound(for: "nowhere", in: songs, limit: 40).isEmpty)
    }

    /// The import wizard called songs "Removed" that the other player's file does not have. Nothing is removed.
    func testSongsMissingInAnImportedLibraryAreNoChange() {
        let summary = ImportDryRunSummary(
            source: .appleMusic, sourceURL: URL(fileURLWithPath: "/Library.xml"), addedTrackCount: 2, changedTrackCount: 3,
            removedTrackCount: 500, addedPlaylistCount: 1, updatedPlaylistCount: 0, protectedArtworkCount: 0,
            skippedConflictCount: 0, fieldDiffs: [], warnings: []
        )
        XCTAssertEqual(summary.totalChangeCount, 6)
    }

    /// The import preview grouped and sorted every change again at each redraw. Now it keeps the first 40 songs.
    func testTheImportPreviewKeepsTheSongsItShows() {
        let diffs = (0..<100).reversed().flatMap { number in
            ["Rating", "Loved"].map { field in
                ImportFieldDiff(trackTitle: "\(number)", filePath: String(format: "/Music/%03d.mp3", number), fieldName: field, oldValue: "a", newValue: "b")
            }
        }
        let summary = ImportDryRunSummary(
            source: .appleMusic, sourceURL: URL(fileURLWithPath: "/Library.xml"), addedTrackCount: 0, changedTrackCount: 100,
            removedTrackCount: 0, addedPlaylistCount: 0, updatedPlaylistCount: 0, protectedArtworkCount: 0,
            skippedConflictCount: 0, fieldDiffs: diffs, warnings: []
        )
        XCTAssertEqual(summary.songsWithDiffsCount, 100)
        XCTAssertEqual(summary.shownDiffs.map { $0.map(\.trackTitle) }, (0..<40).map { ["\($0)", "\($0)"] })
    }

    /// MusicBee and the others open no folder, so all songs were imported and none could be played, without a word.
    func testAnImportAsksForTheMusicFolderWhenItsSongsCannotBeRead() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Readable-\(UUID().uuidString).mp3")
        try Data("song".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let here = Track(filePath: file.path, title: "Here"), closed = Track(filePath: "/Volumes/Closed/a.mp3", title: "Closed")
        XCTAssertFalse(ImportWizardEngine.needsFolderAccess([], sources: []))
        XCTAssertFalse(ImportWizardEngine.needsFolderAccess([here, here], sources: []))
        XCTAssertTrue(ImportWizardEngine.needsFolderAccess([here, closed], sources: []))
        // Its folder is in SonoKeep, and only the drive is away.
        let folder = LibrarySource(name: "Closed", rootPath: "/Volumes/Closed")
        XCTAssertFalse(ImportWizardEngine.needsFolderAccess([here, closed], sources: [folder]))
    }

    func testTheCueSheetsOfALibraryAreListedOnce() {
        var songs = MacRobot.songs(6)
        songs[1].cueSheetPath = "/Records/b.cue"
        songs[2].cueSheetPath = "/Records/b.cue"
        songs[3].cueSheetPath = "/Records/a.cue"
        songs[4].cueSheetPath = ""
        XCTAssertEqual(cueSheetPaths(of: songs), ["/Records/a.cue", "/Records/b.cue"])
    }

    /// Swift takes `Text(name.isEmpty ? "(empty)" : name)` as plain text, so the words stayed English in every language.
    func testWordsBesideAVariableAreTranslated() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let plain = try NSRegularExpression(pattern:
            #"Text\([^\n]*\?\s*"\(?[A-Za-z]{3,}[^"\n]*"\s*:\s*[a-z][\w.]*\)|(shortcutHint|detail): [^\n]*(\? "[A-Z]{2}|rawValue)"#)
        let root = repository.appendingPathComponent("Sources/SonoKeepUI")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 100)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8) as NSString
            for match in plain.matches(in: text as String, range: NSRange(location: 0, length: text.length)) {
                XCTFail("\(file.lastPathComponent): \(text.substring(with: match.range))")
            }
        }
    }

    /// The queue opened on the history at every later visit once the Listening Journal had been chosen in the menu, and Library
    /// Health on the audio check, without looking for anything in the library.
    func testAPageOpensOnWhatTheMenuAskedForOnlyOnce() {
        let state = AppState(inMemory: true)
        XCTAssertFalse(state.takeListeningJournalRequest())
        XCTAssertFalse(state.takeIntegrityVerifierRequest())
        for _ in 0..<2 {
            state.openListeningJournal()
            XCTAssertEqual(state.destination, .playQueue)
            XCTAssertTrue(state.takeListeningJournalRequest())
            XCTAssertFalse(state.takeListeningJournalRequest(), "The next visit is an ordinary one")
            state.openAudioIntegrityVerifier()
            XCTAssertEqual(state.destination, .libraryHealth)
            XCTAssertTrue(state.takeIntegrityVerifierRequest())
            XCTAssertFalse(state.takeIntegrityVerifierRequest(), "The next visit is an ordinary one")
        }
    }

    /// "Analyze Library" on the Radio page opened Library Health, where nothing analyzes how songs sound.
    func testTheRadioCanAnalyzeTheLibrary() async throws {
        let (state, _) = try await makeState(songs: 2)
        state.startSonicLibraryAnalysis()
        XCTAssertTrue(state.isAnalyzingSonicLibrary)
        XCTAssertEqual(state.sonicAnalysisTotal, 2)
        let isDone = await eventually { !state.isAnalyzingSonicLibrary }
        XCTAssertTrue(isDone)
        XCTAssertFalse(state.isScanning)
        XCTAssertNotNil(state.toast, "These files do not exist, and that is said")
    }
}
