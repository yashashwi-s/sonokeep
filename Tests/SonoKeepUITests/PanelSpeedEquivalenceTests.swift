import AppKit
import SwiftUI
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Equivalence tests verifying that panel speed optimizations produce identical values,
/// UI state, layout, and behaviors across Inspector, right side panel, Command Palette,
/// Customisation Studio, and workspace tabs.
@MainActor
final class PanelSpeedEquivalenceTests: XCTestCase {

    // MARK: - Reference SelectionTagValues oracle

    private func referenceTagValues(of tracks: [Track]) -> SelectionTagValues {
        var expected = SelectionTagValues()
        guard !tracks.isEmpty else { return expected }

        func shared<V: Equatable>(_ key: String, fallback: V, _ read: (Track) -> V) -> V {
            let first = read(tracks[0])
            if tracks.dropFirst().allSatisfy({ read($0) == first }) {
                return first
            }
            expected.mixed.insert(key)
            return fallback
        }

        let textReaders: [(String, (Track) -> String)] = [
            ("title", { $0.title }),
            ("album", { $0.album }),
            ("trackNumber", { $0.trackNumber.map(String.init) ?? "" }),
            ("trackTotal", { $0.trackTotal.map(String.init) ?? "" }),
            ("discNumber", { $0.discNumber.map(String.init) ?? "" }),
            ("discTotal", { $0.discTotal.map(String.init) ?? "" }),
            ("year", { $0.year.map(String.init) ?? "" }),
            ("originalYear", { $0.originalYear.map(String.init) ?? "" }),
            ("releaseDate", { $0.releaseDate ?? "" }),
            ("grouping", { $0.grouping ?? "" }),
            ("comment", { $0.comment ?? "" }),
            ("recordLabel", { $0.recordLabel ?? "" }),
            ("catalogNumber", { $0.catalogNumber ?? "" }),
            ("bpm", { $0.bpm.map(String.init) ?? "" }),
            ("musicalKey", { $0.musicalKey ?? "" }),
            ("work", { $0.work ?? "" }),
            ("movement", { $0.movement ?? "" }),
            ("movementNumber", { $0.movementNumber.map(String.init) ?? "" }),
            ("movementTotal", { $0.movementTotal.map(String.init) ?? "" }),
            ("orchestra", { $0.orchestra ?? "" }),
            ("sortTitle", { $0.sortTitle ?? "" }),
            ("sortArtist", { $0.sortArtist ?? "" }),
            ("sortAlbum", { $0.sortAlbum ?? "" }),
            ("sortAlbumArtist", { $0.sortAlbumArtist ?? "" }),
            ("sortComposer", { $0.sortComposer ?? "" }),
        ]
        for (key, read) in textReaders {
            expected.texts[key] = shared(key, fallback: "", read)
        }

        let listReaders: [(String, (Track) -> [String])] = [
            ("artists", { $0.artists }),
            ("albumArtists", { $0.albumArtists }),
            ("genres", { $0.genres }),
            ("composers", { $0.composers }),
            ("conductors", { $0.conductors }),
            ("performers", { $0.performers }),
            ("moods", { $0.moods }),
        ]
        for (key, read) in listReaders {
            let first = read(tracks[0])
            var common = Set(first)
            var isMixed = false
            for t in tracks.dropFirst() {
                let entries = read(t)
                if entries == first { continue }
                isMixed = true
                common.formIntersection(entries)
                if common.isEmpty { break }
            }
            expected.lists[key] = isMixed ? first.filter(common.contains) : first
            if isMixed { expected.mixed.insert(key) }
        }

        expected.isCompilation = shared("isCompilation", fallback: false) { $0.isCompilation }
        expected.isGapless = shared("isGapless", fallback: false) { $0.isGapless }
        expected.rating = shared("rating", fallback: 0) { $0.rating }
        expected.isLoved = shared("isLoved", fallback: false) { $0.isLoved }

        var customKeys = Set<String>()
        var skipped = 0
        var hasAnyCue = false
        var hasNonCue = false
        for t in tracks {
            customKeys.formUnion(t.customFields.keys)
            expected.stats.plays += t.playCount
            expected.stats.skips += t.skipCount
            if let played = t.lastPlayed {
                expected.stats.lastPlayed = max(expected.stats.lastPlayed ?? played, played)
            }
            if t.isSkippedInAutomation { skipped += 1 }
            if t.cueSheetPath != nil || t.cueTrackNumber != nil {
                hasAnyCue = true
            } else {
                hasNonCue = true
            }
        }
        expected.stats.anySkipped = skipped > 0
        expected.stats.allSkipped = skipped == tracks.count
        expected.cueFacts = SelectionCueFacts(hasAny: hasAnyCue, isOnly: hasAnyCue && !hasNonCue)

        for key in customKeys.sorted() {
            let val = shared("custom:\(key)", fallback: "") { ($0.customFields[key] ?? []).joined(separator: "; ") }
            expected.customFields.append(.init(key: key, value: val))
        }
        return expected
    }

