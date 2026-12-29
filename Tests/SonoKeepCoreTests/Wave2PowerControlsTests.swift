import Foundation
import XCTest
@testable import SonoKeepCore

final class Wave2PowerControlsTests: XCTestCase {

    // MARK: - B1: Double-Click Explanations & Middle-Click Metadata Pivot Matching

    func testDoubleClickActionsIncludeAllSixModesAndQueueExplanations() {
        XCTAssertEqual(TrackDoubleClickAction.allCases.count, 6)
        for mode in TrackDoubleClickAction.allCases {
            XCTAssertFalse(mode.displayName.isEmpty)
            XCTAssertFalse(mode.explanation.isEmpty)
        }
        // Queue-replacing choices must explicitly state what happens to upcoming tracks
        for replacing: TrackDoubleClickAction in [.playFromHere, .playNowReplaceQueue, .playAlbum] {
            XCTAssertTrue(
                replacing.explanation.localizedCaseInsensitiveContains("replace")
                    && replacing.explanation.localizedCaseInsensitiveContains("upcoming"),
                "Expected \(replacing) explanation to mention replacing upcoming tracks: \(replacing.explanation)"
            )
        }
        XCTAssertTrue(TrackDoubleClickAction.playNowKeepQueue.explanation.localizedCaseInsensitiveContains("keeps"))
    }

    func testMetadataPivotMatchingAcrossFields() {
        var track = Track(filePath: "/music/miles/so_what.flac", format: .flac)
        track.artists = ["Miles Davis", "John Coltrane"]
        track.albumArtists = ["Miles Davis"]
        track.album = "Kind of Blue"
        track.genres = ["Jazz", "Modal Jazz"]
        track.composers = ["Miles Davis"]
        track.year = 1959
        track.recordLabel = "Columbia"
        track.grouping = "Classic Quartet"

        XCTAssertTrue(MetadataPivotField.artist.matches(track: track, value: "john coltrane"))
        XCTAssertFalse(MetadataPivotField.artist.matches(track: track, value: "Bill Evans"))
        XCTAssertTrue(MetadataPivotField.album.matches(track: track, value: "KIND OF BLUE"))
        XCTAssertTrue(MetadataPivotField.genre.matches(track: track, value: "Modal Jazz"))
        XCTAssertTrue(MetadataPivotField.year.matches(track: track, value: "1959"))
        XCTAssertFalse(MetadataPivotField.year.matches(track: track, value: "1960"))
        XCTAssertTrue(MetadataPivotField.recordLabel.matches(track: track, value: "columbia"))
        XCTAssertTrue(MetadataPivotField.grouping.matches(track: track, value: "Classic Quartet"))
        XCTAssertEqual(MetadataPivotField.fromTableColumnID("artist"), .artist)
        XCTAssertNil(MetadataPivotField.fromTableColumnID("rating"))
    }

    // MARK: - B2: Command Catalog Count, Conflict Detection & Reserved Shortcuts

    func testCommandCatalogHasAtLeastFiftyAssignableCommands() {
        XCTAssertGreaterThanOrEqual(SonoKeepCommandID.assignableCommands.count, 50)
        XCTAssertTrue(SonoKeepCommandID.assignableCommands.contains(.switchLibrary), "Wave 3 Multi-Library Switcher command must be assignable")
        XCTAssertFalse(SonoKeepCommandID.playNextSelection.supportsGlobalShortcut)
        XCTAssertFalse(SonoKeepCommandID.playLastSelection.supportsGlobalShortcut)

        let defaults = SonoKeepCommandID.defaultShortcutAssignments
        // Existing 7 global defaults + Cmd+D bookmark default
        XCTAssertEqual(defaults[.playPause]?.scope, .global)
        XCTAssertEqual(defaults[.addBookmark]?.scope, .app)
        XCTAssertEqual(defaults[.addBookmark]?.combo?.displayString, "⌘D")
        XCTAssertNil(defaults[.rate4Half]?.combo)

        // Zero defaults may collide with each other, macOS reserved combos, or fixed native menu shortcuts.
        for (cmd, assignment) in defaults {
            guard let combo = assignment.combo else { continue }
            let validation = ShortcutConflictValidator.validate(proposed: combo, for: cmd, in: defaults)
            XCTAssertEqual(validation, .valid, "Default shortcut \(combo.displayString) for \(cmd) must be conflict-free")
        }

        // Target descriptions must distinguish queue/workspace commands from playing-track commands
        XCTAssertFalse(SonoKeepCommandID.toggleAutoDJ.targetScopeDescription(for: .global).localizedCaseInsensitiveContains("playing track"))
        XCTAssertFalse(SonoKeepCommandID.toggleTheaterMode.targetScopeDescription(for: .global).localizedCaseInsensitiveContains("playing track"))
        // Love targets selected tracks in App scope and playing track in Global scope
        XCTAssertTrue(SonoKeepCommandID.loveCurrentTrack.targetScopeDescription(for: .app).localizedCaseInsensitiveContains("selected"))
        XCTAssertTrue(SonoKeepCommandID.loveCurrentTrack.targetScopeDescription(for: .global).localizedCaseInsensitiveContains("playing track"))
    }

