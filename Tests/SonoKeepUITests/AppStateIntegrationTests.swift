import AppKit
import SwiftUI
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepAudio
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

@MainActor
final class AppStateIntegrationTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepUITests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func writeMinimalWAV(to url: URL, title: String, artist: String, album: String, year: Int = 2020) throws {
        let sampleRate = 44_100
        let channels = 2
        let bitDepth = 16
        let frameCount = 4_410 // 0.1 s
        let blockAlign = channels * (bitDepth / 8)
        let dataSize = frameCount * blockAlign

        var wav = Data()
        func appendU32(_ v: UInt32) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 4)) }
        func appendU16(_ v: UInt16) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 2)) }

        wav.append(contentsOf: "RIFF".utf8)
        appendU32(UInt32(36 + dataSize))
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        appendU32(16)
        appendU16(1)
        appendU16(UInt16(channels))
        appendU32(UInt32(sampleRate))
        appendU32(UInt32(sampleRate * blockAlign))
        appendU16(UInt16(blockAlign))
        appendU16(UInt16(bitDepth))
        wav.append(contentsOf: "data".utf8)
        appendU32(UInt32(dataSize))
        wav.append(Data(count: dataSize))

        let track = Track(
            filePath: url.path,
            format: .wav,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            channels: channels,
            durationSeconds: 0.1,
            isLossless: true,
            title: title,
            artists: [artist],
            album: album,
            albumArtists: [artist],
            genres: ["Jazz"],
            trackNumber: 1,
            discNumber: 1,
            year: year
        )
        let tagged = try MetadataIO.serializeUpdatedFile(
            originalData: wav,
            fileExtension: "wav",
            track: track,
            artworks: []
        )
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try tagged.write(to: url, options: .atomic)
    }

    func testDemoLibraryGenerationAndEndToEndAppStateFlow() async throws {
        let state = AppState(appDataDirectory: tempDir, inMemory: true)
        await state.loadDemoLibrary()

        XCTAssertGreaterThanOrEqual(state.allTracks.count, 10)
        XCTAssertFalse(state.sources.isEmpty)
        XCTAssertFalse(state.manualPlaylists.isEmpty)
        XCTAssertFalse(state.smartPlaylists.isEmpty)

        // Verify CUE tracks exist (and share filePath without crashing deduplication)
        let cueTracks = state.allTracks.filter { $0.cueSheetPath != nil }
        XCTAssertEqual(cueTracks.count, 2)

        // Verify memoized projections work cleanly
        XCTAssertFalse(state.albums.isEmpty)
        XCTAssertFalse(state.classicalWorks.isEmpty)
        XCTAssertFalse(state.folderTree.isEmpty)

        // Verify global search resets destination when called from Shortcuts/AppleScript
        state.destination = .manualPlaylist(state.manualPlaylists[0].id)
        let hits = await state.handleSearch(query: "Beethoven")
        XCTAssertEqual(state.destination, .allTracks)
        XCTAssertFalse(hits.isEmpty)

        // Verify async off-main-thread health scan detects intentional demo issues
        state.runHealthScan()
        for _ in 0..<50 where state.isHealthScanning {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let report = try XCTUnwrap(state.latestHealthReport)
        XCTAssertFalse(report.issues.isEmpty)
        XCTAssertTrue(report.issues.contains { $0.kind == .missingAlbumArtist })
        XCTAssertTrue(report.issues.contains { $0.kind == .numberingGaps })

        // Verify Tag Workbench edit + snapshot + one-click restore roundtrip
        let target = try XCTUnwrap(state.allTracks.first(where: { $0.cueSheetPath == nil }))
        let originalTitle = target.title
        var edited = target
        edited.title = "Edited Integration Title"
        let committed = await state.commitTagEdits(updatedTracks: [edited], operationName: "Integration Test Edit")
        XCTAssertTrue(committed)
        XCTAssertEqual(state.tracksByID[target.id]?.title, "Edited Integration Title")

        let tx = try XCTUnwrap(state.tagTransactions.first)
        await state.restoreTagTransaction(tx)
        XCTAssertEqual(state.tracksByID[target.id]?.title, originalTitle)

        // Verify custom EQ preset & AutoEQ Headphone Profile persistence across AppState instances
        var customEQ = EQPreset(id: "custom-studio-test", name: "Studio Test", preampDb: -2.0, graphicGainsDb: [2, 1, 0, 0, -1, 0, 1, 2, 1, 0], isBuiltIn: false)
        customEQ.parametricBands = [EQBand(frequencyHz: 120, gainDb: 2.5, q: 1.4, filterType: .peaking)]
        state.saveEQPreset(customEQ)

        let customHP = HeadphoneProfile(id: "custom-hp-test", name: "Custom Monitor", manufacturer: "Test", preampDb: -3.0, bands: [EQBand(frequencyHz: 4000, gainDb: -2.0, q: 2.0)])
        state.saveCustomHeadphoneProfile(customHP)

        let reloaded = AppState(appDataDirectory: tempDir, inMemory: true)
        await reloaded.bootstrap()
        XCTAssertTrue(reloaded.eqPresets.contains { $0.id == "custom-studio-test" && $0.preampDb == -2.0 })
        XCTAssertTrue(reloaded.headphoneProfiles.contains { $0.id == "custom-hp-test" })

        // Verify AppleScript NSApplication KVC keys exist and do not throw
        let previousProvider = AppleScriptBridge.liveSnapshotProvider
        defer { AppleScriptBridge.liveSnapshotProvider = previousProvider }
        AppleScriptBridge.liveSnapshotProvider = nil
        AppleScriptBridge.updateCachedSnapshot(NowPlayingSnapshot(title: "Test Track", artist: "Test Artist", status: .paused))
        let app = NSApplication.shared
        let kvcState = app.value(forKey: "sonoKeepPlayerState") as? UInt32
        XCTAssertEqual(kvcState, AppleScriptBridge.PlayerStateCode.paused.rawValue)
        let kvcTrack = app.value(forKey: "sonoKeepCurrentTrack") as? SonoKeepScriptTrack
        XCTAssertEqual(kvcTrack?.title, "Test Track")
    }

    func testPlaybackProgressIsolationDoesNotTriggerAppStateObjectWillChange() {
        let state = AppState(appDataDirectory: tempDir, inMemory: true)
        var appStateInvalidations = 0
        let cancellable = state.objectWillChange.sink {
            appStateInvalidations += 1
        }
        defer { cancellable.cancel() }

        state.playbackProgress.currentTimeSeconds = 12.5
        state.playbackProgress.currentTimeSeconds = 13.0
        state.playbackProgress.durationSeconds = 240.0

        XCTAssertEqual(appStateInvalidations, 0, "Playback progress ticks must NEVER trigger global AppState re-renders")
        XCTAssertEqual(state.currentTimeSeconds, 13.0)
    }

    // MARK: - R2: Workspace Tabs & Secondary Browser Window Isolation

    func testWorkspaceTabsIsolationAndSecondaryBrowserState() async throws {
        let state = AppState(appDataDirectory: tempDir, inMemory: true)
        let t1 = Track(filePath: "/music/jazz1.flac", format: .flac, sampleRate: 96000, bitDepth: 24, isLossless: true, isHiRes: true, dynamicRangeDR: 14, title: "Blue Train", artists: ["John Coltrane"], album: "Blue Train", genres: ["Jazz"], year: 1957)
        let t2 = Track(filePath: "/music/rock1.mp3", format: .mp3, sampleRate: 44100, bitDepth: 16, isLossless: false, dynamicRangeDR: 6, title: "Static City", artists: ["Noise Act"], album: "City", genres: ["Rock"], year: 2005)
        try await state.database.upsertTracks([t1, t2])
        await state.reloadTracksFromDatabase()

        XCTAssertEqual(state.tabs.count, 1)
        let tab1ID = state.activeTabID

        // Cannot close the last remaining tab
        state.closeTab(id: tab1ID)
        XCTAssertEqual(state.tabs.count, 1)

        // Configure Tab 1
        state.destination = .allTracks
        state.searchQuery = "coltrane"
        state.focusFilter.onlyHiRes = true
        state.recomputeDisplayedTracks()
        XCTAssertEqual(state.displayedTracks.map(\.id), [t1.id])

        // Open Tab 2 with independent destination/search/focus
        state.openNewTab(destination: .albums, title: "Albums View")
        XCTAssertEqual(state.tabs.count, 2)
        let tab2ID = state.activeTabID
        XCTAssertNotEqual(tab1ID, tab2ID)
        XCTAssertEqual(state.destination, .albums)
        XCTAssertEqual(state.searchQuery, "")
        XCTAssertFalse(state.focusFilter.isActive)

        state.searchQuery = "Static"
        state.focusFilter.formats = [.mp3]
        state.recomputeDisplayedTracks()
        XCTAssertEqual(state.displayedTracks.map(\.id), [t2.id])

        // Switching back to Tab 1 restores Tab 1's isolated destination, searchQuery, and focusFilter
        state.selectTab(id: tab1ID)
        XCTAssertEqual(state.activeTabID, tab1ID)
        XCTAssertEqual(state.destination, .allTracks)
        XCTAssertEqual(state.searchQuery, "coltrane")
        XCTAssertTrue(state.focusFilter.onlyHiRes)
        XCTAssertEqual(state.displayedTracks.map(\.id), [t1.id])

        // Secondary browser window shares library/playback state but isolates browser UI state
        let secondary = state.makeSecondaryBrowserState()
        XCTAssertTrue(secondary.isSecondaryWindow)
        XCTAssertEqual(secondary.allTracks.count, 2)

        secondary.destination = .genres
        secondary.searchQuery = "Static"
        secondary.selectedTrackIDs = [t2.id]
        secondary.openNewTab(destination: .recentlyAdded)

        XCTAssertEqual(state.destination, .allTracks)
        XCTAssertEqual(state.searchQuery, "coltrane")
        XCTAssertTrue(state.selectedTrackIDs.isEmpty)
        XCTAssertEqual(state.tabs.count, 2)
        XCTAssertEqual(secondary.tabs.count, 2)

        // Shared playback / A-B loop state propagates from primary to secondary
        state.playbackProgress.currentTimeSeconds = 12.0
        state.setLoopPointA()
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(secondary.abLoop.pointASeconds, 12.0)

        // Closing active Tab 2 switches cleanly back to remaining Tab 1
        state.selectTab(id: tab2ID)
        state.closeTab(id: tab2ID)
        XCTAssertEqual(state.tabs.count, 1)
        XCTAssertEqual(state.activeTabID, tab1ID)
        XCTAssertEqual(state.searchQuery, "coltrane")
    }

    // MARK: - R2: Focus Filter + Smart Playlist Conversion

    func testFocusFilterAndSaveAsSmartPlaylist() async throws {
        let state = AppState(appDataDirectory: tempDir, inMemory: false)
        await state.bootstrap()

        let match = Track(
            filePath: "/music/focus/match.flac",
            format: .flac,
            sampleRate: 96000,
            bitDepth: 24,
            isLossless: true,
            isHiRes: true,
            dynamicRangeDR: 14,
            title: "Analog Horizon",
            artists: ["Quartet"],
            album: "Horizon",
            genres: ["Jazz"],
            year: 1974,
            rating: 100
        )
        let lowDR = Track(
            filePath: "/music/focus/lowdr.flac",
            format: .flac,
            sampleRate: 44100,
            bitDepth: 16,
            isLossless: true,
            dynamicRangeDR: 6,
            title: "Compressed Cut",
            artists: ["Quartet"],
            album: "Loud",
            genres: ["Jazz"],
            year: 1975,
            rating: 100
        )
        let lossy = Track(
            filePath: "/music/focus/lossy.mp3",
            format: .mp3,
            sampleRate: 44100,
            bitDepth: 16,
            isLossless: false,
            dynamicRangeDR: 12,
            title: "MP3 Cut",
            artists: ["Quartet"],
            album: "Radio",
            genres: ["Jazz"],
            year: 1978,
            rating: 100
        )
        let wrongDecade = Track(
            filePath: "/music/focus/1990s.flac",
            format: .flac,
            sampleRate: 44100,
            bitDepth: 16,
            isLossless: true,
            dynamicRangeDR: 13,
            title: "Nineties Cut",
            artists: ["Quartet"],
            album: "Modern",
            genres: ["Rock"],
            year: 1995,
            rating: 80
        )
        try await state.database.upsertTracks([match, lowDR, lossy, wrongDecade])
        await state.reloadTracksFromDatabase()

        state.focusFilter.minDR = 10
        state.focusFilter.onlyLossless = true
        state.focusFilter.formats = [.flac]
        state.focusFilter.minRatingStars = 4
        state.focusFilter.decades = [1970]
        state.focusFilter.genres = ["Jazz"]
        state.recomputeDisplayedTracks()

        XCTAssertTrue(state.focusFilter.isActive)
        XCTAssertEqual(state.displayedTracks.map(\.id), [match.id])

        // Convert Focus filter to persisted Smart Playlist
        await state.saveFocusAsSmartPlaylist(name: "Audiophile 70s Jazz DR10+")
        let createdSP = try XCTUnwrap(state.smartPlaylists.first { $0.name == "Audiophile 70s Jazz DR10+" })
        XCTAssertEqual(state.destination, .smartPlaylist(createdSP.id))
        XCTAssertEqual(state.displayedTracks.map(\.id), [match.id])

        // Clear Focus filter and verify Smart Playlist still persists & evaluates identically across reload
        state.clearFocusFilter()
        XCTAssertFalse(state.focusFilter.isActive)

        let reloaded = AppState(appDataDirectory: tempDir, inMemory: false)
        await reloaded.bootstrap()
        let reloadedSP = try XCTUnwrap(reloaded.smartPlaylists.first { $0.name == "Audiophile 70s Jazz DR10+" })
        reloaded.destination = .smartPlaylist(reloadedSP.id)
        reloaded.recomputeDisplayedTracks()
        XCTAssertEqual(reloaded.displayedTracks.map(\.id), [match.id])
    }

    // MARK: - R2: Inbox Filtering, Promote & Undo (Including DR14 Preservation in .canWriteTags Mode)

    func testInboxFilteringPromoteAndUndoPreservingDR14InCanWriteMode() async throws {
        let inboxDir = tempDir.appendingPathComponent("InboxFolder", isDirectory: true)
        let mainDir = tempDir.appendingPathComponent("MainLibraryFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: inboxDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mainDir, withIntermediateDirectories: true)

        let inboxFileURL = inboxDir.appendingPathComponent("01 Staged Track.wav")
        let mainFileURL = mainDir.appendingPathComponent("01 Existing Track.wav")
        try writeMinimalWAV(to: inboxFileURL, title: "Staged Melody", artist: "Inbox Artist", album: "Staging LP", year: 2022)
        try writeMinimalWAV(to: mainFileURL, title: "Existing Melody", artist: "Main Artist", album: "Main LP", year: 2021)

        let state = AppState(appDataDirectory: tempDir, inMemory: false)
        await state.bootstrap()

        await state.addSource(url: inboxDir, name: "Downloads Inbox", mode: .nonDestructive, isInbox: true)
        await state.addSource(url: mainDir, name: "Main Library", mode: .nonDestructive, isInbox: false)

        let inboxSource = try XCTUnwrap(state.sources.first { $0.isInbox })
        let mainSource = try XCTUnwrap(state.sources.first { !$0.isInbox })

        XCTAssertEqual(state.inboxTracksCount, 1)
        state.destination = .inbox
        state.recomputeDisplayedTracks()
        XCTAssertEqual(state.displayedTracks.count, 1)
        var stagedTrack = try XCTUnwrap(state.displayedTracks.first)
        XCTAssertEqual(stagedTrack.sourceID, inboxSource.id)

        // Attach DR14 & PLR metadata in library-only mode first so DB holds DR14/PLR
        state.preferences.tagWritePolicy = .neverModifyFiles
        stagedTrack.dynamicRangeDR = 14
        stagedTrack.peakToLoudnessRatio = 15.85
        let drSaved = await state.commitTagEdits(updatedTracks: [stagedTrack], operationName: "Save DR14")
        XCTAssertTrue(drSaved)

        // Enable .canWriteTags before promote + undo to exercise on-disk restoreTagTransaction DR14/PLR preservation
        state.preferences.tagWritePolicy = .canWriteTags
        state.preferences.hasCompletedOnboarding = true
        try await state.database.savePreferences(state.preferences)

        let stagedWithDR = try XCTUnwrap(state.tracksByID[stagedTrack.id])
        XCTAssertEqual(stagedWithDR.dynamicRangeDR, 14)
        XCTAssertEqual(stagedWithDR.peakToLoudnessRatio ?? 0, 15.85, accuracy: 0.001)

        // Promote staged track from Inbox to Main Library
        let promoted = await state.promoteInboxTracks([stagedWithDR], to: mainSource)
        XCTAssertTrue(promoted)
        XCTAssertEqual(state.inboxTracksCount, 0)
        state.destination = .inbox
        state.recomputeDisplayedTracks()
        XCTAssertTrue(state.displayedTracks.isEmpty)

        let movedTrack = try XCTUnwrap(state.tracksByID[stagedTrack.id])
        XCTAssertEqual(movedTrack.sourceID, mainSource.id)
        XCTAssertTrue(movedTrack.filePath.hasPrefix(mainDir.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: movedTrack.filePath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: inboxFileURL.path))
        XCTAssertEqual(movedTrack.dynamicRangeDR, 14)
        XCTAssertEqual(movedTrack.peakToLoudnessRatio ?? 0, 15.85, accuracy: 0.001)

        // Undo promotion via restoreTagTransaction in .canWriteTags mode -> moves file back to inbox and preserves DR14/PLR
        let promoteTx = try XCTUnwrap(state.tagTransactions.first { $0.operationName.contains("Promote") })
        await state.restoreTagTransaction(promoteTx)

        XCTAssertEqual(state.inboxTracksCount, 1)
        let restoredInboxTrack = try XCTUnwrap(state.tracksByID[stagedTrack.id])
        XCTAssertEqual(restoredInboxTrack.sourceID, inboxSource.id)
        XCTAssertEqual(restoredInboxTrack.filePath, inboxFileURL.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: inboxFileURL.path))
        XCTAssertEqual(restoredInboxTrack.dynamicRangeDR, 14)
        XCTAssertEqual(restoredInboxTrack.peakToLoudnessRatio ?? 0, 15.85, accuracy: 0.001)

        // Also verify commitTagEdits + restoreTagTransaction in .canWriteTags mode preserves DB-only DR14 & PLR
        var editedInCanWrite = restoredInboxTrack
        editedInCanWrite.title = "Renamed In CanWrite Mode"
        let canWriteEditOK = await state.commitTagEdits(updatedTracks: [editedInCanWrite], operationName: "Rename In Inbox CanWrite")
        XCTAssertTrue(canWriteEditOK)
        let canWriteTx = try XCTUnwrap(state.tagTransactions.first { $0.operationName == "Rename In Inbox CanWrite" })
        await state.restoreTagTransaction(canWriteTx)
        let afterCanWriteUndo = try XCTUnwrap(state.tracksByID[stagedTrack.id])
        XCTAssertEqual(afterCanWriteUndo.title, "Staged Melody")
        XCTAssertEqual(afterCanWriteUndo.dynamicRangeDR, 14)
        XCTAssertEqual(afterCanWriteUndo.peakToLoudnessRatio ?? 0, 15.85, accuracy: 0.001)
    }

    // MARK: - R2: Tag Action Groups (Preview, Commit, Undo, CRUD)

    func testTagActionGroupsCRUDPreviewCommitAndUndo() async throws {
        let state = AppState(appDataDirectory: tempDir, inMemory: true)
        let track = Track(
            filePath: "/music/vinyl_rip.flac",
            format: .flac,
            isLossless: true,
            title: "  midnight   train [Vinyl] ",
            artists: ["  miles   davis "],
            album: "  kind of   blue ",
            comment: "Exact Audio Copy v1.3 | https://example.com | Mastered in Berlin"
        )
        try await state.database.upsertTrack(track)
        await state.reloadTracksFromDatabase()

        let group = TagActionGroup(
            name: "Clean Rip Pipeline",
            description: "Trim whitespace, strip [Vinyl], clean junk comments",
            steps: [
                TagActionStep(kind: .trimAndNormalize, fields: [.title, .artist, .album]),
                TagActionStep(kind: .regexReplace, fields: [.title], parameterA: "\\s*\\[Vinyl\\]", parameterB: ""),
                TagActionStep(kind: .cleanJunkComments)
            ],
            isBuiltIn: false
        )
        await state.upsertTagActionGroup(group)
        XCTAssertTrue(state.tagActionGroups.contains { $0.id == group.id && $0.name == "Clean Rip Pipeline" })

        let (updatedTracks, preview) = try state.previewTagActionGroup(group, on: [track])
        XCTAssertEqual(preview.affectedTrackCount, 1)
        XCTAssertFalse(preview.entries.isEmpty)
        XCTAssertEqual(updatedTracks.first?.title, "midnight train")
        XCTAssertEqual(updatedTracks.first?.artists, ["miles davis"])
        XCTAssertEqual(updatedTracks.first?.album, "kind of blue")
        XCTAssertEqual(updatedTracks.first?.comment, "Mastered in Berlin")

        let committed = await state.commitTagEdits(updatedTracks: updatedTracks, operationName: group.name)
        XCTAssertTrue(committed)
        XCTAssertEqual(state.tracksByID[track.id]?.title, "midnight train")
        XCTAssertEqual(state.tracksByID[track.id]?.comment, "Mastered in Berlin")

        let tx = try XCTUnwrap(state.tagTransactions.first { $0.operationName == group.name })
        await state.restoreTagTransaction(tx)
        XCTAssertEqual(state.tracksByID[track.id]?.title, "  midnight   train [Vinyl] ")
        XCTAssertEqual(state.tracksByID[track.id]?.comment, track.comment)

        await state.deleteTagActionGroup(id: group.id)
        XCTAssertFalse(state.tagActionGroups.contains { $0.id == group.id })
    }

    // MARK: - R2: DR14 / PLR Persistence Round-Trip

    func testDR14AndPLRPersistenceRoundTrip() async throws {
        let state = AppState(appDataDirectory: tempDir, inMemory: false)
        await state.bootstrap()

        let track = Track(
            filePath: "/music/dr_test.flac",
            format: .flac,
            sampleRate: 96000,
            bitDepth: 24,
            isLossless: true,
            title: "Dynamic Suite",
            artists: ["Acoustic Ensemble"],
            album: "Reference",
            genres: ["Classical"]
        )
        try await state.database.upsertTrack(track)
        await state.reloadTracksFromDatabase()

        var updated = try XCTUnwrap(state.tracksByID[track.id])
        updated.dynamicRangeDR = 15
        updated.peakToLoudnessRatio = 16.4
        updated.replayGainTrackDb = -4.5
        updated.replayGainTrackPeak = 0.88

        let ok = await state.commitTagEdits(updatedTracks: [updated], operationName: "Analyze Loudness & DR")
        XCTAssertTrue(ok)

        let reloaded = AppState(appDataDirectory: tempDir, inMemory: false)
        await reloaded.bootstrap()
        let persisted = try XCTUnwrap(reloaded.tracksByID[track.id])
        XCTAssertEqual(persisted.dynamicRangeDR, 15)
        XCTAssertEqual(persisted.peakToLoudnessRatio ?? 0, 16.4, accuracy: 0.001)
        XCTAssertEqual(persisted.replayGainTrackDb ?? 0, -4.5, accuracy: 0.001)
    }

    // MARK: - R2: A-B Loop State & Bounds Invariants

    func testABLoopSetClearAndBoundsInvariants() async throws {
        let state = AppState(appDataDirectory: tempDir, inMemory: true)

        // AppState actions delegate to playbackEngine (mirrored via RunLoop.main Combine sink)
        state.playbackProgress.currentTimeSeconds = 10.0
        state.setLoopPointA()
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(state.abLoop.pointASeconds, 10.0)
        XCTAssertNil(state.abLoop.pointBSeconds)
        XCTAssertFalse(state.abLoop.isActive)

        state.playbackProgress.currentTimeSeconds = 25.0
        state.setLoopPointB()
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(state.abLoop.pointASeconds, 10.0)
        XCTAssertEqual(state.abLoop.pointBSeconds, 25.0)
        XCTAssertTrue(state.abLoop.isActive)

        // Engine enforces non-negative clamping and swaps A/B automatically if B < A or A > B
        state.playbackEngine.setLoopPointB(5.0)
        XCTAssertEqual(state.playbackEngine.abLoop.pointASeconds, 5.0)
        XCTAssertEqual(state.playbackEngine.abLoop.pointBSeconds, 10.0)
        XCTAssertTrue(state.playbackEngine.abLoop.isActive)

        state.playbackEngine.setLoopPointA(40.0)
        XCTAssertEqual(state.playbackEngine.abLoop.pointASeconds, 10.0)
        XCTAssertEqual(state.playbackEngine.abLoop.pointBSeconds, 40.0)

        state.playbackEngine.setLoopPointA(-3.0)
        XCTAssertEqual(state.playbackEngine.abLoop.pointASeconds, 0.0)

        // Minimum span invariant (> 0.1s) for isActive
        state.playbackEngine.clearABLoop()
        state.playbackEngine.setLoopPointA(12.0)
        state.playbackEngine.setLoopPointB(12.05)
        XCTAssertFalse(state.playbackEngine.abLoop.isActive)

        state.clearABLoop()
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertNil(state.abLoop.pointASeconds)
        XCTAssertNil(state.abLoop.pointBSeconds)
        XCTAssertFalse(state.abLoop.isActive)
    }

    // MARK: - R3: Rating, Love Toggle, Group By Persistence & Reveal Current Track

    func testR3RatingLoveGroupByAndRevealCurrentTrackNotification() async throws {
        let state = AppState(appDataDirectory: tempDir, inMemory: false)
        await state.bootstrap()

        let t1 = Track(filePath: "/music/r3_1.flac", format: .flac, isLossless: true, title: "First Song", artists: ["Artist A"], album: "Album X", genres: ["Jazz"])
        let t2 = Track(filePath: "/music/r3_2.flac", format: .flac, isLossless: true, title: "Second Song", artists: ["Artist B"], album: "Album Y", genres: ["Rock"])
        try await state.database.upsertTracks([t1, t2])
        await state.reloadTracksFromDatabase()

        // Rating 0-5 stars (0..100 scale) + clamping
        for stars in 0...5 {
            await state.setTrackRating(trackID: t1.id, rating: stars * 20)
            XCTAssertEqual(state.tracksByID[t1.id]?.rating, stars * 20)
        }
        await state.setTrackRating(trackID: t1.id, rating: 150)
        XCTAssertEqual(state.tracksByID[t1.id]?.rating, 100)
        await state.setTrackRating(trackID: t1.id, rating: -20)
        XCTAssertEqual(state.tracksByID[t1.id]?.rating, 0)
        await state.setTrackRating(trackID: t1.id, rating: 80)

        // Love toggle
        await state.setTrackLoved(trackID: t1.id, isLoved: true)
        XCTAssertEqual(state.tracksByID[t1.id]?.isLoved, true)
        await state.setTrackLoved(trackID: t1.id, isLoved: false)
        XCTAssertEqual(state.tracksByID[t1.id]?.isLoved, false)
        await state.setTrackLoved(trackID: t1.id, isLoved: true)

        // Group By layout persistence
        state.setGroupByField("composer")
        XCTAssertEqual(state.activeLayout.groupByField, "composer")
        // Allow async layout persistence task to flush before reload
        try await Task.sleep(nanoseconds: 150_000_000)

        let reloaded = AppState(appDataDirectory: tempDir, inMemory: false)
        await reloaded.bootstrap()
        XCTAssertEqual(reloaded.tracksByID[t1.id]?.rating, 80)
        XCTAssertEqual(reloaded.tracksByID[t1.id]?.isLoved, true)
        XCTAssertEqual(reloaded.activeLayout.groupByField, "composer")

        // Reveal Current Playing Track notification contract with MainWindowView hosted
        reloaded.currentTrack = reloaded.tracksByID[t1.id]
        reloaded.destination = .libraryHealth
        reloaded.searchQuery = "NonExistentFilterQuery"
        reloaded.focusFilter.onlyUnplayed = false
        reloaded.focusFilter.minDR = 18
        reloaded.selectedTrackIDs = [t2.id]

        let hostingView = NSHostingView(rootView: MainWindowView().environmentObject(reloaded))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        hostingView.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 80_000_000)

        NotificationCenter.default.post(
            name: Notification.Name("audio.sonokeep.revealCurrentTrack"),
            object: t1.id
        )
        for _ in 0..<20 {
            if reloaded.destination == .allTracks && reloaded.selectedTrackIDs == [t1.id] {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        XCTAssertEqual(reloaded.destination, .allTracks)
        XCTAssertEqual(reloaded.searchQuery, "")
        XCTAssertFalse(reloaded.focusFilter.isActive)
        XCTAssertEqual(reloaded.selectedTrackIDs, [t1.id])
        window.contentView = nil
        window.orderOut(nil)
    }

    // MARK: - R4: Launch Overrides & Non-Destructive Scan Contract

    func testLaunchOverridesParsingAndNonDestructiveScanContract() async throws {
        // 1. CLI argument & environment parsing
        let parsedEnv = LaunchOverrides.parse(
            arguments: ["MusicBee"],
            environment: [
                "MUSICBEE_DATA_DIR": "/tmp/mb-env-data",
                "MUSICBEE_DEMO_LIBRARY": "1",
                "MUSICBEE_SUPPRESS_ONBOARDING": "1"
            ]
        )
        XCTAssertEqual(parsedEnv.dataDirectory?.path, "/tmp/mb-env-data")
        XCTAssertTrue(parsedEnv.loadDemoLibrary)
        XCTAssertTrue(parsedEnv.suppressOnboarding)
        XCTAssertNil(parsedEnv.scanFolderPath)

        // --scan-folder must suppress onboarding AND suppress demo library loading even if demo flag is set
        let parsedScan = LaunchOverrides.parse(
            arguments: ["MusicBee", "--data-dir", "/tmp/mb-cli-data", "--demo-library", "--scan-folder=/tmp/mb-scan"],
            environment: [:]
        )
        XCTAssertEqual(parsedScan.dataDirectory?.path, "/tmp/mb-cli-data")
        XCTAssertEqual(parsedScan.scanFolderPath, "/tmp/mb-scan")
        XCTAssertFalse(parsedScan.loadDemoLibrary)
        XCTAssertTrue(parsedScan.suppressOnboarding)

        // 2. Synchronous onboarding suppression on empty DB
        let suppressDir = tempDir.appendingPathComponent("SuppressOnboarding", isDirectory: true)
        let suppressedState = AppState(
            appDataDirectory: suppressDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        XCTAssertTrue(suppressedState.suppressOnboarding)
        await suppressedState.bootstrap()
        XCTAssertNotEqual(suppressedState.activeSheet, .onboarding)
        XCTAssertTrue(suppressedState.allTracks.isEmpty)

        // 3. --scan-folder non-destructive mode contract (never loads demo library)
        let scanDataDir = tempDir.appendingPathComponent("ScanDataDir", isDirectory: true)
        let scanFolder = tempDir.appendingPathComponent("RealUserFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: scanFolder, withIntermediateDirectories: true)
        let wavURL = scanFolder.appendingPathComponent("01 Sample.wav")
        try writeMinimalWAV(to: wavURL, title: "Field Recording", artist: "Archivist", album: "Tape 1", year: 1999)

        let scanState = AppState(
            appDataDirectory: scanDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(scanFolderPath: scanFolder.path)
        )
        // Synchronous before bootstrap completes
        XCTAssertTrue(scanState.suppressOnboarding)
        XCTAssertFalse(scanState.launchOverrides.loadDemoLibrary)

        await scanState.bootstrap()
        XCTAssertNotEqual(scanState.activeSheet, .onboarding)
        XCTAssertEqual(scanState.preferences.tagWritePolicy, .neverModifyFiles)
        XCTAssertEqual(scanState.sources.count, 1)
        XCTAssertEqual(scanState.sources.first?.managementMode, .nonDestructive)
        XCTAssertFalse(scanState.sources.contains { $0.name == "Demo Library" })
        XCTAssertEqual(scanState.allTracks.count, 1)
        XCTAssertEqual(scanState.allTracks.first?.title, "Field Recording")
    }

    // MARK: - Gate 2 Regression Tests

    func testCrossWindowRevealNotificationScoping() async throws {
        let primary = AppState(appDataDirectory: tempDir, inMemory: true)
        let t1 = Track(filePath: "/music/scope1.flac", format: .flac, isLossless: true, title: "Primary Track", artists: ["Artist 1"], album: "Album 1")
        let t2 = Track(filePath: "/music/scope2.flac", format: .flac, isLossless: true, title: "Secondary Track", artists: ["Artist 2"], album: "Album 2")
        try await primary.database.upsertTracks([t1, t2])
        await primary.reloadTracksFromDatabase()

        primary.currentTrack = primary.tracksByID[t1.id]
        primary.destination = .libraryHealth
        primary.searchQuery = "FilterHidingPrimaryTrack"
        primary.selectedTrackIDs = [t2.id]

        let secondary = primary.makeSecondaryBrowserState()
        secondary.destination = .albums
        secondary.searchQuery = "KeepSecondaryQuery"
        secondary.selectedTrackIDs = [t2.id]

        let primaryHost = NSHostingView(rootView: MainWindowView().environmentObject(primary))
        let primaryWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 680), styleMask: [.titled], backing: .buffered, defer: false)
        primaryWindow.isReleasedWhenClosed = false
        primaryWindow.contentView = primaryHost
        primaryHost.layoutSubtreeIfNeeded()

        let secondaryHost = NSHostingView(rootView: MainWindowView().environmentObject(secondary))
        let secondaryWindow = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 1060, height: 680), styleMask: [.titled], backing: .buffered, defer: false)
        secondaryWindow.isReleasedWhenClosed = false
        secondaryWindow.contentView = secondaryHost
        secondaryHost.layoutSubtreeIfNeeded()

        defer {
            primaryWindow.contentView = nil
            primaryWindow.orderOut(nil)
            secondaryWindow.contentView = nil
            secondaryWindow.orderOut(nil)
        }

        try await Task.sleep(nanoseconds: 80_000_000)

        NotificationCenter.default.post(
            name: Notification.Name("audio.sonokeep.revealCurrentTrack"),
            object: t1.id,
            userInfo: [
                "trackID": t1.id,
                "stateID": ObjectIdentifier(primary)
            ]
        )

        for _ in 0..<25 {
            if primary.destination == .allTracks && primary.selectedTrackIDs == [t1.id] && primary.searchQuery.isEmpty {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        XCTAssertEqual(primary.destination, .allTracks)
        XCTAssertEqual(primary.searchQuery, "")
        XCTAssertEqual(primary.selectedTrackIDs, [t1.id])

        // Secondary window must stay completely isolated
        XCTAssertEqual(secondary.destination, .albums)
        XCTAssertEqual(secondary.searchQuery, "KeepSecondaryQuery")
        XCTAssertEqual(secondary.selectedTrackIDs, [t2.id])
    }

    func testCustomTabTitlePreservedWhenSettingSearchQuery() {
        let state = AppState(appDataDirectory: tempDir, inMemory: true)
        state.openNewTab(destination: .allTracks, title: "Custom Album")
        XCTAssertEqual(state.tabs.last?.title, "Custom Album")

        state.searchQuery = "album:\"Custom Album\""
        state.focusFilter.onlyLossless = true
        XCTAssertEqual(state.tabs.last?.title, "Custom Album")

        // Navigating to a different destination resets custom title to the new destination title
        state.destination = .albums
        XCTAssertEqual(state.tabs.last?.title, "Albums")
    }

    func testSecondaryWindowLibraryDataRevisionCoalescing() async throws {
        let primary = AppState(appDataDirectory: tempDir, inMemory: true)
        await primary.bootstrap()

        let t1 = Track(filePath: "/music/rev1.flac", format: .flac, isLossless: true, title: "Rev Track 1", artists: ["Artist A"], album: "Album A")
        let t2 = Track(filePath: "/music/rev2.flac", format: .flac, isLossless: true, title: "Rev Track 2", artists: ["Artist B"], album: "Album B")
        try await primary.database.upsertTracks([t1, t2])
        await primary.reloadTracksFromDatabase()

        let secondary = primary.makeSecondaryBrowserState()
        let rev0 = secondary.displayedTracksRevision
        let primaryLibRev0 = primary.libraryDataRevision

        await primary.reloadTracksFromDatabase()
        XCTAssertEqual(primary.libraryDataRevision, primaryLibRev0 + 1)
        XCTAssertEqual(secondary.libraryDataRevision, primary.libraryDataRevision)
        XCTAssertEqual(secondary.displayedTracksRevision, rev0 + 1, "reloadTracksFromDatabase() must coalesce secondary recompute to 1 pass")

        await primary.setTrackRating(trackID: t1.id, rating: 80)
        XCTAssertEqual(primary.libraryDataRevision, primaryLibRev0 + 2)
        XCTAssertEqual(secondary.libraryDataRevision, primary.libraryDataRevision)
        XCTAssertEqual(secondary.displayedTracksRevision, rev0 + 2, "setTrackRating() must coalesce secondary recompute to 1 pass")
        XCTAssertEqual(secondary.tracksByID[t1.id]?.rating, 80)
    }

    func testFocusFilterMatchesParityWithSmartPlaylist() {
        let flacFlagFalse = Track(
            filePath: "/music/parity_flac.flac",
            format: .flac,
            isLossless: false,
            artworkHash: "sha256-art-present",
            hasFrontCover: false,
            title: "FLAC Without Bool Or FrontFlag",
            artists: ["Parity Artist"],
            album: "Parity Album"
        )
        let mp3NoArt = Track(
            filePath: "/music/parity_mp3.mp3",
            format: .mp3,
            isLossless: false,
            artworkHash: nil,
            hasFrontCover: false,
            title: "MP3 Without Artwork",
            artists: ["Parity Artist"],
            album: "Parity Album"
        )
        let corpus = [flacFlagFalse, mp3NoArt]
        let evaluator = SmartPlaylistEvaluator()

        var losslessFocus = FocusFilterState()
        losslessFocus.onlyLossless = true
        let losslessFocusIDs = corpus.filter { losslessFocus.matches($0) }.map(\.id)
        let losslessSmartIDs = evaluator.evaluate(losslessFocus.toSmartPlaylist(name: "Lossless"), tracks: corpus).map(\.id)
        XCTAssertEqual(losslessFocusIDs, [flacFlagFalse.id])
        XCTAssertEqual(losslessFocusIDs, losslessSmartIDs)

        var missingArtFocus = FocusFilterState()
        missingArtFocus.missingArtworkOnly = true
        let missingArtFocusIDs = corpus.filter { missingArtFocus.matches($0) }.map(\.id)
        let missingArtSmartIDs = evaluator.evaluate(missingArtFocus.toSmartPlaylist(name: "Missing Art"), tracks: corpus).map(\.id)
        XCTAssertEqual(missingArtFocusIDs, [mp3NoArt.id])
        XCTAssertEqual(missingArtFocusIDs, missingArtSmartIDs)
    }

    // MARK: - P0 & P1 Polish Regression Tests

    func testReadOnlyPolicyBlocksInboxPromoteAndManagedAutoMove() async throws {
        let inboxDir = tempDir.appendingPathComponent("ROInbox", isDirectory: true)
        let mainDir = tempDir.appendingPathComponent("ROMain", isDirectory: true)
        try FileManager.default.createDirectory(at: inboxDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mainDir, withIntermediateDirectories: true)

        let wavURL = inboxDir.appendingPathComponent("01 Protected.wav")
        try writeMinimalWAV(to: wavURL, title: "Protected Cut", artist: "Artist", album: "Album", year: 2024)

        let state = AppState(appDataDirectory: tempDir, inMemory: true)
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = .neverModifyFiles

        await state.addSource(url: inboxDir, name: "Inbox", mode: .managed, isInbox: true)
        await state.addSource(url: mainDir, name: "Main", mode: .nonDestructive, isInbox: false)

        // Managed scan in Read-Only mode must not move the file on disk
        XCTAssertTrue(FileManager.default.fileExists(atPath: wavURL.path))

        let mainSource = try XCTUnwrap(state.sources.first(where: { !$0.isInbox }))
        let track = try XCTUnwrap(state.allTracks.first)
        let promoted = await state.promoteInboxTracks([track], to: mainSource)
        XCTAssertFalse(promoted, "Inbox promote must be blocked in Read-Only mode")
        XCTAssertTrue(FileManager.default.fileExists(atPath: wavURL.path))
    }

    func testRescanSkipsUnchangedFilesPreservingReadOnlyEditsAndWaveforms() async throws {
        let folder = tempDir.appendingPathComponent("UnchangedScan", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let wavURL = folder.appendingPathComponent("01 Original.wav")
        try writeMinimalWAV(to: wavURL, title: "Original Title", artist: "Original Artist", album: "Original Album", year: 2020)

        let state = AppState(appDataDirectory: tempDir, inMemory: true)
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = .neverModifyFiles

        await state.addSource(url: folder, name: "Archive", mode: .nonDestructive)
        var track = try XCTUnwrap(state.allTracks.first)
        XCTAssertEqual(track.title, "Original Title")

        // Apply Read-Only library edits + DR14 + waveform
        track.title = "Custom Read-Only Title"
        track.dynamicRangeDR = 13
        let ok = await state.commitTagEdits(updatedTracks: [track], operationName: "Read-Only Title Edit")
        XCTAssertTrue(ok)
        let wfData = Data([0, 0, 0x80, 0x3F]) // 1.0f
        try await state.database.updateWaveform(trackID: track.id, peaks: wfData)
        await state.reloadTracksFromDatabase()

        // Rescan source without changing file on disk
        let source = try XCTUnwrap(state.sources.first)
        await state.scanSource(source)

        let afterRescan = try XCTUnwrap(state.tracksByID[track.id])
        XCTAssertEqual(afterRescan.title, "Custom Read-Only Title")
        XCTAssertEqual(afterRescan.dynamicRangeDR, 13)
        let savedWaveform = try await state.database.fetchWaveform(trackID: track.id)
        XCTAssertEqual(savedWaveform.count, 1)
    }

    func testManualPlaylistReorderColumnBrowserPerTabIsolationAndSelectionPruning() async throws {
        let state = AppState(appDataDirectory: tempDir, inMemory: true)
        await state.ensureBootstrapped()

        let t1 = Track(filePath: "/music/p1.flac", format: .flac, isLossless: true, title: "Alpha", artists: ["Jazz Cat"], album: "Blue", genres: ["Jazz"])
        let t2 = Track(filePath: "/music/p2.flac", format: .flac, isLossless: true, title: "Beta", artists: ["Rock Star"], album: "Red", genres: ["Rock"])
        let t3 = Track(filePath: "/music/p3.flac", format: .flac, isLossless: true, title: "Gamma", artists: ["Jazz Cat"], album: "Green", genres: ["Jazz"])
        try await state.database.upsertTracks([t1, t2, t3])
        await state.reloadTracksFromDatabase()

        // Manual playlist reorder
        await state.createManualPlaylist(name: "Orderable", trackIDs: [t1.id, t2.id, t3.id])
        let playlist = try XCTUnwrap(state.manualPlaylists.first(where: { $0.name == "Orderable" }))
        await state.reorderManualPlaylistTracks(playlistID: playlist.id, orderedTrackIDs: [t3.id, t1.id, t2.id])
        let reordered = try XCTUnwrap(state.manualPlaylists.first(where: { $0.id == playlist.id }))
        XCTAssertEqual(reordered.trackIDs, [t3.id, t1.id, t2.id])

        // Selection pruning when filter hides a selected track
        state.destination = .allTracks
        state.selectedTrackIDs = [t1.id, t2.id]
        state.columnBrowserSelections = [.genre: ["Jazz"]]
        state.recomputeDisplayedTracks()
        XCTAssertEqual(state.selectedTrackIDs, [t1.id], "Hidden track IDs must be pruned from selection")

        // New tab starts with clean columnBrowserSelections; switching back restores Tab 1's selections
        let tab1ID = state.activeTabID
        state.openNewTab(destination: .allTracks, title: "Clean Tab")
        XCTAssertTrue(state.columnBrowserSelections.isEmpty)
        state.selectTab(id: tab1ID)
        XCTAssertEqual(state.columnBrowserSelections, [.genre: ["Jazz"]])

        // Switching sidebar destination clears columnBrowserSelections
        state.destination = .recentlyAdded
        XCTAssertTrue(state.columnBrowserSelections.isEmpty)
    }

    func testInMemoryDatabaseSkipsBackupCreation() async throws {
        let state = AppState(appDataDirectory: tempDir, inMemory: true)
        XCTAssertTrue(state.isUsingInMemoryDatabase)
        await state.createDatabaseBackup(silent: true)
        let backupsDir = tempDir.appendingPathComponent("Backups", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: backupsDir.path)) ?? []
        XCTAssertTrue(files.isEmpty, "In-memory database must never write backup files")
    }

    func testIncrementalUpsertAndDeletePatching() async throws {
        let state = AppState(appDataDirectory: tempDir, inMemory: true)
        await state.ensureBootstrapped()

        let t1 = Track(filePath: "/music/inc1.flac", format: .flac, isLossless: true, title: "One", artists: ["Band"], album: "Set")
        let t2 = Track(filePath: "/music/inc2.flac", format: .flac, isLossless: true, title: "Two", artists: ["Band"], album: "Set")
        let rev0 = state.libraryDataRevision

        state.applyUpsertedTracks([t1, t2])
        XCTAssertEqual(state.allTracks.count, 2)
        XCTAssertEqual(state.tracksByID[t1.id]?.title, "One")
        XCTAssertGreaterThan(state.libraryDataRevision, rev0)

        var renamed = t1
        renamed.title = "One Patched"
        state.applyUpsertedTracks([renamed])
        XCTAssertEqual(state.allTracks.count, 2)
        XCTAssertEqual(state.tracksByID[t1.id]?.title, "One Patched")

        state.applyDeletedTrackIDs([t2.id])
        XCTAssertEqual(state.allTracks.map(\.id), [t1.id])
        XCTAssertNil(state.tracksByID[t2.id])
    }

    func testManualPlaylistSortPreservesOrderOnTrackNumberAndSortsOnOtherColumns() async throws {
        let state = AppState(appDataDirectory: tempDir, inMemory: true)
        await state.ensureBootstrapped()

        let tZ = Track(filePath: "/music/z.flac", format: .flac, isLossless: true, title: "Zebra", artists: ["Artist"], album: "Album")
        let tA = Track(filePath: "/music/a.flac", format: .flac, isLossless: true, title: "Apple", artists: ["Artist"], album: "Album")
        let tM = Track(filePath: "/music/m.flac", format: .flac, isLossless: true, title: "Mango", artists: ["Artist"], album: "Album")
        try await state.database.upsertTracks([tZ, tA, tM])
        await state.reloadTracksFromDatabase()

        await state.createManualPlaylist(name: "Custom Order", trackIDs: [tZ.id, tM.id, tA.id])
        let playlist = try XCTUnwrap(state.manualPlaylists.first(where: { $0.name == "Custom Order" }))

        state.destination = .manualPlaylist(playlist.id)
        XCTAssertEqual(state.sortSpec.field, "trackNumber")
        XCTAssertEqual(state.displayedTracks.map(\.id), [tZ.id, tM.id, tA.id])

        state.sortSpec = TrackSortSpec(field: "title", ascending: true)
        XCTAssertEqual(state.displayedTracks.map(\.id), [tA.id, tM.id, tZ.id])

        state.sortSpec = TrackSortSpec(field: "trackNumber", ascending: true)
        XCTAssertEqual(state.displayedTracks.map(\.id), [tZ.id, tM.id, tA.id])
    }

    func testPolicyAwareUndoAllowsDBOnlyRestoreAndBlocksDiskRestoreInLibraryOnlyMode() async throws {
        let folder = tempDir.appendingPathComponent("PolicyUndo", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let wavURL = folder.appendingPathComponent("01 Policy.wav")
        try writeMinimalWAV(to: wavURL, title: "Original Disk Title", artist: "Artist", album: "Album", year: 2022)

        let state = AppState(appDataDirectory: tempDir, inMemory: true)
        await state.ensureBootstrapped()
        await state.addSource(url: folder, name: "PolicySource", mode: .nonDestructive)
        let initial = try XCTUnwrap(state.allTracks.first)

        // 1. Library Only edit (modifiedFilesOnDisk == false) can be restored in Library Only mode
        state.preferences.tagWritePolicy = .neverModifyFiles
        var dbEdit = initial
        dbEdit.title = "DB Only Title"
        let dbOK = await state.commitTagEdits(updatedTracks: [dbEdit], operationName: "DB Only Edit")
        XCTAssertTrue(dbOK)
        let dbTx = try XCTUnwrap(state.tagTransactions.first)
        XCTAssertFalse(dbTx.modifiedFilesOnDisk)
        XCTAssertEqual(dbTx.writePolicyAtCommit, .neverModifyFiles)

        await state.restoreTagTransaction(dbTx)
        XCTAssertEqual(state.tracksByID[initial.id]?.title, "Original Disk Title")

        // 2. Safe Tag Writing edit (modifiedFilesOnDisk == true) refuses undo while in Library Only mode
        state.preferences.tagWritePolicy = .canWriteTags
        var diskEdit = try XCTUnwrap(state.tracksByID[initial.id])
        diskEdit.title = "Written To Disk Title"
        let diskOK = await state.commitTagEdits(updatedTracks: [diskEdit], operationName: "Disk Tag Edit")
        XCTAssertTrue(diskOK)
        let diskTx = try XCTUnwrap(state.tagTransactions.first)
        XCTAssertTrue(diskTx.modifiedFilesOnDisk)
        XCTAssertEqual(diskTx.writePolicyAtCommit, .canWriteTags)

        state.preferences.tagWritePolicy = .neverModifyFiles
        await state.restoreTagTransaction(diskTx)
        XCTAssertEqual(state.tracksByID[initial.id]?.title, "Written To Disk Title", "Disk-modifying transaction must not revert in Library Only mode")

        // Re-enabling Safe Tag Writing allows full disk + DB restore
        state.preferences.tagWritePolicy = .canWriteTags
        await state.restoreTagTransaction(diskTx)
        XCTAssertEqual(state.tracksByID[initial.id]?.title, "Original Disk Title")
    }

    func testBatchRatingLovedAutoDJNavigationAndOnDemandLyrics() async throws {
        let state = AppState(appDataDirectory: tempDir, inMemory: true)
        await state.ensureBootstrapped()

        let t1 = Track(filePath: "/music/Jazz/01.flac", format: .flac, isLossless: true, title: "Blue Note", artists: ["Miles"], album: "Kind", albumArtists: ["Miles"], genres: ["Jazz"])
        let t2 = Track(filePath: "/music/Jazz/02.flac", format: .flac, isLossless: true, title: "So What", artists: ["Miles"], album: "Kind", albumArtists: ["Miles"], genres: ["Jazz"])
        try await state.database.upsertTracks([t1, t2])
        await state.reloadTracksFromDatabase()

        await state.setTracksRating(trackIDs: [t1.id, t2.id], rating: 80)
        await state.setTracksLoved(trackIDs: [t1.id, t2.id], isLoved: true)
        XCTAssertEqual(state.tracksByID[t1.id]?.rating, 80)
        XCTAssertEqual(state.tracksByID[t2.id]?.rating, 80)
        XCTAssertEqual(state.tracksByID[t1.id]?.isLoved, true)
        XCTAssertEqual(state.tracksByID[t2.id]?.isLoved, true)

        // On-demand lyrics fetch from DB
        try await state.database.updateLyrics(trackID: t1.id, plain: "Line one", syncedLRC: "[00:01.00]Line one")
        let loadedLyrics = await state.loadLyrics(for: t1)
        XCTAssertEqual(loadedLyrics.plainText, "Line one")
        XCTAssertEqual(loadedLyrics.syncedLRC, "[00:01.00]Line one")

        // Navigation helpers & unfiltered count
        state.searchQuery = "Blue"
        XCTAssertTrue(state.hasActiveTrackFilters)
        XCTAssertEqual(state.currentDestinationUnfilteredCount, 2)

        state.goToAlbum(for: t1)
        XCTAssertEqual(state.destination, .albums)
        XCTAssertEqual(state.pendingAlbumSelection, PendingAlbumSelection(album: "Kind", albumArtist: "Miles"))
        XCTAssertFalse(state.hasActiveTrackFilters)

        state.goToArtist(named: "Miles")
        XCTAssertEqual(state.destination, .artists)
        XCTAssertEqual(state.pendingArtistName, "Miles")

        state.showInFolderView(directoryPath: "/music/Jazz")
        XCTAssertEqual(state.destination, .folders)
        XCTAssertEqual(state.pendingFolderPath, "/music/Jazz")

        // Auto-DJ seed lifecycle
        await state.startAutoDJ(seed: .neverPlayed, count: 5)
        XCTAssertEqual(state.activeAutoDJSeed, .neverPlayed)
        state.clearQueue()
        XCTAssertNil(state.activeAutoDJSeed)
    }

    func testBootstrapSweepsLeftoverTempFilesRecoversCrashManifestAndColumnBrowserAccessibility() async throws {
        // 1. Seed a real on-disk source directory + audio file + leftover .sktmp files
        let managedDir = tempDir.appendingPathComponent("ManagedMusic", isDirectory: true)
        try FileManager.default.createDirectory(at: managedDir, withIntermediateDirectories: true)
        let wavURL = managedDir.appendingPathComponent("01 Track.wav")
        try writeMinimalWAV(to: wavURL, title: "Before Crash", artist: "Bill Evans", album: "Waltz for Debby")
        let origSHA = try MetadataIO.computeFileSHA256(at: wavURL)

        let staleTemp1 = managedDir.appendingPathComponent("orphaned.sktmp")
        let staleTemp2 = managedDir.appendingPathComponent(".01 Track.wav.sk-tmp-\(UUID().uuidString).sktmp")
        let freshTemp = managedDir.appendingPathComponent(".in-flight.sk-tmp-\(UUID().uuidString).sktmp")
        try Data("orphan".utf8).write(to: staleTemp1)
        try Data("orphan2".utf8).write(to: staleTemp2)
        try Data("fresh".utf8).write(to: freshTemp)

        let appDataDir = tempDir.appendingPathComponent("AppData", isDirectory: true)
        let snapshotsDir = appDataDir.appendingPathComponent("TagSnapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: snapshotsDir, withIntermediateDirectories: true)
        let snapTemp = snapshotsDir.appendingPathComponent(".manifest.sk-tmp-\(UUID().uuidString).sktmp")
        try Data("snap-orphan".utf8).write(to: snapTemp)

        // Audit #5: Backdate stale orphan temp files past the 1-hour safety threshold so background
        // startup sweeping cleans them while leaving brand-new in-flight temp files untouched.
        let twoHoursAgo = Date().addingTimeInterval(-7200)
        for stale in [staleTemp1, staleTemp2, snapTemp] {
            try FileManager.default.setAttributes([.modificationDate: twoHoursAgo], ofItemAtPath: stale.path)
        }

        // Simulate a mid-batch disk edit where SafeTagWriter persisted transaction.json BEFORE app crashed
        // (never reaching SQLite save after the batch!)
        let crashWriter = SafeTagWriter(snapshotDirectory: snapshotsDir, backupMode: .tagRegionOnly)
        var (diskTrack, _) = try MetadataIO.readTrack(at: wavURL)
        var editedTrack = diskTrack
        editedTrack.title = "Edited Right Before Crash"
        let crashedTx = try crashWriter.writeTracks([editedTrack], policy: .canWriteTags, operationName: "Interrupted Batch")
        XCTAssertNotEqual(try MetadataIO.computeFileSHA256(at: wavURL), origSHA)

        // Seed the source into SQLite (without the crashed transaction in SQLite!)
        let seedState = AppState(appDataDirectory: appDataDir, inMemory: false)
        await seedState.bootstrap()
        let source = LibrarySource(name: "Managed", rootPath: managedDir.path, managementMode: .managed)
        try await seedState.database.upsertSource(source)
        diskTrack.sourceID = source.id
        try await seedState.database.upsertTracks([diskTrack])

        // 2. Relaunch a fresh AppState -> performBootstrap() MUST:
        //    (a) Sweep leftover .sktmp files in managedDir and TagSnapshots without touching 01 Track.wav
        //    (b) Recover the crashed transaction manifest into tagTransactions
        let relaunched = AppState(appDataDirectory: appDataDir, inMemory: false)
        await relaunched.bootstrap()

        // Audit #5: Temp-file sweeping runs asynchronously at background priority after bootstrap returns.
        let sweepDeadline = Date().addingTimeInterval(3.0)
        while Date() < sweepDeadline &&
              (FileManager.default.fileExists(atPath: staleTemp1.path) ||
               FileManager.default.fileExists(atPath: staleTemp2.path) ||
               FileManager.default.fileExists(atPath: snapTemp.path)) {
            try? await Task.sleep(nanoseconds: 30_000_000)
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: staleTemp1.path), "Bootstrap must sweep stale .sktmp in managed directory")
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleTemp2.path), "Bootstrap must sweep stale atomic temp in managed directory")
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapTemp.path), "Bootstrap must sweep stale atomic temp in TagSnapshots")
        XCTAssertTrue(FileManager.default.fileExists(atPath: freshTemp.path), "Bootstrap must not sweep fresh (<1h) in-flight temp files")
        XCTAssertTrue(FileManager.default.fileExists(atPath: wavURL.path), "Bootstrap must never delete user audio files")

        let recoveredTx = try XCTUnwrap(
            relaunched.tagTransactions.first { $0.id == crashedTx.id },
            "Bootstrap must recover persisted crash transaction into tagTransactions"
        )
        XCTAssertFalse(recoveredTx.isRestored)
        XCTAssertEqual(recoveredTx.snapshots.count, 1)

        // One-click undo of recovered crash transaction restores exact pre-edit SHA-256!
        relaunched.preferences.tagWritePolicy = .canWriteTags
        await relaunched.restoreTagTransaction(recoveredTx)
        XCTAssertEqual(try MetadataIO.computeFileSHA256(at: wavURL), origSHA)

        // 3. ColumnBrowserView explicit screen-reader accessibility labels for every pane field
        for field in BrowserPaneField.allCases {
            XCTAssertEqual(ColumnBrowserView.paneAccessibilityLabel(for: field), "\(field.displayName) column browser")
            XCTAssertEqual(ColumnBrowserView.paneListAccessibilityLabel(for: field), "\(field.displayName) list")
            XCTAssertTrue(ColumnBrowserView.allRowAccessibilityLabel(for: field, count: 5).contains(field.displayName))
        }
        let hostingView = NSHostingView(rootView: ColumnBrowserView().environmentObject(relaunched))
        hostingView.frame = NSRect(x: 0, y: 0, width: 800, height: 200)
        hostingView.layoutSubtreeIfNeeded()
        XCTAssertNotNil(hostingView)
    }
}