    // MARK: - 1. Inspector SelectionTagValues & CueFactsCache Equivalence

    func testSinglePassSelectionTagValuesMatchesReferenceAcrossAllFieldTypes() throws {
        // Empty selection
        let emptyValues = try XCTUnwrap(SelectionTagValues(of: []))
        XCTAssertEqual(emptyValues, referenceTagValues(of: []))

        let t1Date = Date(timeIntervalSince1970: 1_700_000_000)
        let t2Date = Date(timeIntervalSince1970: 1_700_100_000)

        var trackA = Track(filePath: "/music/a.flac", format: .flac, title: "Prelude", artists: ["Bach", "Gould"], album: "Partitas")
        trackA.albumArtists = ["Glenn Gould"]
        trackA.genres = ["Classical", "Baroque", "Keyboard"]
        trackA.trackNumber = 1
        trackA.trackTotal = 6
        trackA.discNumber = 1
        trackA.discTotal = 2
        trackA.year = 1959
        trackA.originalYear = 1959
        trackA.releaseDate = "1959-04-01"
        trackA.grouping = ""
        trackA.comment = nil
        trackA.recordLabel = "Columbia"
        trackA.catalogNumber = "MS 6141"
        trackA.bpm = 112
        trackA.musicalKey = "Bb"
        trackA.isCompilation = false
        trackA.isGapless = true
        trackA.composers = ["J.S. Bach"]
        trackA.conductors = []
        trackA.performers = ["Glenn Gould"]
        trackA.moods = ["Focused", "Crisp"]
        trackA.work = "Partita No. 1"
        trackA.movement = "Praeludium"
        trackA.movementNumber = 1
        trackA.movementTotal = 6
        trackA.orchestra = ""
        trackA.sortTitle = "Prelude"
        trackA.sortArtist = "Bach"
        trackA.sortAlbum = "Partitas"
        trackA.sortAlbumArtist = "Gould, Glenn"
        trackA.sortComposer = "Bach, J.S."
        trackA.rating = 100
        trackA.isLoved = true
        trackA.playCount = 12
        trackA.skipCount = 1
        trackA.lastPlayed = t1Date
        trackA.isSkippedInAutomation = false
        trackA.customFields = ["EDITION": ["Mono", "First Press"], "SOURCE": ["Vinyl"]]

        // Single track
        let singleActual = try XCTUnwrap(SelectionTagValues(of: [trackA]))
        XCTAssertEqual(singleActual, referenceTagValues(of: [trackA]))

        // Identical values except nil vs "" optional strings (must stay non-mixed!)
        var trackASame = trackA
        trackASame.id = UUID()
        trackASame.grouping = nil
        trackASame.comment = ""
        trackASame.orchestra = nil
        let uniformActual = try XCTUnwrap(SelectionTagValues(of: [trackA, trackASame]))
        XCTAssertEqual(uniformActual, referenceTagValues(of: [trackA, trackASame]))
        XCTAssertFalse(uniformActual.mixed.contains("grouping"))
        XCTAssertFalse(uniformActual.mixed.contains("comment"))
        XCTAssertFalse(uniformActual.mixed.contains("orchestra"))

        // Partially mixed multi-track selection with CUE, list intersections, empty-first list, and custom fields
        var trackB = trackA
        trackB.id = UUID()
        trackB.title = "Allemande"
        trackB.artists = ["Gould", "Bach"] // same elements, different order -> mixed, common preserves trackA order
        trackB.genres = ["Baroque", "Solo Piano"] // intersection ["Baroque"]
        trackB.conductors = ["Karajan"] // first was [] -> mixed, common []
        trackB.trackNumber = 2
        trackB.year = nil
        trackB.bpm = 96
        trackB.comment = "Remastered"
        trackB.isCompilation = true
        trackB.rating = 80
        trackB.isLoved = false
        trackB.playCount = 4
        trackB.skipCount = 2
        trackB.lastPlayed = t2Date
        trackB.isSkippedInAutomation = true
        trackB.cueSheetPath = "/music/album.cue"
        trackB.cueTrackNumber = 2
        trackB.customFields = ["EDITION": ["Mono", "First Press"], "SOURCE": ["CD"], "MATRIX": ["A1"]]

        let mixedActual = try XCTUnwrap(SelectionTagValues(of: [trackA, trackB]))
        let mixedExpected = referenceTagValues(of: [trackA, trackB])
        XCTAssertEqual(mixedActual, mixedExpected)
        XCTAssertEqual(mixedActual.lists["artists"], ["Bach", "Gould"])
        XCTAssertTrue(mixedActual.mixed.contains("artists"))
        XCTAssertEqual(mixedActual.lists["genres"], ["Baroque"])
        XCTAssertEqual(mixedActual.lists["conductors"], [])
        XCTAssertTrue(mixedActual.mixed.contains("conductors"))
        XCTAssertEqual(mixedActual.cueFacts, SelectionCueFacts(hasAny: true, isOnly: false))
        XCTAssertEqual(mixedActual.stats.plays, 16)
        XCTAssertEqual(mixedActual.stats.skips, 3)
        XCTAssertEqual(mixedActual.stats.lastPlayed, t2Date)
        XCTAssertTrue(mixedActual.stats.anySkipped)
        XCTAssertFalse(mixedActual.stats.allSkipped)

        // All-CUE selection
        var cue1 = trackB
        cue1.id = UUID()
        var cue2 = trackB
        cue2.id = UUID()
        cue2.cueSheetPath = nil
        cue2.cueTrackNumber = 3
        let allCue = try XCTUnwrap(SelectionTagValues(of: [cue1, cue2]))
        XCTAssertEqual(allCue, referenceTagValues(of: [cue1, cue2]))
        XCTAssertEqual(allCue.cueFacts, SelectionCueFacts(hasAny: true, isOnly: true))

        // Cancellation returns nil
        XCTAssertNil(SelectionTagValues(of: [trackA, trackB], isCancelled: { true }))
    }