    func testShortcutConflictValidatorDetectsReservedFixedMenusAndInternalConflicts() {
        let assignments = SonoKeepCommandID.defaultShortcutAssignments
        let cmdQ = ShortcutKeyCombo(keyCode: 12, modifierBits: ShortcutKeyCombo.commandBit)
        if case .reservedSystem(let reason) = ShortcutConflictValidator.validate(proposed: cmdQ, for: .toggleAutoDJ, in: assignments) {
            XCTAssertTrue(reason.contains("Quit"))
        } else {
            XCTFail("Expected ⌘Q to be blocked as reserved macOS shortcut")
        }

        // Fixed native menu shortcuts (Opt+Cmd+0 Devices, Opt+Cmd+Right Seek 10s) must be flagged
        let optCmd0 = ShortcutKeyCombo(keyCode: 29, modifierBits: ShortcutKeyCombo.commandBit | ShortcutKeyCombo.optionBit)
        if case .reservedSystem(let reason) = ShortcutConflictValidator.validate(proposed: optCmd0, for: .speedReset, in: assignments) {
            XCTAssertTrue(reason.contains("Devices"))
        } else {
            XCTFail("Expected ⌥⌘0 to be blocked as fixed native menu shortcut (Devices)")
        }

        let optCmdRight = ShortcutKeyCombo(keyCode: 124, modifierBits: ShortcutKeyCombo.commandBit | ShortcutKeyCombo.optionBit)
        if case .reservedSystem(let reason) = ShortcutConflictValidator.validate(proposed: optCmdRight, for: .seekForward5, in: assignments) {
            XCTAssertTrue(reason.contains("Seek Forward"))
        } else {
            XCTFail("Expected ⌥⌘→ to be blocked as fixed native menu shortcut (Seek Forward 10s)")
        }

        let cmdE = ShortcutKeyCombo(keyCode: 14, modifierBits: ShortcutKeyCombo.commandBit)
        if case .reservedSystem(let reason) = ShortcutConflictValidator.validate(proposed: cmdE, for: .toggleAutoDJ, in: assignments) {
            XCTAssertTrue(reason.contains("Export Year in Review"))
        } else {
            XCTFail("Expected ⌘E to be blocked as fixed native menu shortcut (Export Year in Review Card)")
        }

        let cmdD = ShortcutKeyCombo(keyCode: 2, modifierBits: ShortcutKeyCombo.commandBit)
        if case .conflictsWith(let existing, let scope) = ShortcutConflictValidator.validate(proposed: cmdD, for: .toggleAutoDJ, in: assignments) {
            XCTAssertEqual(existing, .addBookmark)
            XCTAssertEqual(scope, .app)
        } else {
            XCTFail("Expected ⌘D to report conflict with Add Bookmark")
        }

        let ctrlOptSpace = ShortcutKeyCombo(keyCode: 49, modifierBits: ShortcutKeyCombo.controlBit | ShortcutKeyCombo.optionBit)
        if case .conflictsWith(let existing, let scope) = ShortcutConflictValidator.validate(proposed: ctrlOptSpace, for: .rate4Half, in: assignments) {
            XCTAssertEqual(existing, .playPause)
            XCTAssertEqual(scope, .global)
        } else {
            XCTFail("Expected ⌃⌥Space to report conflict with Global Play / Pause")
        }
    }

