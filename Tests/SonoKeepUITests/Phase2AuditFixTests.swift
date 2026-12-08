import AppKit
import CoreGraphics
import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

@MainActor
final class Phase2AuditFixTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeep-P2AuditFixTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Helpers

    private func writeMinimalWAV(
        to url: URL,
        title: String,
        artist: String = "Miles Davis",
        album: String = "Kind of Blue",
        trackNumber: Int = 1
    ) throws {
        let sampleRate = 44_100
        let channels = 2
        let bitDepth = 16
        let frameCount = 4_410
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
            trackNumber: trackNumber,
            discNumber: 1,
            year: 1959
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

    private func makeSolidPNG(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw XCTSkip("Failed to create CGContext")
        }
        ctx.setFillColor(red: CGFloat(r) / 255.0, green: CGFloat(g) / 255.0, blue: CGFloat(b) / 255.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage() else {
            throw XCTSkip("Failed to create CGImage")
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            throw XCTSkip("Failed to create CGImageDestination")
        }
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private func waitUntil(
        timeoutSeconds: Double = 5.0,
        pollIntervalNanoseconds: UInt64 = 20_000_000,
        condition: @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
        }
    }

    // MARK: - H1: Setup must never close Starting View Picker or mark it answered

    func testH1OnboardingDismissDoesNotClobberStartingViewPickerAndPickerUnmountingDoesNotMarkAnswered() async throws {
        let state = AppState(
            appDataDirectory: tempDir.appendingPathComponent("H1"),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: false)
        )
        await state.bootstrap()
        XCTAssertEqual(state.activeSheet, .onboarding)
        XCTAssertFalse(state.preferences.hasChosenStartingView)

        // Simulate first scan batch transitioning sheet to .startingViewPicker before Onboarding async task resumes
        state.activeSheet = .startingViewPicker
        let didClose = OnboardingSheetView.dismissOnboardingIfStillActive(appState: state)
        XCTAssertFalse(didClose, "Onboarding completion must NOT clear activeSheet when .startingViewPicker is presented")
        XCTAssertEqual(state.activeSheet, .startingViewPicker)

        // Hosting & tearing down StartingViewPickerSheet without explicit user choice must NOT mark hasChosenStartingView
        do {
            let host = NSHostingView(rootView: StartingViewPickerSheet().environmentObject(state))
            host.frame = NSRect(x: 0, y: 0, width: 740, height: 500)
            host.layoutSubtreeIfNeeded()
        }
        XCTAssertFalse(state.preferences.hasChosenStartingView, "Tearing down StartingViewPickerSheet without user action must not mark picker answered")

        // When .onboarding IS active, dismissOnboardingIfStillActive closes it cleanly
        state.activeSheet = .onboarding
        XCTAssertTrue(OnboardingSheetView.dismissOnboardingIfStillActive(appState: state))
        XCTAssertNil(state.activeSheet)
    }

    // MARK: - H2 & M12: Apple Music merge via SQLite CanonicalPath (10k+ virtualized & NFC/NFD) + source matching

    func testH2AndM12AppleMusicMergeUsesSQLiteCanonicalPathsInVirtualizedLibraryAndMatchesSourcesCleanly() async throws {
        let state = AppState(
            appDataDirectory: tempDir.appendingPathComponent("H2M12"),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()

        let unrelatedSource = LibrarySource(name: "Unrelated Drive", rootPath: "/Volumes/Unrelated", isOnline: true)
        let matchingSource = LibrarySource(name: "External Music", rootPath: "/Volumes/External/Music", isOnline: true)
        try await state.database.upsertSource(unrelatedSource)
        try await state.database.upsertSource(matchingSource)
        state.sources = [unrelatedSource, matchingSource]

        // Seed 10,001 tracks so AppState enters virtualized mode (allTracks == [])
        // Include an accented Unicode filename stored in NFD (decomposed) form on disk.
        let nfdFilename = "Cafe\u{0301} Bleu.m4a"
        let nfcFilename = "Caf\u{00E9} Bleu.m4a"
        XCTAssertNotEqual(Array(nfdFilename.utf8), Array(nfcFilename.utf8), "Fixture must exercise distinct NFD vs NFC byte representations")

        let existingAccented = Track(
            sourceID: matchingSource.id,
            filePath: "/Volumes/External/Music/Jazz/\(nfdFilename)",
            format: .alac,
            title: "Café Bleu",
            artists: ["Style Council"],
            album: "Café Bleu",
            rating: 60,
            playCount: 5
        )

        var bulk: [Track] = [existingAccented]
        bulk.reserveCapacity(10_001)
        for i in 1..<10_001 {
            bulk.append(Track(
                sourceID: matchingSource.id,
                filePath: "/Volumes/External/Music/Archive/Track_\(String(format: "%05d", i)).flac",
                format: .flac,
                title: "Archive \(i)",
                artists: ["Artist \(i % 20)"],
                album: "Album \(i / 20)"
            ))
        }
        try await state.database.upsertTracks(bulk)
        await state.reloadTracksFromDatabase()
        XCTAssertTrue(state.isVirtualizedLibraryMode, "10,001 tracks must enter virtualized mode")
        XCTAssertTrue(state.allTracks.isEmpty, "allTracks must be empty in virtualized mode")

        // Incoming Apple Music import has:
        // 1) NFC-encoded path matching existingAccented (with higher playCount/rating/loved)
        // 2) New track inside matchingSource root
        // 3) New track outside ALL configured sources (must stay sourceID == nil, NOT attach to unrelatedSource!)
        let incomingMerged = Track(
            filePath: "/Volumes/External/Music/Jazz/\(nfcFilename)",
            format: .alac,
            title: "Café Bleu",
            artists: ["Style Council"],
            album: "Café Bleu",
            rating: 100,
            playCount: 42,
            isLoved: true
        )
        let incomingMatchedNew = Track(
            filePath: "/Volumes/External/Music/New/01 New Song.m4a",
            format: .alac,
            title: "New Song",
            artists: ["Miles Davis"],
            album: "New Album"
        )
        let incomingUnmatchedNew = Track(
            filePath: "/Users/someone/OtherFolder/02 Standalone.mp3",
            format: .mp3,
            title: "Standalone",
            artists: ["Solo"],
            album: "Single"
        )

        let importedPlaylist = ManualPlaylist(
            name: "Imported Favorites",
            trackIDs: [incomingMerged.id, incomingMatchedNew.id]
        )
        let preview = AppleMusicDirectImportResult(
            importResult: ITunesImportResult(
                tracks: [incomingMerged, incomingMatchedNew, incomingUnmatchedNew],
                manualPlaylists: [importedPlaylist],
                smartPlaylists: [],
                folders: []
            ),
            breakdown: AppleMusicDirectImportBreakdown(playableLocalCount: 3),
            commonParentFolderURL: nil,
            usedXMLFallback: false,
            applicationVersion: "1.5"
        )

        let summary = try await state.applyAppleMusicDirectImport(preview)
        XCTAssertEqual(summary.mergedExistingCount, 1, "NFC accented track must merge onto existing NFD track even in 10k+ virtualized mode")
        XCTAssertEqual(summary.addedNewCount, 2)

        let totalInDB = try await state.database.fetchTrackCount()
        XCTAssertEqual(totalInDB, 10_003, "Must NOT duplicate existing accented track in SQLite")

        let mergedDBTrack = try await state.database.fetchTrack(id: existingAccented.id)
        XCTAssertEqual(mergedDBTrack?.playCount, 42)
        XCTAssertEqual(mergedDBTrack?.rating, 100)
        XCTAssertEqual(mergedDBTrack?.isLoved, true)

        let matchedNewDB = try await state.database.fetchTrack(id: incomingMatchedNew.id)
        XCTAssertEqual(matchedNewDB?.sourceID, matchingSource.id, "Track under matching source root must attach to matchingSource")

        let unmatchedNewDB = try await state.database.fetchTrack(id: incomingUnmatchedNew.id)
        XCTAssertNil(unmatchedNewDB?.sourceID, "Track outside all sources must stay nil and NEVER attach to unrelated sources.first")

        let savedPlaylist = try XCTUnwrap(state.manualPlaylists.first(where: { $0.name == "Imported Favorites" }))
        XCTAssertEqual(savedPlaylist.trackIDs, [existingAccented.id, incomingMatchedNew.id], "Playlist IDs must remap to existing merged track ID")
    }

    // MARK: - H4: Selection remaps cleanly when crossing from normal to virtualized mode

    func testH4TrackTableSelectionRemapsCleanlyAcrossNormalToVirtualizedTransition() async throws {
        let state = AppState(
            appDataDirectory: tempDir.appendingPathComponent("H4"),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()
        state.sortSpec = TrackSortSpec(field: "title", ascending: true)

        // Start in normal mode with 10 tracks; select row 2 ("Track_Z_Target")
        let targetTrack = Track(
            filePath: "/Music/Target.flac",
            format: .flac,
            title: "ZZZ_Target_Track",
            artists: ["Target Artist"],
            album: "Target Album"
        )
        var initialTracks: [Track] = []
        for i in 0..<9 {
            initialTracks.append(Track(
                filePath: "/Music/Init_\(i).flac",
                format: .flac,
                title: String(format: "AAA_Init_%02d", i),
                artists: ["Init"],
                album: "Init"
            ))
        }
        initialTracks.append(targetTrack)
        try await state.database.upsertTracks(initialTracks)
        await state.reloadTracksFromDatabase()
        XCTAssertFalse(state.isVirtualizedLibraryMode)

        let tableView = SonoKeepNSTableView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        scrollView.documentView = tableView
        let coordinator = AppKitTrackTableRepresentable.Coordinator(appState: state)
        tableView.dataSource = coordinator
        tableView.delegate = coordinator
        coordinator.tableView = tableView

        state.selectedTrackIDs = [targetTrack.id]
        coordinator.applyUpdate(
            tracks: state.displayedTracks,
            displayedTracksRevision: state.displayedTracksRevision,
            isUsingAppStateDisplayedTracks: true,
            isVirtualizedMode: false,
            virtualizedRowCount: 0,
            virtualizedQueryRevision: state.virtualizedQueryRevision,
            virtualizedQuery: "",
            virtualizedSourceID: nil,
            virtualizedSortSpec: state.sortSpec,
            columns: TableColumnConfig.defaults,
            sortSpec: state.sortSpec,
            groupByField: nil,
            destination: .allTracks,
            selectedTrackIDs: state.selectedTrackIDs,
            currentTrackID: nil,
            playbackStatus: .stopped,
            virtualTags: [],
            textSize: .standard,
            palette: SKTokens.palette(for: .studio),
            pendingRevealTrackID: nil,
            onRevealCompleted: nil
        )
        // In normal mode sorted by title, ZZZ_Target_Track is at row 9
        XCTAssertEqual(tableView.selectedRowIndexes, IndexSet(integer: 9))

        // Cross 10,000-track threshold so virtualized mode activates; ZZZ_Target_Track moves to row 10,000!
        var extraTracks: [Track] = []
        extraTracks.reserveCapacity(9_991)
        for i in 0..<9_991 {
            extraTracks.append(Track(
                filePath: "/Music/Bulk_\(i).flac",
                format: .flac,
                title: String(format: "MMM_Bulk_%05d", i),
                artists: ["Bulk"],
                album: "Bulk"
            ))
        }
        try await state.database.upsertTracks(extraTracks)
        await state.reloadTracksFromDatabase()
        await waitUntil { state.virtualizedRowCount == 10_001 }
        XCTAssertTrue(state.isVirtualizedLibraryMode)

        coordinator.applyUpdate(
            tracks: [],
            displayedTracksRevision: state.displayedTracksRevision,
            isUsingAppStateDisplayedTracks: true,
            isVirtualizedMode: true,
            virtualizedRowCount: state.virtualizedRowCount,
            virtualizedQueryRevision: state.virtualizedQueryRevision,
            virtualizedQuery: "",
            virtualizedSourceID: nil,
            virtualizedSortSpec: state.sortSpec,
            columns: TableColumnConfig.defaults,
            sortSpec: state.sortSpec,
            groupByField: nil,
            destination: .allTracks,
            selectedTrackIDs: state.selectedTrackIDs,
            currentTrackID: nil,
            playbackStatus: .stopped,
            virtualTags: [],
            textSize: .standard,
            palette: SKTokens.palette(for: .studio),
            pendingRevealTrackID: nil,
            onRevealCompleted: nil
        )

        // Immediately after mode switch, stale row 9 must NEVER stay highlighted!
        XCTAssertFalse(tableView.selectedRowIndexes.contains(9), "Stale normal-mode row 9 must be cleared immediately on virtualized mode switch")

        // After async remap completes, selection MUST point at row 10,000 (ZZZ_Target_Track)
        await waitUntil { tableView.selectedRowIndexes == IndexSet(integer: 10_000) }
        XCTAssertEqual(tableView.selectedRowIndexes, IndexSet(integer: 10_000))
        let resolvedIDs = try await state.virtualizedTrackStore.trackIDs(
            atRowIndexes: tableView.selectedRowIndexes,
            sort: state.sortSpec
        )
        XCTAssertEqual(resolvedIDs, [targetTrack.id])
    }

    // MARK: - M1 & M2: Safe default on Return + 1.0 upgrader migration

    func testM1FirstTagEditPromptDefaultChoiceIsSafeKeepInSonoKeepOnly() {
        XCTAssertEqual(
            FirstTagEditPromptCopy.defaultChoice,
            .keepInSonoKeepOnly,
            "Return/default action in a read-only-by-default app must ALWAYS keep edits in SonoKeep only, never turn on file writing"
        )
    }

    func testM2Legacy10UpgraderMigrationMarksFirstEditPromptAnswered() throws {
        // 1.0 upgrader (hasCompletedOnboarding: true, no hasAnsweredFirstTagEditPrompt key)
        let upgraderData = #"{"hasCompletedOnboarding":true,"tagWritePolicy":"neverModifyFiles"}"#.data(using: .utf8)!
        let upgrader = try JSONDecoder().decode(AppPreferences.self, from: upgraderData)
        XCTAssertTrue(upgrader.hasAnsweredFirstTagEditPrompt)

        // Legacy user who already turned on Safe Tag Writing
        let writerData = #"{"hasCompletedOnboarding":false,"tagWritePolicy":"canWriteTags"}"#.data(using: .utf8)!
        let writer = try JSONDecoder().decode(AppPreferences.self, from: writerData)
        XCTAssertTrue(writer.hasAnsweredFirstTagEditPrompt)

        // Brand-new user (no onboarding completed, read-only default)
        let freshData = #"{}"#.data(using: .utf8)!
        let fresh = try JSONDecoder().decode(AppPreferences.self, from: freshData)
        XCTAssertFalse(fresh.hasAnsweredFirstTagEditPrompt)
    }

    // MARK: - M4 & L6: Inspector draft preservation around first-edit prompt + concurrent prompt guard

    func testM4InspectorDraftContinuationAndL6PendingPromptGuard() async throws {
        let folder = tempDir.appendingPathComponent("M4L6", isDirectory: true)
        let wavURL = folder.appendingPathComponent("01.wav")
        try writeMinimalWAV(to: wavURL, title: "Original")

        let state = AppState(
            appDataDirectory: tempDir.appendingPathComponent("M4L6Data"),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        await state.addSource(url: folder)
        let track = try XCTUnwrap(state.allTracks.first)

        let coordinator = InspectorTagsDraftCoordinator()
        coordinator.hasUnsavedChanges = true
        coordinator.applyHandler = { onComplete in
            var edited = track
            edited.title = "Inspector Draft"
            return await state.requestTagEditCommit(
                updatedTracks: [edited],
                operationName: "Inspector Edit",
                onComplete: onComplete
            )
        }

        // First apply triggers first-edit policy prompt -> continuation must wait, draft must remain dirty!
        var continuationResult: Bool? = nil
        let outcome = await coordinator.apply { ok in
            continuationResult = ok
        }
        XCTAssertEqual(outcome, .awaitingPolicyChoice)
        XCTAssertTrue(coordinator.hasUnsavedChanges, "Draft must remain dirty until prompt is confirmed")
        XCTAssertNil(continuationResult, "Continuation must not fire before user answers prompt")
        XCTAssertEqual(state.pendingFirstTagEditPrompt?.operationName, "Inspector Edit")

        // L6: Second concurrent request must NOT clobber the active pendingFirstTagEditPrompt!
        var secondEdited = track
        secondEdited.title = "Clobber Attempt"
        var secondCompletion: Bool? = nil
        let secondOutcome = await state.requestTagEditCommit(
            updatedTracks: [secondEdited],
            operationName: "Second Edit"
        ) { ok in
            secondCompletion = ok
        }
        XCTAssertEqual(secondOutcome, .committed(false))
        XCTAssertEqual(secondCompletion, false)
        XCTAssertEqual(state.pendingFirstTagEditPrompt?.operationName, "Inspector Edit", "Pending first-edit prompt must never be clobbered")

        // Cancelling the prompt must keep draft intact and pass false to continuation
        let cancelOK = await state.resolveFirstTagEditPrompt(choice: .cancel)
        XCTAssertFalse(cancelOK)
        XCTAssertEqual(continuationResult, false)
        XCTAssertTrue(coordinator.hasUnsavedChanges, "Cancelling first-edit prompt must keep Inspector edits intact")
        XCTAssertEqual(state.tracksByID[track.id]?.title, "Original")

        // Re-applying and confirming must commit, clear draft, and invoke continuation(true)
        continuationResult = nil
        let retryOutcome = await coordinator.apply { ok in
            continuationResult = ok
        }
        XCTAssertEqual(retryOutcome, .awaitingPolicyChoice)
        let confirmOK = await state.resolveFirstTagEditPrompt(choice: .keepInSonoKeepOnly)
        XCTAssertTrue(confirmOK)
        XCTAssertEqual(continuationResult, true, "Continuation (tab switch / close) must fire after confirmation")
        XCTAssertFalse(coordinator.hasUnsavedChanges, "Draft clears only after commit succeeds")
        XCTAssertEqual(state.tracksByID[track.id]?.title, "Inspector Draft")
    }

    // MARK: - M5: Sample library must not consume one-time Starting View Picker

    func testM5SampleLibrarySuppressesStartingViewPickerUntilRealLibraryIsAdded() async throws {
        let state = AppState(
            appDataDirectory: tempDir.appendingPathComponent("M5Data"),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: false)
        )
        await state.bootstrap()
        XCTAssertEqual(state.activeSheet, .onboarding)

        await state.loadDemoLibrary()
        XCTAssertEqual(state.nonSampleTrackCount, 0)
        XCTAssertTrue(state.isStartingViewPickerSuppressed, "Sample-only library must suppress Starting View Picker")
        XCTAssertFalse(state.presentStartingViewPickerIfNeeded())
        XCTAssertNil(state.activeSheet)
        XCTAssertFalse(state.preferences.hasChosenStartingView, "Sample library must NOT consume one-time picker")

        // Adding a real music folder now unlocks and triggers the one-time picker!
        let realDir = tempDir.appendingPathComponent("RealMusic", isDirectory: true)
        try writeMinimalWAV(to: realDir.appendingPathComponent("01.wav"), title: "Real Track")
        await state.addSource(url: realDir)

        XCTAssertGreaterThan(state.nonSampleTrackCount, 0)
        XCTAssertFalse(state.isStartingViewPickerSuppressed)
        XCTAssertEqual(state.activeSheet, .startingViewPicker)
    }

    // MARK: - M6: Starting View Picker snapshot stability (at most one refresh if < 4 albums)

    func testM6StartingViewPreviewSnapshotRefreshesAtMostOnceAndNeverWith4PlusAlbums() {
        let twoAlbumTracks = [
            Track(filePath: "/m/1.flac", format: .flac, title: "A", artists: ["Art1"], album: "Alb1"),
            Track(filePath: "/m/2.flac", format: .flac, title: "B", artists: ["Art2"], album: "Alb2")
        ]
        let snap2 = StartingViewPreviewSnapshot.build(from: twoAlbumTracks)
        XCTAssertEqual(snap2.albums.count, 2)

        // Initial nil snapshot refreshes when tracks arrive
        XCTAssertTrue(StartingViewPreviewSnapshot.shouldRefreshSnapshot(current: nil, incomingTrackCount: 2, hasRefreshedOnce: false))
        // < 4 albums with more tracks and hasn't refreshed yet -> allows 1 refresh
        XCTAssertTrue(StartingViewPreviewSnapshot.shouldRefreshSnapshot(current: snap2, incomingTrackCount: 10, hasRefreshedOnce: false))
        // Same track count (e.g. hover / no new tracks) -> NEVER refreshes
        XCTAssertFalse(StartingViewPreviewSnapshot.shouldRefreshSnapshot(current: snap2, incomingTrackCount: 2, hasRefreshedOnce: false))
        // Already refreshed once -> NEVER refreshes again
        XCTAssertFalse(StartingViewPreviewSnapshot.shouldRefreshSnapshot(current: snap2, incomingTrackCount: 50, hasRefreshedOnce: true))

        // Already >= 4 albums -> NEVER refreshes even when more scan batches arrive
        let fourAlbumTracks = (1...4).map {
            Track(filePath: "/m/\($0).flac", format: .flac, title: "T\($0)", artists: ["A\($0)"], album: "Album \($0)")
        }
        let snap4 = StartingViewPreviewSnapshot.build(from: fourAlbumTracks)
        XCTAssertEqual(snap4.albums.count, 4)
        XCTAssertFalse(StartingViewPreviewSnapshot.shouldRefreshSnapshot(current: snap4, incomingTrackCount: 100, hasRefreshedOnce: false))
    }

    // MARK: - M7: Scroll preservation anchors on first visible track UUID

    func testM7ScrollPreservationAnchorsOnFirstVisibleTrackUUIDWhenRowsInsertedAboveViewport() {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 240))
        let tableView = NSTableView(frame: NSRect(x: 0, y: 0, width: 600, height: 1200))
        tableView.rowHeight = 24
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title"))
        col.width = 400
        tableView.addTableColumn(col)

        final class UUIDDataSource: NSObject, NSTableViewDataSource {
            var ids: [UUID]
            init(ids: [UUID]) { self.ids = ids }
            func numberOfRows(in tableView: NSTableView) -> Int { ids.count }
        }

        let initialIDs = (0..<50).map { _ in UUID() }
        let ds = UUIDDataSource(ids: initialIDs)
        tableView.dataSource = ds
        scrollView.documentView = tableView
        tableView.reloadData()
        tableView.layoutSubtreeIfNeeded()

        // Scroll so row 20 (anchorID) is at top of viewport with +6pt intra-row offset -> y = 20*24 + 6 = 486
        let anchorID = initialIDs[20]
        let startOrigin = NSPoint(x: 0, y: 20 * 24 + 6)
        scrollView.contentView.scroll(to: startOrigin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        XCTAssertEqual(scrollView.contentView.bounds.origin.y, 486, accuracy: 0.5)

        // Prepend 15 new rows ABOVE the viewport: anchorID moves from row 20 to row 35!
        let insertedAbove = (0..<15).map { _ in UUID() }
        let oldIDs = ds.ids
        let updatedIDs = insertedAbove + oldIDs
        let newIndexByID = Dictionary(uniqueKeysWithValues: updatedIDs.enumerated().map { ($0.element, $0.offset) })
        XCTAssertEqual(newIndexByID[anchorID], 35)

        TrackTableView.reloadPreservingScrollOffset(
            tableView: tableView,
            preserveScroll: true,
            previousTrackIDForRow: { row in oldIDs.indices.contains(row) ? oldIDs[row] : nil },
            newRowIndexForTrackID: { tid in newIndexByID[tid] }
        ) {
            ds.ids = updatedIDs
            tableView.reloadData()
        }

        // Scroll origin MUST follow anchorID to row 35 * 24 + 6 = 846 (not stay at 486!)
        XCTAssertEqual(
            scrollView.contentView.bounds.origin.y,
            CGFloat(35 * 24 + 6),
            accuracy: 0.5,
            "Scroll must anchor on the first visible track UUID so rows inserted above don't shift visible rows under the cursor"
        )
    }

    // MARK: - M8: Cover Undo and Edit menu stay synchronized & refused read-only undo never registers Redo

    func testM8CoverToastUndoSyncsWithUndoManagerAndRefusedReadOnlyUndoNeverRegistersRedo() async throws {
        let dir = tempDir.appendingPathComponent("M8Audio", isDirectory: true)
        let f1 = dir.appendingPathComponent("01.wav")
        try writeMinimalWAV(to: f1, title: "So What")

        let state = AppState(
            appDataDirectory: tempDir.appendingPathComponent("M8Data"),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        let undoManager = UndoManager()
        state.undoManager = undoManager
        state.preferences.tagWritePolicy = .neverModifyFiles

        await state.addSource(url: dir)
        let track = try XCTUnwrap(state.allTracks.first)

        let png = try makeSolidPNG(width: 600, height: 600, r: 20, g: 120, b: 220)
        let info = try XCTUnwrap(ArtworkManager.inspectImage(png))
        let candidate = CoverMatchCandidate(
            id: "m8-cover",
            source: .coverArtArchive,
            albumTitle: "Kind of Blue",
            artistName: "Miles Davis",
            width: info.width,
            height: info.height,
            mimeType: info.mimeType,
            imageData: png,
            sha256: info.sha256
        )

        // Part A: Read-only cover apply + Toast Undo must synchronize UndoManager (canUndo false, canRedo true)
        let tx = await state.applyCoverCandidate(candidate, scope: .tracks([track.id]))
        XCTAssertNotNil(tx)
        XCTAssertTrue(undoManager.canUndo)
        XCTAssertFalse(undoManager.canRedo)

        state.triggerToastAction()
        await waitUntil { state.tracksByID[track.id]?.artworkHash == nil }
        XCTAssertNil(state.tracksByID[track.id]?.artworkHash)
        XCTAssertFalse(undoManager.canUndo, "Toast Undo must pop UndoManager so Edit ▸ Undo does not stay stale")
        XCTAssertTrue(undoManager.canRedo, "Toast Undo must register Edit ▸ Redo cleanly")

        // Redo via Edit menu re-applies the cover
        undoManager.redo()
        await waitUntil { state.tracksByID[track.id]?.artworkHash == info.sha256 }
        XCTAssertEqual(state.tracksByID[track.id]?.artworkHash, info.sha256)

        // Part B: Disk-modifying cover apply under .canWriteTags, then switch to .neverModifyFiles ->
        // Edit ▸ Undo must be refused and MUST NOT register a bogus Redo!
        undoManager.removeAllActions()
        state.preferences.tagWritePolicy = .canWriteTags
        let png2 = try makeSolidPNG(width: 500, height: 500, r: 220, g: 50, b: 50)
        let info2 = try XCTUnwrap(ArtworkManager.inspectImage(png2))
        let candidate2 = CoverMatchCandidate(
            id: "m8-disk-cover",
            source: .localFile,
            albumTitle: "Kind of Blue",
            artistName: "Miles Davis",
            width: info2.width,
            height: info2.height,
            mimeType: info2.mimeType,
            imageData: png2,
            sha256: info2.sha256
        )
        let diskTx = await state.applyCoverCandidate(candidate2, scope: .tracks([track.id]), embedIntoFiles: true)
        XCTAssertEqual(diskTx?.modifiedFilesOnDisk, true)
        XCTAssertTrue(undoManager.canUndo)

        // Switch back to read-only before attempting Undo
        state.preferences.tagWritePolicy = .neverModifyFiles
        undoManager.undo()
        XCTAssertFalse(undoManager.canRedo, "Refused read-only undo MUST NEVER register a bogus Redo on UndoManager")
        XCTAssertEqual(state.toast?.title, "Library Only Mode")
        XCTAssertEqual(state.tracksByID[track.id]?.artworkHash, info2.sha256)
    }

    // MARK: - M10: Now Playing must not overwrite activeLayout.showInspector or persist .focus across quit

    func testM10NowPlayingPreservesActiveLayoutAndRestoresRealPriorStateAfterQuit() async throws {
        let appDataDir = tempDir.appendingPathComponent("M10Data", isDirectory: true)
        let session1 = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await session1.bootstrap()

        session1.applyLayoutPreset(.browser)
        session1.destination = .albums
        session1.showColumnBrowser = true
        session1.showInspector = true
        session1.persistActiveLayoutEdits()
        XCTAssertTrue(session1.activeLayout.showInspector)

        // Enter Now Playing and simulate MainWindowView's onChange(of: showInspector) calling persistActiveLayoutEdits()
        session1.enterNowPlaying()
        XCTAssertEqual(session1.preferences.activeLayoutPreset, .focus)
        XCTAssertFalse(session1.showInspector)
        session1.persistActiveLayoutEdits()
        XCTAssertTrue(session1.activeLayout.showInspector, "Entering Now Playing must NEVER overwrite activeLayout.showInspector")

        // Simulate quitting while still in Now Playing
        session1.flushPendingSessionViewStateSynchronously()
        try await Task.sleep(nanoseconds: 120_000_000)
        session1.database.closeSynchronously()

        // Relaunch must reopen to the user's real prior preset/destination/inspector, NOT stuck in .focus!
        let session2 = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await session2.bootstrap()
        defer { session2.database.closeSynchronously() }

        XCTAssertEqual(session2.preferences.activeLayoutPreset, .browser, "Quitting in Now Playing must reopen to real prior layout preset")
        XCTAssertEqual(session2.destination, .albums)
        XCTAssertTrue(session2.showInspector)
        XCTAssertTrue(session2.showColumnBrowser)
    }

    // MARK: - M11 & M13: Inspector read-only cover lookup parity + Picker sheet collision guard

    func testM11InspectorReadOnlyCoverLookupAndM13StartingViewPickerCollisionGuard() async throws {
        let dir = tempDir.appendingPathComponent("M11M13Audio", isDirectory: true)
        let f1 = dir.appendingPathComponent("01.wav")
        try writeMinimalWAV(to: f1, title: "Blue in Green")
        let beforeBytes = try Data(contentsOf: f1)

        let state = AppState(
            appDataDirectory: tempDir.appendingPathComponent("M11M13Data"),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: false)
        )
        await state.bootstrap()
        state.activeSheet = nil
        state.preferences.tagWritePolicy = .neverModifyFiles
        await state.addSource(url: dir)
        // Clear auto-presented picker so we can test collision guards explicitly
        state.activeSheet = nil
        let track = try XCTUnwrap(state.allTracks.first)

        // M11: Inspector cover lookup opens CoverMatchPreviewModel in read-only mode
        let model = try XCTUnwrap(state.presentInspectorCoverLookup(for: [track], autoSearchOnAppear: false))
        XCTAssertTrue(state.activeCoverPreview === model)

        // M13: While activeCoverPreview is open, Starting View Picker MUST NOT collide
        XCTAssertFalse(state.presentStartingViewPickerIfNeeded())
        XCTAssertNil(state.activeSheet)

        // Apply cover via preview model in read-only mode: saves in SonoKeep, leaves WAV bytes untouched
        let png = try makeSolidPNG(width: 800, height: 800, r: 40, g: 160, b: 120)
        let info = try XCTUnwrap(ArtworkManager.inspectImage(png))
        model.candidates = [CoverMatchCandidate(
            id: "inspector-ro-cover",
            source: .coverArtArchive,
            albumTitle: "Kind of Blue",
            artistName: "Miles Davis",
            width: info.width,
            height: info.height,
            mimeType: info.mimeType,
            imageData: png,
            sha256: info.sha256
        )]
        model.selectedCandidateID = "inspector-ro-cover"
        let applied = await model.applySelectedCandidate(using: state)
        XCTAssertTrue(applied)
        XCTAssertEqual(state.tracksByID[track.id]?.artworkHash, info.sha256)
        XCTAssertEqual(try Data(contentsOf: f1), beforeBytes, "Read-only Inspector cover apply must never touch audio file bytes")

        // M13: Dismiss cover preview, open first-edit prompt -> picker STILL blocked
        state.activeCoverPreview = nil
        state.pendingFirstTagEditPrompt = PendingFirstTagEditPrompt(updatedTracks: [track], operationName: "Edit")
        XCTAssertFalse(state.presentStartingViewPickerIfNeeded())
        XCTAssertNil(state.activeSheet)

        // Once both are cleared, picker presents cleanly
        state.pendingFirstTagEditPrompt = nil
        XCTAssertTrue(state.presentStartingViewPickerIfNeeded())
        XCTAssertEqual(state.activeSheet, .startingViewPicker)
    }

    // MARK: - L4: Stable sort for equal LRC timestamps

    func testL4LyricsManagerPreservesExactInsertionOrderForEqualTimestamps() {
        let lrc = """
        [00:20.00]Later line
        [00:12.00]Original Japanese line
        [00:12.00]English translation line
        [00:12.00]Romanized reading line
        [00:05.00]Earlier line
        """
        let parsed = LyricsManager.parseLRC(lrc).lines
        XCTAssertEqual(parsed.map(\.text), [
            "Earlier line",
            "Original Japanese line",
            "English translation line",
            "Romanized reading line",
            "Later line"
        ])

        let formatted = LyricsManager.formatLRC(parsed)
        let reparsed = LyricsManager.parseLRC(formatted).lines
        XCTAssertEqual(reparsed.map(\.text), parsed.map(\.text))
    }

    // MARK: - M3: All UI edit paths route through requestTagEditCommit

    func testM3BatchTagEditPathsTriggerFirstEditPromptBeforeCommitting() async throws {
        let folder = tempDir.appendingPathComponent("M3Audio", isDirectory: true)
        try writeMinimalWAV(to: folder.appendingPathComponent("01.wav"), title: "Track One")

        let state = AppState(
            appDataDirectory: tempDir.appendingPathComponent("M3Data"),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        await state.addSource(url: folder)
        let track = try XCTUnwrap(state.allTracks.first)

        // Simulate inline table edit / genre cleanup / library health / auto-tag all going through requestTagEditCommit
        var edited = track
        edited.genres = ["Modern Jazz"]
        var callbackOK: Bool? = nil
        let outcome = await state.requestTagEditCommit(
            updatedTracks: [edited],
            operationName: "Genre Cleanup"
        ) { ok in
            callbackOK = ok
        }
        XCTAssertEqual(outcome, .awaitingPolicyChoice)
        XCTAssertNotNil(state.pendingFirstTagEditPrompt)
        XCTAssertNil(callbackOK)
        XCTAssertEqual(state.tracksByID[track.id]?.genres, ["Jazz"])

        let resolved = await state.resolveFirstTagEditPrompt(choice: .keepInSonoKeepOnly)
        XCTAssertTrue(resolved)
        XCTAssertEqual(callbackOK, true)
        XCTAssertEqual(state.tracksByID[track.id]?.genres, ["Modern Jazz"])
    }
}