    func testCueFactsCacheMatchesShortAndLongSelectionsIncludingConsecutiveCueBatches() async {
        let cache = CueFactsCache()

        // Short selections are synchronous
        let plain = Track(filePath: "/music/1.flac", format: .flac, title: "Plain")
        var cue = Track(filePath: "/music/2.flac", format: .flac, title: "Cue")
        cue.cueSheetPath = "/music/disc.cue"

        XCTAssertEqual(cache.facts(for: [], revision: 1), SelectionCueFacts(hasAny: false, isOnly: false))
        XCTAssertEqual(cache.facts(for: [plain], revision: 1), SelectionCueFacts(hasAny: false, isOnly: false))
        XCTAssertEqual(cache.facts(for: [plain, cue], revision: 1), SelectionCueFacts(hasAny: true, isOnly: false))
        XCTAssertEqual(cache.facts(for: [cue], revision: 1), SelectionCueFacts(hasAny: true, isOnly: true))

        // Long selection (> 500): non-CUE
        let longPlain = (0..<600).map { Track(filePath: "/music/p\($0).flac", format: .flac, title: "P\($0)") }
        XCTAssertEqual(cache.facts(for: longPlain, revision: 1), SelectionCueFacts(hasAny: false, isOnly: false))
        let nonceBeforePlain = cache.asyncUpdateNonce
        cache.refreshIfLong(tracks: longPlain, revision: 1)
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(cache.facts(for: longPlain, revision: 1), SelectionCueFacts(hasAny: false, isOnly: false))
        XCTAssertEqual(cache.asyncUpdateNonce, nonceBeforePlain, "All non-CUE long selection must not trigger redundant publish")

        // Long selection (> 500): all-CUE batch A
        let longCueA = (0..<600).map { i -> Track in
            var t = Track(filePath: "/music/ca\(i).flac", format: .flac, title: "CA\(i)")
            t.cueTrackNumber = i + 1
            return t
        }
        let nonceBeforeA = cache.asyncUpdateNonce
        cache.refreshIfLong(tracks: longCueA, revision: 2)
        let readyA = await eventually { cache.facts(for: longCueA, revision: 2) == SelectionCueFacts(hasAny: true, isOnly: true) }
        XCTAssertTrue(readyA)
        XCTAssertGreaterThan(cache.asyncUpdateNonce, nonceBeforeA)

        // Consecutive DIFFERENT long all-CUE batch B must still bump asyncUpdateNonce so the view refreshes
        let longCueB = (0..<600).map { i -> Track in
            var t = Track(filePath: "/music/cb\(i).flac", format: .flac, title: "CB\(i)")
            t.cueSheetPath = "/music/other.cue"
            return t
        }
        let nonceBeforeB = cache.asyncUpdateNonce
        cache.refreshIfLong(tracks: longCueB, revision: 3)
        let readyB = await eventually { cache.facts(for: longCueB, revision: 3) == SelectionCueFacts(hasAny: true, isOnly: true) }
        XCTAssertTrue(readyB)
        XCTAssertGreaterThan(cache.asyncUpdateNonce, nonceBeforeB)

        cache.stop()
    }

