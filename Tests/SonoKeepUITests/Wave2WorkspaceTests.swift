import AppKit
import Foundation
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

@MainActor
final class Wave2WorkspaceTests: XCTestCase {

    private func makeTestState() async throws -> (AppState, URL, [Track]) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sk-w2-\(UUID().uuidString)")
        let state = AppState(appDataDirectory: dir, inMemory: true)
        await state.ensureBootstrapped()
        state.preferences.hasCompletedOnboarding = true
        // Explicitly verify Wave 2 works with ZERO Studio Pass entitlement
        StudioPassManager.shared.setOwnedForTesting(false)
        state.hasStudioPassEntitlement = false

        var tracks: [Track] = []
        let specs: [(String, String, String, Int, Int, String)] = [
            ("So What", "Miles Davis", "Kind of Blue", 1, 100, "Jazz"),
            ("Freddie Freeloader", "Miles Davis", "Kind of Blue", 2, 90, "Jazz"),
            ("Blue in Green", "Miles Davis", "Kind of Blue", 3, 70, "Jazz"),
            ("Naima", "John Coltrane", "Giant Steps", 1, 100, "Jazz"),
            ("Waltz for Debby", "Bill Evans", "Waltz for Debby", 1, 80, "Piano Jazz"),
            ("My Foolish Heart", "Bill Evans", "Waltz for Debby", 2, 60, "Piano Jazz")
        ]
        for (idx, spec) in specs.enumerated() {
            var t = Track(filePath: "/music/\(spec.2)/0\(spec.3)_\(spec.0).flac", format: .flac)
            t.title = spec.0
            t.artists = [spec.1]
            t.albumArtists = [spec.1]
            t.album = spec.2
            t.trackNumber = spec.3
            t.discNumber = 1
            t.rating = spec.4
            t.genres = [spec.5]
            t.year = 1959 + idx
            t.durationSeconds = 240
            tracks.append(t)
        }
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()
        return (state, dir, tracks)
    }

    // MARK: - B1: Double-Click Modes & Middle-Click Pivot + Sidebar New Tab

    func testAllSixDoubleClickModesProduceDeterministicQueues() async throws {
        let (state, dir, tracks) = try await makeTestState()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Play From Here
        state.updatePlaybackGestures { $0.doubleClickAction = .playFromHere }
        await state.handleTrackDoubleClick(tracks[1], inContext: tracks)
        XCTAssertEqual(state.queueManager.currentTrackID, tracks[1].id)
        XCTAssertEqual(state.queueManager.upcomingTrackIDs, Array(tracks.dropFirst(2).map(\.id)))

        // 2. Play Now, Keep Queue (keeps existing upcoming tracks behind newly played track)
        let savedUpcoming = state.queueManager.upcomingTrackIDs
        state.updatePlaybackGestures { $0.doubleClickAction = .playNowKeepQueue }
        await state.handleTrackDoubleClick(tracks[0], inContext: tracks)
        XCTAssertEqual(state.queueManager.currentTrackID, tracks[0].id)
        XCTAssertEqual(state.queueManager.upcomingTrackIDs, savedUpcoming)

        // 3. Play Now, Replace Queue (replaces queue with ONLY clicked track)
        state.updatePlaybackGestures { $0.doubleClickAction = .playNowReplaceQueue }
        await state.handleTrackDoubleClick(tracks[3], inContext: tracks)
        XCTAssertEqual(state.queueTrackIDs, [tracks[3].id])

        // 4. Play Next (inserts immediately after current)
        state.updatePlaybackGestures { $0.doubleClickAction = .playNext }
        await state.handleTrackDoubleClick(tracks[4], inContext: tracks)
        XCTAssertEqual(state.queueManager.currentTrackID, tracks[3].id)
        XCTAssertEqual(state.queueManager.upcomingTrackIDs, [tracks[4].id])

        // 5. Play Last (appends to end)
        state.updatePlaybackGestures { $0.doubleClickAction = .playLast }
        await state.handleTrackDoubleClick(tracks[5], inContext: tracks)
        XCTAssertEqual(state.queueManager.upcomingTrackIDs, [tracks[4].id, tracks[5].id])

        // 6. Play Album (starts containing album in disc/track order)
        state.updatePlaybackGestures { $0.doubleClickAction = .playAlbum }
        await state.handleTrackDoubleClick(tracks[2], inContext: tracks)
        XCTAssertEqual(state.queueTrackIDs, [tracks[0].id, tracks[1].id, tracks[2].id])

        // Play Album in virtualized/filtered mode with Shuffle ON must still resolve the full album in exact album order
        state.shuffleMode = .tracks
        state.allTracks = []
        state.displayedTracks = [tracks[2]] // Filtered view containing only track 3
        await state.playContainingAlbum(for: tracks[2])
        XCTAssertEqual(
            state.queueTrackIDs,
            [tracks[0].id, tracks[1].id, tracks[2].id],
            "Play Album must fetch the complete album from SQLite and preserve disc/track order even under Shuffle"
        )
    }

    func testMiddleClickMetadataPivotAndSidebarNewTab() async throws {
        let (state, dir, tracks) = try await makeTestState()
        defer { try? FileManager.default.removeItem(at: dir) }

        state.searchQuery = ""
        state.handleTableCellMiddleClick(columnID: "artist", track: tracks[0])
        XCTAssertEqual(state.metadataPivotFilters.count, 1)
        XCTAssertEqual(state.displayedTracks.count, 3)

        // Unrelated filters remain preserved when adding a second pivot
        state.handleTableCellMiddleClick(columnID: "year", track: tracks[1])
        XCTAssertEqual(state.metadataPivotFilters.count, 2)
        XCTAssertEqual(state.displayedTracks.map(\.id), [tracks[1].id])

        // Escape clears the latest pivot only
        XCTAssertTrue(state.clearLatestMetadataPivotFilter())
        XCTAssertEqual(state.metadataPivotFilters.count, 1)
        XCTAssertEqual(state.displayedTracks.count, 3)

        // Middle-click sidebar opens in a new workspace tab
        let initialTabCount = state.tabs.count
        state.handleSidebarMiddleClick(destination: .albums)
        XCTAssertEqual(state.tabs.count, initialTabCount + 1)
        XCTAssertEqual(state.destination, .albums)
    }

    // MARK: - B2: Legacy Migration, Conflict Replacement, Rollback & Global Scope Safety

    func testLegacyHotkeyMigrationConflictResolutionAndGlobalRollback() async throws {
        let (state, dir, tracks) = try await makeTestState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "audio.sonokeep.tests.w2-legacy"
        let ud = UserDefaults(suiteName: suiteName)!
        ud.removePersistentDomain(forName: suiteName)
        defer { ud.removePersistentDomain(forName: suiteName) }

        let customPlayCombo = KeyCombo(keyCode: 35, modifiers: [.command, .option]) // ⌥⌘P
        let encoded = try JSONEncoder().encode([GlobalHotkeyAction.playPause.rawValue: customPlayCombo])
        ud.set(encoded, forKey: GlobalHotkeyManager.userDefaultsKey)

        var prefs = AppPreferences()
        prefs.hasMigratedLegacyGlobalHotkeys = false
        XCTAssertTrue(state.migrateLegacyShortcutsIfNeeded(&prefs, userDefaults: ud))
        XCTAssertTrue(prefs.hasMigratedLegacyGlobalHotkeys)
        XCTAssertEqual(prefs.shortcutAssignments[SonoKeepCommandID.playPause.rawValue]?.combo?.keyCode, 35)
        XCTAssertEqual(prefs.shortcutAssignments[SonoKeepCommandID.playPause.rawValue]?.scope, .global)

        // Conflict requires explicit replaceConflicts: true
        let cmdD = ShortcutKeyCombo(keyCode: 2, modifierBits: ShortcutKeyCombo.commandBit)
        let firstOutcome = state.assignShortcut(cmdD, scope: .app, for: .toggleAutoDJ, replaceConflicts: false)
        XCTAssertEqual(firstOutcome, .conflict(existingCommand: .addBookmark, existingScope: .app))

        let replacedOutcome = state.assignShortcut(cmdD, scope: .app, for: .toggleAutoDJ, replaceConflicts: true)
        XCTAssertEqual(replacedOutcome, .assigned)
        XCTAssertEqual(state.shortcutAssignment(for: .toggleAutoDJ).combo, cmdD)
        XCTAssertNil(state.shortcutAssignment(for: .addBookmark).combo)

        // macOS global rejection retains previous working binding & explains failure
        let prevPlay = state.shortcutAssignment(for: .playPause)
        state.globalShortcutRegistrarOverride = { _, _ in false }
        let rejectedCombo = ShortcutKeyCombo(keyCode: 15, modifierBits: ShortcutKeyCombo.controlBit | ShortcutKeyCombo.optionBit)
        let rejected = state.assignShortcut(rejectedCombo, scope: .global, for: .playPause, replaceConflicts: true)
        if case .systemRejected(let reason) = rejected {
            XCTAssertTrue(reason.localizedCaseInsensitiveContains("previous"))
        } else {
            XCTFail("Expected systemRejected outcome")
        }
        XCTAssertEqual(state.shortcutAssignment(for: .playPause), prevPlay)
        XCTAssertNotNil(state.shortcutStatusError)

        // Global command must NEVER silently mutate an unrelated background selection
        state.currentTrack = tracks[0]
        state.selectedTrackIDs = [tracks[4].id]
        await state.rateForCommand(70, triggeredGlobally: true)
        XCTAssertEqual(state.tracksByID[tracks[0].id]?.rating, 70)
        XCTAssertEqual(state.tracksByID[tracks[4].id]?.rating, 80, "Background selection must not be mutated by global command")
    }

    // MARK: - B3: Skip in Automation Persistence, Undo & Rescan Preservation

    func testSkipInAutomationPersistsUndoesAndSurvivesRescan() async throws {
        let (state, dir, tracks) = try await makeTestState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let um = UndoManager()
        state.undoManager = um

        await state.setTracksSkippedInAutomation(trackIDs: [tracks[0].id], isSkipped: true)
        XCTAssertTrue(state.tracksByID[tracks[0].id]?.isSkippedInAutomation == true)
        XCTAssertTrue(state.skippedInAutomationTrackIDs.contains(tracks[0].id))

        // Verify preserveDBMetadata retains isSkippedInAutomation on rescan
        var rescanned = tracks[0]
        rescanned.isSkippedInAutomation = false
        AppState.preserveDBMetadata(from: state.tracksByID[tracks[0].id]!, into: &rescanned, readOnlyMode: true)
        XCTAssertTrue(rescanned.isSkippedInAutomation)

        // Verify Undo reverts it
        um.undo()
        await eventually { state.tracksByID[tracks[0].id]?.isSkippedInAutomation != true }
        XCTAssertFalse(state.tracksByID[tracks[0].id]?.isSkippedInAutomation == true)
    }

    // MARK: - B4: Continuous Auto-DJ Queue Respect & Pause on Empty

    func testContinuousAutoDJPreservesManualQueueStopsCleanlyAndPausesWhenEmpty() async throws {
        let (state, dir, tracks) = try await makeTestState()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Seed manual queue with tracks[0] playing and tracks[1] queued manually
        state.queueManager.replaceQueue([tracks[0].id, tracks[1].id], startAt: 0, tracksByID: state.tracksByID)
        state.syncQueueSnapshot()
        state.currentTrack = tracks[0]

        // Updating rules must refresh preview without disturbing the queue
        let beforeQueue = state.queueTrackIDs
        state.updateAutoDJRules { $0.minRating = 80 }
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(state.queueTrackIDs, beforeQueue)

        // Starting Auto-DJ appends after manual queue items (manual priority preserved)
        await state.startContinuousAutoDJ(seed: .neverPlayed)
        XCTAssertTrue(state.isContinuousAutoDJEnabled)
        XCTAssertEqual(state.queueTrackIDs.prefix(2), [tracks[0].id, tracks[1].id])
        XCTAssertGreaterThan(state.queueTrackIDs.count, 2)

        // Turning Auto-DJ off leaves already queued tracks intact
        let queuedCountBeforeStop = state.queueTrackIDs.count
        state.stopContinuousAutoDJ()
        XCTAssertFalse(state.isContinuousAutoDJEnabled)
        XCTAssertEqual(state.queueTrackIDs.count, queuedCountBeforeStop)

        // Clearing queue cancels Auto-DJ and leaves empty
        state.clearQueue()
        XCTAssertTrue(state.queueTrackIDs.isEmpty)

        // Impossible rules pause cleanly with "No matching tracks"
        state.updateAutoDJRules {
            $0.minRating = 100
            $0.recentlyPlayedHours = 0
        }
        // Mark all 5-star tracks as skipped in automation
        await state.setTracksSkippedInAutomation(trackIDs: [tracks[0].id, tracks[3].id], isSkipped: true)
        await state.startContinuousAutoDJ(seed: .neverPlayed)
        XCTAssertFalse(state.isContinuousAutoDJEnabled)
        XCTAssertEqual(state.autoDJStatusMessage, "No matching tracks")
    }

    // MARK: - B5: Playback Speed & Non-Pausing Track Bookmarks + Seekbar Grouping

    func testPlaybackSpeedAndNonPausingTrackBookmarks() async throws {
        let (state, dir, tracks) = try await makeTestState()
        defer { try? FileManager.default.removeItem(at: dir) }

        XCTAssertFalse(state.isPlaybackSpeedAltered)
        state.setPlaybackSpeedRate(1.25)
        XCTAssertTrue(state.isPlaybackSpeedAltered)
        XCTAssertEqual(state.formattedPlaybackSpeedBadge, "1.25×")
        state.resetPlaybackSpeed()
        XCTAssertFalse(state.isPlaybackSpeedAltered)

        state.currentTrack = tracks[0]
        state.playbackStatus = .playing
        state.playbackProgress.currentTimeSeconds = 83.5

        let bm = await state.addBookmarkAtCurrentPosition()
        XCTAssertNotNil(bm)
        XCTAssertEqual(state.playbackStatus, .playing, "Adding a bookmark must never pause playback")
        XCTAssertEqual(bm?.positionSeconds ?? 0, 83.5, accuracy: 0.01)
        XCTAssertEqual(state.lastBookmarkConfirmation?.id, bm?.id)

        if let id = bm?.id {
            await state.renameBookmark(id: id, newName: "Trumpet Solo")
            XCTAssertEqual(state.currentTrackBookmarks.first?.name, "Trumpet Solo")
            await state.deleteBookmark(id: id)
            XCTAssertTrue(state.currentTrackBookmarks.isEmpty)
        }

        // Verify seekbar bookmark clustering groups nearby markers at compressed width
        let bmA = TrackBookmark(trackID: tracks[0].id, trackPath: tracks[0].filePath, positionSeconds: 60, name: "Intro")
        let bmB = TrackBookmark(trackID: tracks[0].id, trackPath: tracks[0].filePath, positionSeconds: 62, name: "Theme")
        let bmC = TrackBookmark(trackID: tracks[0].id, trackPath: tracks[0].filePath, positionSeconds: 180, name: "Outro")
        let clustersNarrow = WaveformSeekbarView.clusterBookmarks([bmA, bmB, bmC], duration: 240, width: 200, minSeparationPoints: 10)
        XCTAssertEqual(clustersNarrow.count, 2, "Nearby markers 2s apart on 200pt width should group into one cluster")
        XCTAssertEqual(clustersNarrow.first?.bookmarks.count, 2)
    }

    // MARK: - Round 1 Regression Coverage (B2, B4, B5)

    /// Version 1.0 stored the key that was pressed, this one the character on it. On a German keyboard Z and Y change places.
    func testAShortcutFromVersion1StaysOnItsKeyOnAGermanKeyboard() async throws {
        let (state, dir, _) = try await makeTestState()
        defer { try? FileManager.default.removeItem(at: dir) }
        let suiteName = "audio.sonokeep.tests.w2-german"
        let ud = UserDefaults(suiteName: suiteName)!
        ud.removePersistentDomain(forName: suiteName)
        defer { ud.removePersistentDomain(forName: suiteName) }
        let stored = [
            GlobalHotkeyAction.nextTrack.rawValue: KeyCombo(keyCode: 16, modifiers: [.control, .option]),
            GlobalHotkeyAction.stop.rawValue: KeyCombo(keyCode: 1, modifiers: [.control, .option])
        ]
        ud.set(try JSONEncoder().encode(stored), forKey: GlobalHotkeyManager.userDefaultsKey)
        let german = KeyboardLayoutKeys { code in
            let character = code == 16 ? "z" : code == 6 ? "y" : KeyboardLayoutKeys.usCharacters[code]
            return character.map { KeyboardLayoutKeys.TypedKey(command: $0, shift: $0.uppercased()) }
        }

        var prefs = AppPreferences()
        prefs.hasMigratedLegacyGlobalHotkeys = false
        XCTAssertTrue(state.migrateLegacyShortcutsIfNeeded(&prefs, userDefaults: ud, keyboard: german))
        let next = try XCTUnwrap(prefs.shortcutAssignments[SonoKeepCommandID.nextTrack.rawValue]?.combo)
        XCTAssertEqual(german.label(forShortcutCode: next.keyCode), "Z")
        XCTAssertEqual(german.pressedKey(forShortcutCode: next.keyCode), 16, "the key that was pressed in version 1.0")
        XCTAssertEqual(prefs.shortcutAssignments[SonoKeepCommandID.stop.rawValue]?.combo?.keyCode, 1)
    }

    func testEmptyLegacyMapMigrationTransactionalGlobalRollbackResetConflictAndSecondaryWindowRouting() async throws {
        let (state, dir, tracks) = try await makeTestState()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Valid empty legacy JSON "{}" must preserve cleared legacy global bindings instead of restoring defaults
        let suiteName = "audio.sonokeep.tests.w2-empty"
        let ud = UserDefaults(suiteName: suiteName)!
        ud.removePersistentDomain(forName: suiteName)
        defer { ud.removePersistentDomain(forName: suiteName) }
        ud.set(Data("{}".utf8), forKey: GlobalHotkeyManager.userDefaultsKey)

        var prefs = AppPreferences()
        prefs.hasMigratedLegacyGlobalHotkeys = false
        XCTAssertTrue(state.migrateLegacyShortcutsIfNeeded(&prefs, userDefaults: ud))
        XCTAssertNil(prefs.shortcutAssignments[SonoKeepCommandID.playPause.rawValue]?.combo)
        XCTAssertNil(prefs.shortcutAssignments[SonoKeepCommandID.nextTrack.rawValue]?.combo)

        // 2. Transactional global conflict replacement: unregisters displaced global first, rolls back if macOS rejects
        let nextDefaultCombo = try XCTUnwrap(state.shortcutAssignment(for: .nextTrack).combo)
        let prevPlayAssignment = state.shortcutAssignment(for: .playPause)
        var ops: [String] = []
        state.globalShortcutUnregistrarOverride = { cmd in ops.append("unreg:\(cmd.rawValue)") }
        state.globalShortcutRegistrarOverride = { cmd, _ in
            ops.append("reg:\(cmd.rawValue)")
            return cmd != .playPause // Reject the replacement registration for playPause; accept rollback calls
        }
        let outcome = state.assignShortcut(nextDefaultCombo, scope: .global, for: .playPause, replaceConflicts: true)
        if case .systemRejected = outcome {
            // Expected
        } else {
            XCTFail("Expected transactional global rejection, got \(outcome)")
        }
        XCTAssertTrue(ops.contains("unreg:nextTrack"), "Conflicting global shortcut must be released before re-registration")
        let unregIdx = ops.firstIndex(of: "unreg:nextTrack") ?? Int.max
        let regAttemptIdx = ops.firstIndex(of: "reg:playPause") ?? -1
        XCTAssertLessThan(unregIdx, regAttemptIdx, "Displaced global must be unregistered BEFORE attempting new registration")
        XCTAssertTrue(ops.contains("reg:nextTrack"), "Displaced global must be restored on failure")
        XCTAssertEqual(state.shortcutAssignment(for: .playPause), prevPlayAssignment)
        XCTAssertEqual(state.shortcutAssignment(for: .nextTrack).combo, nextDefaultCombo)
        state.globalShortcutUnregistrarOverride = nil
        state.globalShortcutRegistrarOverride = nil

        // 3. Clearing Add Bookmark removes Cmd+D from active App shortcut dispatch
        let cmdD = ShortcutKeyCombo(keyCode: 2, modifierBits: ShortcutKeyCombo.commandBit)
        XCTAssertEqual(state.matchAppShortcut(keyCode: cmdD.keyCode, modifierFlags: .command), .addBookmark)
        state.clearShortcut(for: .addBookmark)
        XCTAssertNil(state.matchAppShortcut(keyCode: cmdD.keyCode, modifierFlags: .command))

        // 4. Per-row Reset prompts conflict instead of silently displacing another command
        XCTAssertEqual(state.assignShortcut(cmdD, scope: .app, for: .toggleAutoDJ, replaceConflicts: false), .assigned)
        let resetOutcome = state.resetShortcutToDefault(for: .addBookmark, replaceConflicts: false)
        XCTAssertEqual(resetOutcome, .conflict(existingCommand: .toggleAutoDJ, existingScope: .app))
        XCTAssertEqual(state.shortcutAssignment(for: .toggleAutoDJ).combo, cmdD, "Reset must not silently displace conflict")

        // 5. Secondary browser window App shortcuts target ONLY the secondary window's selection
        let secondary = state.makeSecondaryBrowserState()
        state.selectedTrackIDs = [tracks[0].id]
        secondary.selectedTrackIDs = [tracks[4].id]
        secondary.performCommand(.rate3Half, triggeredGlobally: false)
        secondary.performCommand(.toggleSkipInAutomation, triggeredGlobally: false)
        await eventually { state.tracksByID[tracks[4].id].map { $0.rating == 70 && $0.isSkippedInAutomation } ?? false }
        XCTAssertEqual(state.tracksByID[tracks[4].id]?.rating, 70, "Secondary window shortcut must rate secondary selection")
        XCTAssertEqual(state.tracksByID[tracks[4].id]?.isSkippedInAutomation, true)
        XCTAssertEqual(state.tracksByID[tracks[0].id]?.rating, 100, "Primary window selection must remain untouched")
        XCTAssertEqual(state.tracksByID[tracks[0].id]?.isSkippedInAutomation, false)
    }

    func testRealMixerNavigationExactPreviewQueueAllEntryPointsAndCancellation() async throws {
        let (state, dir, tracks) = try await makeTestState()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Selecting a mix preset or navigating to Mixer does NOT mark Auto-DJ active
        state.openWeightedMixer()
        XCTAssertEqual(state.destination, .radio)
        XCTAssertEqual(state.radioWorkspaceMode, .mixer)
        let starter = WeightedMixPreset.defaultStarter()
        state.updateAutoDJRules { $0.activeMixID = starter.id }
        XCTAssertFalse(state.isAutoDJActive, "Selecting a mix preset must never report Auto-DJ as Active before starting")
        XCTAssertEqual(state.autoDJRunState, .inactive)

        // 2. Queue Preview inserts the exact displayed preview tracks in identical order (revalidating eligibility)
        state.updateAutoDJRules {
            $0.minRating = 0
            $0.recentlyPlayedHours = 0
            $0.artistSeparation = 1
        }
        let previewResult = await state.evaluateWeightedMix(starter, count: 5, randomSeed: 99)
        let displayed = Array(previewResult.tracks.prefix(5))
        XCTAssertGreaterThanOrEqual(displayed.count, 3)

        // Exclude the 2nd displayed track right before clicking Queue Preview -> exact remaining order queued without re-randomizing
        let excludedID = displayed[1].id
        await state.setTracksSkippedInAutomation(trackIDs: [excludedID], isSkipped: true)
        state.clearQueue()
        await state.queueWeightedMixPreview(tracks: displayed, preset: starter)
        let expectedIDs = displayed.filter { $0.id != excludedID }.map(\.id)
        XCTAssertEqual(state.queueTrackIDs, expectedIDs)
        XCTAssertFalse(state.isAutoDJActive, "Queue Preview must not activate Continuous Auto-DJ")

        // 3. Legacy startAutoDJ entry point enforces Skip in Automation AND appends behind manual queue entries
        state.queueManager.replaceQueue([tracks[0].id, tracks[1].id], startAt: 0, tracksByID: state.tracksByID)
        state.syncQueueSnapshot()
        await state.startAutoDJ(seed: .neverPlayed, count: 5)
        XCTAssertTrue(state.isAutoDJActive)
        XCTAssertEqual(state.autoDJRunState, .running)
        XCTAssertEqual(state.queueTrackIDs.prefix(2), [tracks[0].id, tracks[1].id], "Manual queue entries must stay ahead of Auto-DJ")
        XCTAssertFalse(state.queueTrackIDs.contains(excludedID), "Legacy startAutoDJ must honor Skip in Automation")

        // 4. Replacing queue via playTracks must deactivate Continuous Auto-DJ cleanly
        await state.playTracks([tracks[2]], startAt: 0)
        XCTAssertFalse(state.isAutoDJActive)
        XCTAssertEqual(state.autoDJRunState, .inactive)

        // 5. In-flight activation cancelled by Stop leaves state inactive
        let activation = Task { await state.startContinuousAutoDJ(seed: .neverPlayed) }
        // Yield once so startContinuousAutoDJ begins and suspends inside off-main computeAutoDJBatch
        await Task.yield()
        state.stopContinuousAutoDJ()
        await activation.value
        XCTAssertFalse(state.isAutoDJActive)
        XCTAssertEqual(state.autoDJRunState, .inactive)

        // 6. Empty Auto-DJ pauses cleanly without mutating user rules
        state.updateAutoDJRules {
            $0.minRating = 100
            $0.recentlyPlayedHours = 48
            $0.artistSeparation = 5
        }
        await state.setTracksSkippedInAutomation(trackIDs: tracks.map(\.id), isSkipped: true)
        await state.startContinuousAutoDJ(seed: .neverPlayed)
        XCTAssertFalse(state.isAutoDJActive)
        if case .pausedEmpty = state.autoDJRunState {
            // Expected
        } else {
            XCTFail("Expected .pausedEmpty run state, got \(state.autoDJRunState)")
        }
        XCTAssertEqual(state.preferences.autoDJRules.minRating, 100)
        XCTAssertEqual(state.preferences.autoDJRules.recentlyPlayedHours, 48)
        XCTAssertEqual(state.preferences.autoDJRules.artistSeparation, 5)
    }

    func testAlteredSpeedBookmarkCaptureCueFallbackAndUnifiedProtectedBypass() async throws {
        let (state, dir, tracks) = try await makeTestState()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Capture bookmark WHILE playback speed is actively altered (1.5x) without resetting to 1x
        state.signalPath = SignalPathInfo(badge: .lossless, isExclusiveMode: false, isDoPActive: false)
        state.setPlaybackSpeedRate(1.5)
        XCTAssertTrue(state.isPlaybackSpeedAltered)
        XCTAssertEqual(state.effectivePlaybackSpeedRate, 1.5, accuracy: 0.001)

        state.currentTrack = tracks[0]
        state.playbackStatus = .playing
        state.playbackProgress.currentTimeSeconds = 112.5
        let bm = await state.addBookmarkAtCurrentPosition(customName: "1.5x Solo")
        XCTAssertEqual(state.playbackSpeedRate, 1.5, accuracy: 0.001, "Speed must remain 1.5x during bookmark capture")
        XCTAssertEqual(state.playbackStatus, .playing)
        XCTAssertEqual(bm?.positionSeconds ?? 0, 112.5, accuracy: 0.01)

        // 2. Unified protected-output bypass: DoP or Bit-Perfect Exclusive reports effective 1x and hides 1.5x pill
        state.signalPath = SignalPathInfo(badge: .bitPerfect, isExclusiveMode: true, isDoPActive: false)
        XCTAssertEqual(state.effectivePlaybackSpeedRate, 1.0, accuracy: 0.001)
        XCTAssertFalse(state.isPlaybackSpeedAltered, "Bypassed 1x stream must never display an altered speed pill")
        XCTAssertEqual(state.formattedPlaybackSpeedBadge, "1×")
        XCTAssertNotNil(state.playbackSpeedBypassExplanation)

        // Non-Bit-Perfect exclusive mode must NOT falsely bypass
        state.signalPath = SignalPathInfo(badge: .lossless, isExclusiveMode: true, isDoPActive: false)
        XCTAssertNil(state.playbackSpeedBypassExplanation)
        XCTAssertTrue(state.isPlaybackSpeedAltered)

        // 3. Multi-track CUE fallback identity resolves exact track 2 when stale UUID no longer matches
        var cue1 = Track(filePath: "/music/concert.flac", format: .flac, cueSheetPath: "/music/concert.cue", cueTrackNumber: 1)
        cue1.title = "Concert Part I"
        cue1.durationSeconds = 300
        var cue2 = Track(filePath: "/music/concert.flac", format: .flac, cueSheetPath: "/music/concert.cue", cueTrackNumber: 2)
        cue2.title = "Concert Part II"
        cue2.durationSeconds = 420
        try await state.database.upsertTracks([cue1, cue2])
        await state.reloadTracksFromDatabase()

        let staleCueBookmark = TrackBookmark(
            trackID: UUID(), // Stale UUID after rescan
            trackPath: "/music/concert.flac",
            cueSheetPath: "/music/concert.cue",
            cueTrackNumber: 2,
            positionSeconds: 95.0,
            name: "Cadenza"
        )
        await state.jumpToBookmark(staleCueBookmark)
        XCTAssertEqual(state.queueManager.currentTrackID, cue2.id, "Multi-track CUE bookmark fallback must resolve exact track 2")
    }

    // MARK: - Round 2 Regression Coverage (High 1-3 & Medium 1-6 + Real Live Engine Bookmark Capture)

    func testRound2BlockersAndLiveEngineBookmarkAccuracy() async throws {
        let (state, dir, tracks) = try await makeTestState()
        defer { try? FileManager.default.removeItem(at: dir) }

        // High 1 (B4): Unhydrated large-library weighted mixer with duplicate track IDs in manual playlist must not crash
        let dupPlaylist = ManualPlaylist(name: "Repeated Favorites", trackIDs: [tracks[0].id, tracks[0].id, tracks[3].id, tracks[4].id])
        state.manualPlaylists = [dupPlaylist]
        state.allTracks = [] // Force unhydrated SQLite path
        let dupPreset = WeightedMixPreset(
            name: "Dup Test",
            sources: [WeightedMixSource(kind: .manualPlaylist(dupPlaylist.id), weightPercent: 100)]
        )
        state.updateAutoDJRules {
            $0.minRating = 0
            $0.recentlyPlayedHours = 0
            $0.artistSeparation = 0
        }
        let dupMix = await state.evaluateWeightedMix(dupPreset, count: 5, excludedTrackIDs: [], randomSeed: 12)
        XCTAssertEqual(dupMix.tracks.count, Set(dupMix.tracks.map(\.id)).count, "Duplicate playlist IDs must not crash or emit duplicates")
        XCTAssertEqual(Set(dupMix.tracks.map(\.id)), Set([tracks[0].id, tracks[3].id, tracks[4].id]))
        await state.reloadTracksFromDatabase()

        // High 2 (B2): Clearing Cmd+Up / Cmd+Down removes both registry dispatch AND fallback policy handling
        state.clearShortcut(for: .volumeUp)
        state.clearShortcut(for: .volumeDown)
        XCTAssertNil(state.matchAppShortcut(keyCode: 126, modifierFlags: .command))
        XCTAssertNil(state.matchAppShortcut(keyCode: 125, modifierFlags: .command))
        let fallbackAction = SKGlobalKeyMonitorPolicy.evaluateKeyDown(
            keyCode: 126,
            characters: nil,
            modifierFlags: .command,
            isARepeat: false,
            firstResponder: nil,
            keyWindow: nil,
            hasCurrentTrack: true,
            isBlockedByModalOrSheetOrRecorder: false,
            allowVolumeArrowShortcuts: false
        )
        XCTAssertEqual(fallbackAction, .passThrough, "Cleared Cmd+Up must not fall through to legacy volume policy")

        // High 3 (B5): Opening an offline track's bookmark must NOT seek the currently playing track
        var offlineTrack = Track(filePath: "/offline/drive/song.flac", format: .flac)
        offlineTrack.title = "Offline Track"
        offlineTrack.durationSeconds = 300
        offlineTrack.isOffline = true
        try await state.database.upsertTrack(offlineTrack)
        await state.reloadTracksFromDatabase()

        state.currentTrack = tracks[0]
        state.playbackStatus = .playing
        state.playbackProgress.currentTimeSeconds = 42.0
        let offlineBookmark = TrackBookmark(trackID: offlineTrack.id, trackPath: offlineTrack.filePath, positionSeconds: 215.0, name: "Offline marker")
        await state.jumpToBookmark(offlineBookmark)
        XCTAssertEqual(state.currentTrack?.id, tracks[0].id, "Offline bookmark must keep current track")
        XCTAssertEqual(state.playbackProgress.currentTimeSeconds, 42.0, accuracy: 0.01, "Offline bookmark must never seek the wrong track")

        // Medium 1 (B1): Virtualized multi-disc Play Album resolves (Disc 1) + (Disc 2) in disc/track order under Shuffle
        var md1 = Track(filePath: "/music/multidisc/d1t1.flac", format: .flac)
        md1.title = "Part One"
        md1.artists = ["Ensemble X"]
        md1.albumArtists = ["Ensemble X"]
        md1.album = "Grand Suite (Disc 1)"
        md1.trackNumber = 1
        var md2 = Track(filePath: "/music/multidisc/d2t1.flac", format: .flac)
        md2.title = "Part Two"
        md2.artists = ["Ensemble X"]
        md2.albumArtists = ["Ensemble X"]
        md2.album = "Grand Suite (Disc 2)"
        md2.trackNumber = 1
        try await state.database.upsertTracks([md1, md2])
        state.shuffleMode = .tracks
        state.allTracks = [] // Force SQLite lookup
        state.displayedTracks = [md2]
        await state.playContainingAlbum(for: md2)
        XCTAssertEqual(state.queueTrackIDs, [md1.id, md2.id], "Virtualized Play Album must resolve all discs in exact Disc 1 -> Disc 2 order")
        state.shuffleMode = .off
        await state.reloadTracksFromDatabase()

        // Medium 4 (B4): Appending Auto-DJ to an idle manual queue (currentIndex == nil) selects index 0 cleanly
        state.clearQueue()
        state.queueManager.append([tracks[0].id]) // Queue has manual entry, currentIndex is nil
        state.syncQueueSnapshot()
        XCTAssertNil(state.queueManager.currentIndex)
        await state.startContinuousAutoDJ(seed: .neverPlayed)
        XCTAssertEqual(state.queueManager.currentIndex, 0, "Auto-DJ starting on idle manual queue must select first manual track")
        XCTAssertEqual(state.queueManager.currentTrackID, tracks[0].id)
        XCTAssertEqual(state.autoDJRunState, .running)

        // Medium 5 (B4): Restart Track queue replacement cancels Continuous Auto-DJ
        await state.restartTrack(tracks[4])
        XCTAssertFalse(state.isAutoDJActive, "Restart Track replacing queue must deactivate Continuous Auto-DJ")
        XCTAssertEqual(state.autoDJRunState, .inactive)

        // Medium 6 (B4): Queue Preview revalidates recency, artist separation, and existing queue membership
        state.clearQueue()
        state.queueManager.replaceQueue([tracks[0].id], startAt: 0, tracksByID: state.tracksByID) // Miles Davis in queue
        state.syncQueueSnapshot()
        var recentColtrane = tracks[3]
        recentColtrane.lastPlayed = Date().addingTimeInterval(-600) // Played 10 min ago
        try await state.database.upsertTrack(recentColtrane)
        await state.reloadTracksFromDatabase()

        state.updateAutoDJRules {
            $0.minRating = 0
            $0.recentlyPlayedHours = 24
            $0.artistSeparation = 3
        }
        // Preview contains: tracks[0] (already queued), tracks[1] (Miles Davis violates separation), recentColtrane (recency), tracks[4] (Bill Evans eligible)
        await state.queueWeightedMixPreview(tracks: [tracks[0], tracks[1], recentColtrane, tracks[4]])
        XCTAssertEqual(
            state.queueManager.upcomingTrackIDs,
            [tracks[4].id],
            "Queue Preview must revalidate queue membership, artist separation, and recency before inserting"
        )

        // Real Live Engine Altered-Speed Bookmark Capture (zero reliance on stale UI published position!)
        state.signalPath = SignalPathInfo(badge: .lossless, isExclusiveMode: false, isDoPActive: false)
        state.setPlaybackSpeedRate(1.5)
        state.currentTrack = tracks[0]
        state.playbackProgress.currentTimeSeconds = 10.0 // Deliberately stale UI timer value
        // Advance 48,000 output frames (1.0s real-time) at 1.5x speed -> 1.50s media advance, minus 0.04s * 1.5x latency = 11.44s!
        state.playbackEngine.configureLiveRenderStateForTesting(
            track: tracks[0],
            startSeconds: 10.0,
            sampleRate: 48_000,
            mediaSpeedRate: 1.5,
            renderedOutputFrames: 48_000,
            outputLatencySeconds: 0.04,
            stalePublishedTimeSeconds: 10.0
        )
        let liveBm = await state.addBookmarkAtCurrentPosition(customName: "Live 1.5x Engine Capture")
        XCTAssertNotNil(liveBm)
        XCTAssertEqual(
            liveBm?.positionSeconds ?? 0,
            11.44,
            accuracy: 0.01,
            "Bookmark must capture immediate latency-compensated live engine media position (11.44s), not stale UI timer (10.0s)"
        )
    }

    func testRound3RegressionsUnreadableBookmarkVirtualizedArtistWindowAndUnicodeMultiDisc() async throws {
        let (state, dir, tracks) = try await makeTestState()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. High B5: Online but unreadable bookmark target fails decoder init and must NEVER seek the previous track
        state.currentTrack = tracks[0]
        state.playbackStatus = .playing
        state.playbackEngine.configureLiveRenderStateForTesting(
            track: tracks[0],
            startSeconds: 45.0,
            sampleRate: 48_000,
            mediaSpeedRate: 1.0,
            renderedOutputFrames: 0,
            outputLatencySeconds: 0.0,
            stalePublishedTimeSeconds: 45.0
        )
        var unreadable = Track(filePath: "/nonexistent/sonokeep_unreadable_\(UUID().uuidString).flac", format: .flac)
        unreadable.title = "Unreadable Online Track"
        unreadable.isOffline = false
        unreadable.durationSeconds = 260
        try await state.database.upsertTrack(unreadable)
        await state.reloadTracksFromDatabase()

        let unreadableBm = TrackBookmark(
            trackID: unreadable.id,
            trackPath: unreadable.filePath,
            positionSeconds: 195.0,
            name: "Should not seek previous track"
        )
        await state.jumpToBookmark(unreadableBm)
        XCTAssertEqual(state.playbackStatus, .stopped, "Unreadable track should fail playback cleanly")
        XCTAssertEqual(state.playbackEngine.status, .stopped, "Failed bookmark playback must never reopen or seek the previous track")
        XCTAssertEqual(
            state.playbackEngine.currentTimeSeconds,
            0.0,
            accuracy: 0.01,
            "Failed bookmark playback must stay stopped at 0.0 and never seek to 195.0 on the previous track"
        )
        XCTAssertNotEqual(state.playbackProgress.currentTimeSeconds, 195.0, accuracy: 1.0)

        // 2. Medium B4: Virtualized queue with unresolved trailing metadata still enforces artist separation 18 positions back
        var conflictTail = Track(filePath: "/music/sep/conflict_old.flac", format: .flac)
        conflictTail.title = "Older Conflict Track"
        conflictTail.artists = ["Rare Quartet"]
        conflictTail.albumArtists = ["Rare Quartet"]
        conflictTail.album = "Album 0"
        conflictTail.durationSeconds = 200

        var fillerTracks: [Track] = []
        for idx in 1...17 {
            var f = Track(filePath: "/music/sep/filler_\(idx).flac", format: .flac)
            f.title = "Filler \(idx)"
            f.artists = ["Distinct Artist \(idx)"]
            f.albumArtists = ["Distinct Artist \(idx)"]
            f.album = "Filler Album \(idx)"
            f.durationSeconds = 180
            fillerTracks.append(f)
        }

        var conflictCandidate = Track(filePath: "/music/sep/conflict_new.flac", format: .flac)
        conflictCandidate.title = "Blocked Conflict Candidate"
        conflictCandidate.artists = ["Rare Quartet"]
        conflictCandidate.albumArtists = ["Rare Quartet"]
        conflictCandidate.album = "Album New"
        conflictCandidate.durationSeconds = 210

        var safeCandidate = Track(filePath: "/music/sep/safe_new.flac", format: .flac)
        safeCandidate.title = "Allowed Safe Candidate"
        safeCandidate.artists = ["Fresh Ensemble"]
        safeCandidate.albumArtists = ["Fresh Ensemble"]
        safeCandidate.album = "Fresh Album"
        safeCandidate.durationSeconds = 210

        let sepTracks = [conflictTail] + fillerTracks + [conflictCandidate, safeCandidate]
        try await state.database.upsertTracks(sepTracks)

        // Place conflictTail 18 positions from the tail of the queue (outside old 12-track limit, inside 20-track window)
        state.clearQueue()
        let queueIDs = [conflictTail.id] + fillerTracks.map(\.id)
        state.queueManager.replaceQueue(queueIDs, startAt: 0, tracksByID: [:])
        // Simulate unhydrated virtualized >1,000-track queue where trailing tracks are NOT in any in-memory cache
        state.allTracks = []
        state.tracksByID = [:]
        state.resolvedTrackCache = [:]
        XCTAssertNil(state.queueTracksByID[conflictTail.id])

        state.updateAutoDJRules {
            $0.minRating = 0
            $0.recentlyPlayedHours = 0
            $0.artistSeparation = 20
        }
        await state.queueWeightedMixPreview(tracks: [conflictCandidate, safeCandidate])
        XCTAssertEqual(
            state.queueManager.queue.last,
            safeCandidate.id,
            "Safe candidate must be appended"
        )
        XCTAssertFalse(
            state.queueManager.queue.contains(conflictCandidate.id),
            "Virtualized queue must resolve uncached trailing metadata from SQLite and enforce 18-track artist separation"
        )

        // 3. Medium B1: Unicode case-equivalent multi-disc Play Album in virtualized mode under Shuffle
        var ete1 = Track(filePath: "/music/ete_ui/d1.flac", format: .flac)
        ete1.title = "Matin"
        ete1.artists = ["Camille"]
        ete1.albumArtists = ["Camille"]
        ete1.album = "été (Disc 1)"
        ete1.trackNumber = 1
        var ete2 = Track(filePath: "/music/ete_ui/d2.flac", format: .flac)
        ete2.title = "Soir"
        ete2.artists = ["Camille"]
        ete2.albumArtists = ["Camille"]
        ete2.album = "Été (Disc 2)"
        ete2.trackNumber = 1
        try await state.database.upsertTracks([ete1, ete2])

        state.shuffleMode = .tracks
        state.allTracks = []
        state.displayedTracks = [ete1]
        await state.playContainingAlbum(for: ete1)
        XCTAssertEqual(
            state.queueTrackIDs,
            [ete1.id, ete2.id],
            "Virtualized Play Album must match non-ASCII case-equivalent multi-disc titles in Disc 1 -> Disc 2 order"
        )
    }
}