    /// macOS and SwiftUI put these into the menus too. Taken by another command, full screen lost its keys without a word.
    /// And Shift-Command-M was refused for a menu command that does not exist.
    func testTheSystemsOwnMenuKeysAreRefusedAndFreeOnesAreNot() {
        let command = ShortcutKeyCombo.commandBit, assignments = SonoKeepCommandID.defaultShortcutAssignments
        for (key, extra) in [(UInt32(3), ShortcutKeyCombo.controlBit), (1, ShortcutKeyCombo.controlBit), (4, ShortcutKeyCombo.optionBit)] {
            let combo = ShortcutKeyCombo(keyCode: key, modifierBits: command | extra)
            guard case .reservedSystem = ShortcutConflictValidator.validate(proposed: combo, for: .toggleMute, in: assignments) else {
                XCTFail("\(combo.displayString) is in the menus already"); continue
            }
        }
        let free = ShortcutKeyCombo(keyCode: 46, modifierBits: command | ShortcutKeyCombo.shiftBit)
        XCTAssertEqual(ShortcutConflictValidator.validate(proposed: free, for: .toggleMute, in: assignments), .valid)
    }

    // MARK: - B3: Half-Star Rating Math, Nonstandard Preservation & Accessibility

    func testHalfStarHitTestingSteppingAndVoiceOverAnnouncements() {
        // Left half of star 1 -> 10 (½), right half of star 1 -> 20 (1★)
        XCTAssertEqual(HalfStarRating.rating(forNormalizedX: 0.02), 10)
        XCTAssertEqual(HalfStarRating.rating(forNormalizedX: 0.14), 20)
        // Left half of star 4 -> 70 (3½★), right half of star 4 -> 80 (4★)
        XCTAssertEqual(HalfStarRating.rating(forNormalizedX: 0.62), 70)
        XCTAssertEqual(HalfStarRating.rating(forNormalizedX: 0.76), 80)
        XCTAssertEqual(HalfStarRating.rating(forNormalizedX: 0.99), 100)

        // Fill states for 3½ stars (70)
        XCTAssertEqual(HalfStarRating.starFillState(for: 70, starIndex: 1), 2)
        XCTAssertEqual(HalfStarRating.starFillState(for: 70, starIndex: 3), 2)
        XCTAssertEqual(HalfStarRating.starFillState(for: 70, starIndex: 4), 1)
        XCTAssertEqual(HalfStarRating.starFillState(for: 70, starIndex: 5), 0)

        // Nonstandard imported rating (e.g. 75) renders as 3½ visually and steps cleanly on edit
        XCTAssertEqual(HalfStarRating.starFillState(for: 75, starIndex: 4), 1)
        XCTAssertEqual(HalfStarRating.stepped(75, deltaHalfStars: 1), 80)
        XCTAssertEqual(HalfStarRating.stepped(75, deltaHalfStars: -1), 70)
        XCTAssertEqual(HalfStarRating.toggled(current: 70, target: 70), 0)
        XCTAssertEqual(HalfStarRating.toggled(current: 70, target: 80), 80)

        // VoiceOver announcements
        XCTAssertEqual(HalfStarRating.spokenAccessibilityValue(for: 70), "Three and a half out of five.")
        XCTAssertEqual(HalfStarRating.spokenAccessibilityValue(for: 100), "Five out of five.")
        XCTAssertEqual(HalfStarRating.spokenAccessibilityValue(for: 0), "Unrated")
    }

    // MARK: - B3 & B5: SQLite Schema v7 (Skip in Automation + CUE-Relative Bookmarks)