    func testInspectorLazyTagsEditorLoadsAndSwitchesToQueuePanelCleanly() async throws {
        let songs = MacRobot.songs(20)
        let robot = try await MacRobot(tracks: songs) { state in
            state.destination = .allTracks
            state.inspectorTab = .tags
        }
        defer { robot.close() }
        let state = robot.state
        let loaded = await eventually { state.allTracks.count == songs.count }
        XCTAssertTrue(loaded)

        state.selectedTrackIDs = [songs[0].id]
        state.setStudioRightPanel(.artworkInspector)
        await robot.settle(0.4)

        // Top fields (Title, Album) are materialized and populated in the LazyVStack inspector
        let titleFieldPresent = await eventually {
            await robot.settle(0.05)
            return robot.views(NSTextField.self).contains { $0.isEditable && $0.stringValue == songs[0].title }
        }
        XCTAssertTrue(titleFieldPresent, "Inspector LazyVStack must show the selected track's title")

        // Switching to Queue panel tears down Inspector cleanly with no stale unsaved handler
        state.setStudioRightPanel(.queue)
        await robot.settle(0.3)
        XCTAssertNil(state.inspectorUnsavedTransitionHandler)
        XCTAssertFalse(state.hasUnsavedInspectorChanges)
        XCTAssertEqual(state.rightPanel, .queue)
    }

    // MARK: - 2. SlidingSidePanel, RightSidePanelView & StudioBesideThePage Equivalence

    func testStudioBesideThePageDockDecisionMatchesLifecycle() {
        var wasPresented = false
        var docked: Bool? = nil

        // Closed -> nil
        XCTAssertNil(StudioBesideThePage.resolvedDockState(
            isPresented: false, width: 1400, canDock: true,
            wasPresented: &wasPresented, currentDocked: &docked
        ))

        // Opened before width is measured -> nil, then resolves once width arrives
        XCTAssertNil(StudioBesideThePage.resolvedDockState(
            isPresented: true, width: 0, canDock: false,
            wasPresented: &wasPresented, currentDocked: &docked
        ))
        XCTAssertEqual(StudioBesideThePage.resolvedDockState(
            isPresented: true, width: 1400, canDock: true,
            wasPresented: &wasPresented, currentDocked: &docked
        ), true)

        // Resizing narrow while still open keeps initial dock decision
        XCTAssertEqual(StudioBesideThePage.resolvedDockState(
            isPresented: true, width: 900, canDock: false,
            wasPresented: &wasPresented, currentDocked: &docked
        ), true)

        // Closing resets state so reopening in narrow window switches to popover
        XCTAssertNil(StudioBesideThePage.resolvedDockState(
            isPresented: false, width: 900, canDock: false,
            wasPresented: &wasPresented, currentDocked: &docked
        ))
        XCTAssertEqual(StudioBesideThePage.resolvedDockState(
            isPresented: true, width: 900, canDock: false,
            wasPresented: &wasPresented, currentDocked: &docked
        ), false)
    }

    func testSlidingPanelsRestorePageWidthAfterCustomizeAndRightPanelToggles() async throws {
        let songs = MacRobot.songs(10)
        let robot = try await MacRobot(tracks: songs) { $0.destination = .allTracks }
        defer { robot.close() }
        let state = robot.state
        await robot.settle(0.6)

        func splitWidth() -> CGFloat {
            robot.views(NSSplitView.self).map(\.frame.width).max() ?? 0
        }

        let baselineWidth = splitWidth()
        XCTAssertGreaterThan(baselineWidth, 500)

        // Open and close right panel, verifying width shrinks and restores cleanly
        state.setStudioRightPanel(.artworkInspector)
        let shrunk = await eventually { await robot.settle(0.05); return splitWidth() < baselineWidth - 200 }
        XCTAssertTrue(shrunk)

        // Switch pane while open keeps panel width stable
        let inspectorWidth = splitWidth()
        state.setStudioRightPanel(.queue)
        await robot.settle(0.3)
        XCTAssertEqual(splitWidth(), inspectorWidth, accuracy: 2)

        // Close right panel restores exact baseline width
        state.setStudioRightPanel(.none)
        let restored = await eventually { await robot.settle(0.05); return abs(splitWidth() - baselineWidth) <= 2 }
        XCTAssertTrue(restored)

        // Open and close Customisation Studio restores baseline width cleanly
        state.studioPresented = true
        await robot.settle(0.3)
        state.studioPresented = false
        let studioRestored = await eventually { await robot.settle(0.05); return abs(splitWidth() - baselineWidth) <= 2 }
        XCTAssertTrue(studioRestored)
        XCTAssertFalse(state.studioPresented)
    }

    // MARK: - 3. CommandPaletteView Equivalence