    func testSchemaV7PersistsSkipInAutomationAndCueBookmarks() async throws {
        let db = try LibraryDatabase(inMemory: true)
        defer { db.closeSynchronously() }

        var t1 = Track(filePath: "/music/live.flac", format: .flac, cueSheetPath: "/music/live.cue", cueTrackNumber: 1)
        t1.title = "Opening Set"
        t1.rating = 70
        t1.isSkippedInAutomation = true

        var t2 = Track(filePath: "/music/live.flac", format: .flac, cueSheetPath: "/music/live.cue", cueTrackNumber: 2)
        t2.title = "Encore"
        t2.rating = 90
        t2.isSkippedInAutomation = false

        try await db.upsertTracks([t1, t2])

        let fetched1 = try await db.fetchTrack(id: t1.id)
        XCTAssertEqual(fetched1?.rating, 70)
        XCTAssertEqual(fetched1?.isSkippedInAutomation, true)

        let skipped = try await db.fetchSkippedInAutomationTrackIDs()
        XCTAssertEqual(skipped, Set([t1.id]))

        try await db.updateTrackSkipInAutomation(trackIDs: [t1.id], isSkipped: false)
        try await db.updateTrackSkipInAutomation(trackIDs: [t2.id], isSkipped: true)
        let skippedAfter = try await db.fetchSkippedInAutomationTrackIDs()
        XCTAssertEqual(skippedAfter, Set([t2.id]))

        // Verify TrackRowSummary also projects isSkippedInAutomation
        let page = try await db.trackRows(TrackListRequest(sort: TrackSortSpec(field: "title", ascending: true)), offset: 0, limit: 10)
        let summary2 = page.rows.first { $0.id == t2.id }
        XCTAssertEqual(summary2?.isSkippedInAutomation, true)

        // Verify CUE-relative bookmarks stay isolated per cueTrackNumber on the same audio file
        let bm1 = TrackBookmark(trackID: t1.id, trackPath: t1.filePath, cueSheetPath: t1.cueSheetPath, cueTrackNumber: 1, positionSeconds: 42.5, name: "Bass intro")
        let bm2 = TrackBookmark(trackID: t2.id, trackPath: t2.filePath, cueSheetPath: t2.cueSheetPath, cueTrackNumber: 2, positionSeconds: 18.0, name: "Piano solo")
        try await db.upsertBookmark(bm1)
        try await db.upsertBookmark(bm2)

        let t1Bookmarks = try await db.fetchBookmarks(forTrackID: t1.id, trackPath: t1.filePath, cueSheetPath: t1.cueSheetPath, cueTrackNumber: 1)
        XCTAssertEqual(t1Bookmarks.map(\.name), ["Bass intro"])
        let t2Bookmarks = try await db.fetchBookmarks(forTrackID: t2.id, trackPath: t2.filePath, cueSheetPath: t2.cueSheetPath, cueTrackNumber: 2)
        XCTAssertEqual(t2Bookmarks.map(\.name), ["Piano solo"])

        try await db.deleteBookmark(id: bm1.id)
        let remaining = try await db.fetchAllBookmarks()
        XCTAssertEqual(remaining.map(\.id), [bm2.id])

        // Multi-track CUE fallback lookup must distinguish track 2 from track 1 on the same image file
        let resolvedCue2 = try await db.fetchTrack(filePath: "/music/live.flac", cueSheetPath: "/music/live.cue", cueTrackNumber: 2)
        XCTAssertEqual(resolvedCue2?.id, t2.id)
        let resolvedCue1 = try await db.fetchTrack(filePath: "/music/live.flac", cueSheetPath: "/music/live.cue", cueTrackNumber: 1)
        XCTAssertEqual(resolvedCue1?.id, t1.id)

        // Multi-disc album canonical lookup resolves both (Disc 1) and (Disc 2)
        var d1 = Track(filePath: "/music/box/d1t1.flac", format: .flac)
        d1.title = "Overture"
        d1.album = "Complete Sessions (Disc 1)"
        d1.albumArtists = ["Studio Quartet"]
        d1.trackNumber = 1
        var d2 = Track(filePath: "/music/box/d2t1.flac", format: .flac)
        d2.title = "Finale"
        d2.album = "Complete Sessions (Disc 2)"
        d2.albumArtists = ["Studio Quartet"]
        d2.trackNumber = 1
        try await db.upsertTracks([d1, d2])
        let multiDisc = try await db.fetchTracks(matchingAlbum: "Complete Sessions (Disc 1)")
        XCTAssertEqual(Set(multiDisc.map(\.id)), Set([d1.id, d2.id]))

        // Non-ASCII Unicode case differences ("été" vs "Été (Disc 2)") must not split multi-disc albums
        var u1 = Track(filePath: "/music/ete/d1t1.flac", format: .flac)
        u1.title = "Matin"
        u1.album = "été (Disc 1)"
        u1.albumArtists = ["Camille"]
        u1.trackNumber = 1
        var u2 = Track(filePath: "/music/ete/d2t1.flac", format: .flac)
        u2.title = "Soir"
        u2.album = "Été (Disc 2)"
        u2.albumArtists = ["Camille"]
        u2.trackNumber = 1
        try await db.upsertTracks([u1, u2])
        let unicodeMultiDisc = try await db.fetchTracks(matchingAlbum: "été (Disc 1)")
        XCTAssertEqual(Set(unicodeMultiDisc.map(\.id)), Set([u1.id, u2.id]))
    }