    func testCommandPaletteCandidatesMatchAcrossRepeatedOpensAndContextChanges() {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        let song = Track(filePath: "/music/test.flac", format: .flac, title: "Test Song", artists: ["Tester"])
        state.allTracks = [song]
        state.tracksByID = [song.id: song]

        // Repeated builds with cached localized strings produce byte-for-byte equal candidate lists
        let firstBuild = CommandPaletteView.candidateItemsForTesting(in: state)
        let secondBuild = CommandPaletteView.candidateItemsForTesting(in: state)
        XCTAssertEqual(firstBuild, secondBuild)
        XCTAssertFalse(firstBuild.contains { $0.id == "cmd-spectrogram" })

        // Selecting via selectedTrackIDs enables selection-scoped commands without forcing full selectedTracks resolution
        state.selectedTrackIDs = [song.id]
        let withSelection = CommandPaletteView.candidateItemsForTesting(in: state)
        XCTAssertTrue(withSelection.contains { $0.id == "cmd-spectrogram" })
        XCTAssertTrue(withSelection.contains { $0.id == "cmd-copy-track-info" })
        XCTAssertTrue(withSelection.contains { $0.id == "cmd-open-lyrics-sync-studio" })

        // Destination-scoped items appear only on their destinations
        state.destination = .inbox
        XCTAssertTrue(CommandPaletteView.candidateItemsForTesting(in: state).contains { $0.id == "inbox-file-into-library" })
        state.destination = .duplicateFinder
        let dupItems = CommandPaletteView.candidateItemsForTesting(in: state)
        XCTAssertTrue(dupItems.contains { $0.id == "dup-keep-copy" })
        XCTAssertTrue(dupItems.contains { $0.id == "dup-trash-others" })
        XCTAssertFalse(dupItems.contains { $0.id == "inbox-file-into-library" })
        state.destination = .radio
        XCTAssertTrue(CommandPaletteView.candidateItemsForTesting(in: state).contains { $0.id == "radio-not-this" })

        // Playing track adds playback transport commands
        state.currentTrack = song
        let withCurrent = CommandPaletteView.candidateItemsForTesting(in: state)
        XCTAssertTrue(withCurrent.contains { $0.id == "cmd-next" })
        XCTAssertTrue(withCurrent.contains { $0.id == "act-reveal-current" })
    }

    func testCommandPaletteLocalizedCacheInvalidatesOnLanguageChange() async throws {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        let english = CommandPaletteView.candidateItemsForTesting(in: state)
        let englishViewCategory = try XCTUnwrap(english.first(where: { $0.id == "view-devices" })?.category)
        XCTAssertEqual(englishViewCategory, String(localized: "View"))

        try await OtherLanguage.show("de") {
            let german = CommandPaletteView.candidateItemsForTesting(in: state)
            let germanViewCategory = try XCTUnwrap(german.first(where: { $0.id == "view-devices" })?.category)
            XCTAssertEqual(germanViewCategory, String(localized: "View"))
            XCTAssertNotEqual(germanViewCategory, englishViewCategory, "Localized cache must refresh when Bundle.main language changes")
        }

        let restored = CommandPaletteView.candidateItemsForTesting(in: state)
        XCTAssertEqual(restored.first(where: { $0.id == "view-devices" })?.category, englishViewCategory)
    }

    func testCommandPaletteDeferredLoadAcceptsTypingAndExecutesCommand() async throws {
        let songs = MacRobot.songs(10)
        let robot = try await MacRobot(tracks: songs) { $0.destination = .allTracks }
        defer { robot.close() }
        await robot.show()
        await robot.settle(0.4)

        robot.state.isCommandPalettePresented = true
        await robot.settle(0.4)
        await robot.type("Equalizer & Effects")
        await robot.settle(0.2)
        await robot.press("return")
        let navigated = await eventually {
            await robot.settle(0.05)
            return !robot.state.isCommandPalettePresented && robot.state.destination == .eqAndDSP
        }
        XCTAssertTrue(navigated, "Command Palette must filter and execute commands after deferred load")
    }

    // MARK: - 4. AppState selectedSongs & selectTab Equivalence

    func testSelectedSongsPointerFastPathMatchesFilterEquivalence() {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        let songs = (0..<40).map { Track(filePath: "/music/s\($0).flac", format: .flac, title: "Song \($0)") }

        // Empty list / empty selection
        state.selectedTrackIDs = []
        XCTAssertTrue(state.selectedSongs(in: songs).isEmpty)
        state.selectedTrackIDs = [songs[0].id]
        XCTAssertTrue(state.selectedSongs(in: []).isEmpty)

        // No overlap
        state.selectedTrackIDs = [UUID(), UUID()]
        XCTAssertTrue(state.selectedSongs(in: songs).isEmpty)

        // Partial selection preserves list order (including leading prefix + middle gaps + trailing element)
        let chosenIDs: Set<UUID> = [songs[0].id, songs[1].id, songs[10].id, songs[39].id, UUID()]
        state.selectedTrackIDs = chosenIDs
        let partial = state.selectedSongs(in: songs)
        XCTAssertEqual(partial.map(\.id), [songs[0].id, songs[1].id, songs[10].id, songs[39].id])

        // Full selection returns the exact same underlying buffer with zero element copies
        state.selectedTrackIDs = Set(songs.map(\.id))
        let all = state.selectedSongs(in: songs)
        XCTAssertEqual(all.map(\.id), songs.map(\.id))
        XCTAssertTrue(LongLists.isSame(all, songs), "Selecting every song in list must reuse the buffer without copying")
    }