    // MARK: - B1 & B3: PlayQueueManager Determinism & Shuffle Exclusion

    func testPlayNowKeepingUpcomingAndShuffleSkipInAutomation() {
        let t1 = makeTrack(title: "One", artist: "A", album: "Alb1", trackNumber: 1)
        let t2 = makeTrack(title: "Two", artist: "B", album: "Alb1", trackNumber: 2)
        let t3 = makeTrack(title: "Three", artist: "C", album: "Alb2", trackNumber: 1, skipped: true)
        let t4 = makeTrack(title: "Four", artist: "D", album: "Alb2", trackNumber: 2)
        let t5 = makeTrack(title: "Five", artist: "E", album: "Alb3", trackNumber: 1)

        let byID = Dictionary(uniqueKeysWithValues: [t1, t2, t3, t4, t5].map { ($0.id, $0) })
        let qm = PlayQueueManager()
        qm.replaceQueue([t1.id, t2.id, t4.id], startAt: 0, tracksByID: byID)

        // Play Now, Keep Queue inserts t5 as current and keeps t2, t4 directly behind it
        qm.playNowKeepingUpcoming(t5.id, tracksByID: byID)
        XCTAssertEqual(qm.currentTrackID, t5.id)
        XCTAssertEqual(qm.upcomingTrackIDs, [t2.id, t4.id])

        // Shuffle mode excludes t3 (marked Skip in Automation) from upcoming order automatically
        qm.setSkippedInAutomationIDs([t3.id])
        qm.replaceQueue([t1.id, t2.id, t3.id, t4.id, t5.id], startAt: 0, tracksByID: byID)
        qm.setShuffleMode(.tracks, tracksByID: byID)
        XCTAssertEqual(qm.currentTrackID, t1.id)
        XCTAssertFalse(qm.upcomingTrackIDs.contains(t3.id), "Skipped-in-automation track must be excluded from Shuffle")
        XCTAssertEqual(Set(qm.upcomingTrackIDs), Set([t2.id, t4.id, t5.id]))

        // Play Album with preserveOrder: true must maintain exact disc/track order even while Shuffle is enabled
        qm.replaceQueue([t1.id, t2.id, t4.id, t5.id], startAt: 0, tracksByID: byID, preserveOrder: true)
        XCTAssertEqual(qm.queue, [t1.id, t2.id, t4.id, t5.id])
    }

    // MARK: - B3: Smart Playlist Rule for Skipped in Automation

    func testSmartPlaylistEvaluatorSupportsSkippedInAutomation() {
        let kept = makeTrack(title: "Kept", artist: "A", album: "X", skipped: false)
        let skipped = makeTrack(title: "Interlude", artist: "A", album: "X", skipped: true)
        let sp = SmartPlaylist(
            name: "Automation Exclusions",
            rootGroup: SmartRuleGroup(
                matchMode: .all,
                children: [.predicate(SmartRulePredicate(field: .isSkippedInAutomation, op: .isTrue, value: ""))]
            )
        )
        let matches = SmartPlaylistEvaluator().evaluate(sp, tracks: [kept, skipped])
        XCTAssertEqual(matches.map(\.id), [skipped.id])
    }

    // MARK: - B4: Strict Auto-DJ Rules & Weighted Playlist Mixer

    func testAutoDJStrictlyEnforcesRulesAndNeverLoosensExclusions() {
        let now = Date()
        let skippedHigh = makeTrack(title: "Skipped Gem", artist: "Artist 1", album: "A1", rating: 100, skipped: true)
        let recentTrack = makeTrack(title: "Just Played", artist: "Artist 2", album: "A2", rating: 100, lastPlayed: now.addingTimeInterval(-3600))
        let lowRated = makeTrack(title: "Low Rated", artist: "Artist 3", album: "A3", rating: 40)
        let eligible = makeTrack(title: "Perfect Match", artist: "Artist 4", album: "A4", rating: 90, lastPlayed: now.addingTimeInterval(-100_000))

        let rules = AutoDJRules(
            refillThreshold: 3,
            refillBatchSize: 10,
            minRating: 80,
            skipMarkedTracks: true,
            artistSeparation: 3,
            recentlyPlayedHours: 24
        )
        let engine = AutoDJEngine()
        let result = engine.generateMixWithRules(
            seed: .neverPlayed,
            rules: rules,
            library: [skippedHigh, recentTrack, lowRated, eligible],
            count: 5,
            referenceDate: now,
            randomSeed: 42
        )
        XCTAssertEqual(result.tracks.map(\.id), [eligible.id])

        // When zero tracks satisfy rules, Auto-DJ returns empty instead of relaxing rules
        let impossible = AutoDJRules(minRating: 100, skipMarkedTracks: true, artistSeparation: 3, recentlyPlayedHours: 24)
        let emptyResult = engine.generateMixWithRules(
            seed: .neverPlayed,
            rules: impossible,
            library: [skippedHigh, recentTrack, lowRated, eligible],
            count: 5,
            referenceDate: now,
            randomSeed: 42
        )
        XCTAssertTrue(emptyResult.tracks.isEmpty)
        XCTAssertNotNil(emptyResult.emptyReason)

        // Legacy generateMix must also honor Skip in Automation by default
        let legacyMix = engine.generateMix(
            seed: .neverPlayed,
            library: [skippedHigh, eligible],
            count: 5,
            referenceDate: now,
            randomSeed: 42
        )
        XCTAssertEqual(legacyMix.map(\.id), [eligible.id])
    }

    func testWeightedMixerProportionalRedistributionLocksDeduplicationAndWarnings() {
        var preset = WeightedMixPreset.defaultStarter() // 50 / 30 / 20
        XCTAssertEqual(preset.totalWeightPercent, 100)

        // Lock first source at 50%, adjust second to 40% -> third automatically becomes 10%
        preset.sources[0].isLocked = true
        preset.setWeight(for: preset.sources[1].id, to: 40)
        XCTAssertEqual(preset.sources[0].weightPercent, 50)
        XCTAssertEqual(preset.sources[1].weightPercent, 40)
        XCTAssertEqual(preset.sources[2].weightPercent, 10)
        XCTAssertEqual(preset.totalWeightPercent, 100)

        // Equal distribution respects locked 50% -> 25 / 25 for remaining two
        preset.distributeEqually()
        XCTAssertEqual(preset.sources[0].weightPercent, 50)
        XCTAssertEqual(preset.sources[1].weightPercent, 25)
        XCTAssertEqual(preset.sources[2].weightPercent, 25)

        // Overlap deduplication & unavailable source warning
        let shared = makeTrack(title: "Shared Classic", artist: "Miles", album: "KOB", rating: 100)
        let unique1 = makeTrack(title: "Solo 1", artist: "Bill", album: "Waltz", rating: 100)
        let unique2 = makeTrack(title: "Solo 2", artist: "John", album: "Love", rating: 80)

        let engine = AutoDJEngine()
        let mixResult = engine.generateWeightedMix(
            preset: preset,
            rules: AutoDJRules(minRating: 0, skipMarkedTracks: true, artistSeparation: 1, recentlyPlayedHours: 0),
            sourcePools: [
                preset.sources[0].id: ("Five-Star Favorites", true, [shared, unique1]),
                preset.sources[1].id: ("Recently Added", true, [shared, unique2]),
                preset.sources[2].id: ("Missing Playlist", false, [])
            ],
            count: 5,
            randomSeed: 7
        )
        let ids = mixResult.tracks.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "Weighted mixer must never emit duplicate tracks across overlapping pools")
        XCTAssertTrue(mixResult.warnings.contains { $0.contains("unavailable") })
        XCTAssertNotNil(mixResult.constraintNote)
    }

    // MARK: - Helpers

    private func makeTrack(
        title: String,
        artist: String,
        album: String,
        trackNumber: Int = 1,
        rating: Int = 80,
        skipped: Bool = false,
        lastPlayed: Date? = nil
    ) -> Track {
        var t = Track(filePath: "/music/\(album)/\(trackNumber)_\(title).flac", format: .flac)
        t.title = title
        t.artists = [artist]
        t.albumArtists = [artist]
        t.album = album
        t.trackNumber = trackNumber
        t.rating = rating
        t.isSkippedInAutomation = skipped
        t.lastPlayed = lastPlayed
        t.durationSeconds = 210
        return t
    }
}