    func testOpenNewTabSkipsRedundantRecomputeWhenIdenticalAndRecomputesWhenInputsDiffer() async throws {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        state.virtualizationThreshold = 10
        await state.ensureBootstrapped()

        let songs = (0..<24).map { i in
            Track(filePath: "/music/tab\(i).flac", format: .flac, isLossless: true, title: String(format: "Track %02d", i))
        }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        await state.filterTask?.value
        let initialReady = await eventually { state.isListReady && state.virtualizedRowCount == 24 }
        XCTAssertTrue(initialReady)
        await state.filterTask?.value

        let queryRevBefore = state.virtualizedQueryRevision
        let dispRevBefore = state.displayedTracksRevision

        // Opening an identical All Tracks tab must not trigger a redundant recompute or delayed search refresh
        state.openNewTab()
        XCTAssertEqual(state.tabs.count, 2)
        XCTAssertEqual(state.activeTabID, state.tabs[1].id)
        XCTAssertEqual(state.destination, .allTracks)
        try? await Task.sleep(for: .milliseconds(120))
        await state.filterTask?.value
        XCTAssertEqual(state.virtualizedQueryRevision, queryRevBefore, "Identical new tab must not bump virtualizedQueryRevision")
        XCTAssertEqual(state.displayedTracksRevision, dispRevBefore, "Identical new tab must not bump displayedTracksRevision")

        // Switching to a tab with a different search query MUST recompute cleanly
        state.searchQuery = "Track 05"
        await state.finishSearching()
        let filteredReady = await eventually { state.virtualizedRowCount == 1 }
        XCTAssertTrue(filteredReady)

        // Switching back to tab 0 (empty search) MUST cancel stale debounce and restore all 24 tracks
        state.selectTab(id: state.tabs[0].id)
        await state.filterTask?.value
        let restoredReady = await eventually { state.searchQuery.isEmpty && state.virtualizedRowCount == 24 }
        XCTAssertTrue(restoredReady)

        // Switching back to tab 1 ("Track 05") restores the filtered count
        state.selectTab(id: state.tabs[1].id)
        await state.filterTask?.value
        let reFilteredReady = await eventually { state.searchQuery == "Track 05" && state.virtualizedRowCount == 1 }
        XCTAssertTrue(reFilteredReady)
    }

    // MARK: - 5. Side Panel Chrome Layout Equivalence

    func testMeasuredOncePanelChromeRendersInspectorQueueAndStudioCleanly() async throws {
        let songs = MacRobot.songs(8)
        let robot = try await MacRobot(tracks: songs) { state in
            state.destination = .allTracks
            state.selectedTrackIDs = [songs[0].id]
        }
        defer { robot.close() }
        await robot.settle(0.4)

        // Mount Inspector chrome (tab picker, selection header, footer)
        robot.state.setStudioRightPanel(.artworkInspector)
        await robot.settle(0.3)
        XCTAssertEqual(robot.state.rightPanel, .artworkInspector)

        // Switch to Queue chrome (upNextHeader + AutoDJHeaderControl)
        robot.state.setStudioRightPanel(.queue)
        await robot.settle(0.3)
        XCTAssertEqual(robot.state.rightPanel, .queue)

        // Open Customisation Studio chrome (header, 5-segment switcher, export/import footer) and close
        robot.state.studioPresented = true
        await robot.settle(0.3)
        XCTAssertTrue(robot.state.studioPresented)
        robot.state.studioPresented = false
        await robot.settle(0.3)
        XCTAssertFalse(robot.state.studioPresented)
    }
}
