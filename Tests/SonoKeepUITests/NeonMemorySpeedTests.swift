import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI
#if os(macOS)
import AppKit
#endif

/// Regression tests for Mac app memory safety and speed optimizations.
///
/// The system may hold an object that is let go until the current event is over, so the tests wait for it to go. One that
/// is kept in a circle never goes, however long they wait.
@MainActor
final class NeonMemorySpeedTests: XCTestCase {
    private func makeState() async throws -> AppState {
        #if os(macOS)
        _ = NSApplication.shared
        #endif
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepNeonMemory-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(
            appDataDirectory: folder,
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        return state
    }

    func testUndoManagerDeallocatesAfterTagAndManualPlaylistRegistrations() async throws {
        let state = try await makeState()
        let songs = MacRobot.songs(2)
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        await state.createManualPlaylist(name: "Night", trackIDs: [songs[0].id])
        let playlistID = try XCTUnwrap(state.manualPlaylists.first?.id)

        weak var weakTagUndoUM: UndoManager?
        autoreleasepool {
            let um = UndoManager()
            um.groupsByEvent = false
            weakTagUndoUM = um
            let tx = TagEditTransaction(operationName: "Edit Tags", modifiedFilesOnDisk: false)
            um.beginUndoGrouping()
            _ = state.registerTagCommitUndo(
                transaction: tx,
                redoTracks: songs,
                operationName: "Edit Tags",
                artworkEdits: [:],
                forceLibraryOnly: true,
                on: um
            )
            um.endUndoGrouping()
            XCTAssertTrue(um.canUndo)
        }
        let isTagUndoGone = await eventually { weakTagUndoUM == nil }
        XCTAssertTrue(isTagUndoGone, "registerTagCommitUndo must not strongly retain UndoManager")

        weak var weakTagRedoUM: UndoManager?
        autoreleasepool {
            let um = UndoManager()
            um.groupsByEvent = false
            weakTagRedoUM = um
            let tx = TagEditTransaction(operationName: "Edit Tags", modifiedFilesOnDisk: false)
            um.beginUndoGrouping()
            _ = state.registerTagCommitRedo(
                transaction: tx,
                redoTracks: songs,
                operationName: "Edit Tags",
                artworkEdits: [:],
                forceLibraryOnly: true,
                on: um
            )
            um.endUndoGrouping()
            XCTAssertTrue(um.canUndo)
        }
        let isTagRedoGone = await eventually { weakTagRedoUM == nil }
        XCTAssertTrue(isTagRedoGone, "registerTagCommitRedo must not strongly retain UndoManager")

        weak var weakPlaylistUM: UndoManager?
        autoreleasepool {
            let um = UndoManager()
            um.groupsByEvent = false
            weakPlaylistUM = um
            um.beginUndoGrouping()
            state.registerManualPlaylistUndo(
                playlistID: playlistID,
                previousIDs: [songs[0].id],
                nextIDs: songs.map(\.id),
                actionName: "Add to Night",
                on: um
            )
            um.endUndoGrouping()
            XCTAssertTrue(um.canUndo)
        }
        let isPlaylistGone = await eventually { weakPlaylistUM == nil }
        XCTAssertTrue(isPlaylistGone, "registerManualPlaylistUndo must not strongly retain UndoManager")
    }

    func testUndoManagerDeallocatesAfterFolderSkipAndFileMoveRegistrations() async throws {
        let state = try await makeState()
        let songs = MacRobot.songs(2)
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        await state.createPlaylistFolder(name: "Sets")
        let folderID = try XCTUnwrap(state.playlistFolders.first?.id)
        await state.createManualPlaylist(name: "Late", trackIDs: [songs[0].id])
        let playlistID = try XCTUnwrap(state.manualPlaylists.first?.id)

        weak var weakFolderUM: UndoManager?
        func registerFolderMove() async {
            let um = UndoManager()
            weakFolderUM = um
            um.groupsByEvent = false
            um.beginUndoGrouping()
            state.undoManager = um
            await state.moveManualPlaylist(id: playlistID, toFolder: folderID)
            um.endUndoGrouping()
            state.undoManager = nil
            XCTAssertTrue(um.canUndo)
        }
        await registerFolderMove()
        let isFolderGone = await eventually { weakFolderUM == nil }
        XCTAssertTrue(isFolderGone, "registerFolderUndo must not strongly retain UndoManager")

        weak var weakSkipUM: UndoManager?
        func registerSkipToggle() async {
            let um = UndoManager()
            weakSkipUM = um
            um.groupsByEvent = false
            um.beginUndoGrouping()
            state.undoManager = um
            await state.setTracksSkippedInAutomation(trackIDs: [songs[0].id], isSkipped: true)
            um.endUndoGrouping()
            state.undoManager = nil
            XCTAssertTrue(um.canUndo)
        }
        await registerSkipToggle()
        let isSkipGone = await eventually { weakSkipUM == nil }
        XCTAssertTrue(isSkipGone, "registerSkipInAutomationUndo must not strongly retain UndoManager")

        state.preferences.tagWritePolicy = .canWriteTags
        weak var weakMoveUM: UndoManager?
        func registerFileMove() async throws {
            let um = UndoManager()
            weakMoveUM = um
            um.groupsByEvent = false
            um.beginUndoGrouping()
            let move = FileMoveRecord(
                trackID: songs[0].id,
                sourcePath: songs[0].filePath,
                destinationPath: songs[0].filePath + ".moved.flac"
            )
            _ = try await state.executeFileOrganization(
                moves: [move],
                removeEmptySourceDirs: false,
                undoIn: um,
                moveExecutor: { moves, _, _ in moves }
            )
            um.endUndoGrouping()
            XCTAssertTrue(um.canUndo)
        }
        try await registerFileMove()
        let isMoveGone = await eventually { weakMoveUM == nil }
        XCTAssertTrue(isMoveGone, "registerFileMoveUndo must not strongly retain UndoManager")
    }

    #if os(macOS)
    func testAudioUnitEditorWindowReleasesPanelAndObserverOnClose() async throws {
        let state = try await makeState()
        let descriptor = AudioUnitComponentDescriptor(
            componentType: 0x61756678,
            componentSubType: 0x6761696e,
            componentManufacturer: 0x6170706c,
            name: "Test Gain",
            manufacturerName: "Test"
        )
        let slot = AudioUnitChainSlot(descriptor: descriptor)
        state.audioUnitSlots = [slot]
        defer { state.closeAudioUnitEditorWindow(slotID: slot.id) }

        // 1. User-initiated close (panel.close()) must clear both window entry and NotificationCenter observer.
        state.openAudioUnitEditorWindow(slotID: slot.id)
        let firstPanel = try XCTUnwrap(state.audioUnitEditorWindows[slot.id] as? NSWindow)
        XCTAssertTrue(state.hasAudioUnitEditorCloseObserver(slotID: slot.id))

        firstPanel.close()
        XCTAssertNil(state.audioUnitEditorWindows[slot.id], "Closing AU editor panel must remove window entry")
        XCTAssertFalse(state.hasAudioUnitEditorCloseObserver(slotID: slot.id), "Closing AU editor panel must remove willCloseNotification observer")

        // 2. Programmatic close (closeAudioUnitEditorWindow) must also clear both window entry and observer.
        state.openAudioUnitEditorWindow(slotID: slot.id)
        XCTAssertNotNil(state.audioUnitEditorWindows[slot.id])
        XCTAssertTrue(state.hasAudioUnitEditorCloseObserver(slotID: slot.id))

        state.closeAudioUnitEditorWindow(slotID: slot.id)
        XCTAssertNil(state.audioUnitEditorWindows[slot.id])
        XCTAssertFalse(state.hasAudioUnitEditorCloseObserver(slotID: slot.id))
    }
    #endif

    func testAlbumGridViewModelSkipsRedundantEditionMapsWhenCollapseEditionsOff() async throws {
        let state = try await makeState()
        let tracks = [
            Track(
                filePath: "/m/miles/kob-cd/01.flac",
                format: .flac,
                sampleRate: 44_100,
                bitDepth: 16,
                isLossless: true,
                title: "So What",
                artists: ["Miles Davis"],
                album: "Kind of Blue",
                albumArtists: ["Miles Davis"],
                trackNumber: 1,
                discNumber: 1
            ),
            Track(
                filePath: "/m/miles/kob-remaster/01.flac",
                format: .flac,
                sampleRate: 96_000,
                bitDepth: 24,
                isLossless: true,
                title: "So What",
                artists: ["Miles Davis"],
                album: "Kind of Blue (2013 Remaster)",
                albumArtists: ["Miles Davis"],
                trackNumber: 1,
                discNumber: 1
            ),
            Track(
                filePath: "/m/brubeck/timeout/01.flac",
                format: .flac,
                sampleRate: 44_100,
                bitDepth: 16,
                isLossless: true,
                title: "Take Five",
                artists: ["Dave Brubeck"],
                album: "Time Out",
                albumArtists: ["Dave Brubeck"],
                trackNumber: 1,
                discNumber: 1
            )
        ]
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()

        let vm = AlbumGridViewModel()
        await vm.loadNow(appState: state, query: AlbumGridQueryState())

        // Default collapseEditions == false: zero-copy displayedAlbums & empty edition maps
        XCTAssertFalse(vm.collapseEditions)
        XCTAssertEqual(vm.displayedAlbums, vm.albums)
        XCTAssertEqual(vm.displayedAlbums.count, 3)
        XCTAssertTrue(vm.displayedAlbumEntries.isEmpty)
        XCTAssertTrue(vm.displayedEditionsByID.isEmpty)
        XCTAssertTrue(vm.displayedGroupKeyByID.isEmpty)
        for album in vm.displayedAlbums {
            let info = vm.editionsInfo(for: album)
            XCTAssertEqual(info.groupKey, album.id)
            XCTAssertEqual(info.editions, [album])
        }

        // collapseEditions == true: only multi-edition groups are stored in lookup dictionaries
        vm.setCollapseEditions(true)
        XCTAssertEqual(vm.displayedAlbums.count, 2)
        XCTAssertEqual(vm.displayedEditionsByID.count, 1)
        XCTAssertEqual(vm.displayedGroupKeyByID.count, 1)

        let kobPrimary = try XCTUnwrap(vm.displayedAlbums.first(where: { $0.album.hasPrefix("Kind of Blue") }))
        let kobInfo = vm.editionsInfo(for: kobPrimary)
        XCTAssertEqual(kobInfo.editions.count, 2)

        let timeOut = try XCTUnwrap(vm.displayedAlbums.first(where: { $0.album == "Time Out" }))
        let timeOutInfo = vm.editionsInfo(for: timeOut)
        XCTAssertEqual(timeOutInfo.groupKey, timeOut.id)
        XCTAssertEqual(timeOutInfo.editions, [timeOut])

        // Switching back to collapseEditions == false clears all edition maps cleanly
        vm.setCollapseEditions(false)
        XCTAssertEqual(vm.displayedAlbums, vm.albums)
        XCTAssertTrue(vm.displayedAlbumEntries.isEmpty)
        XCTAssertTrue(vm.displayedEditionsByID.isEmpty)
        XCTAssertTrue(vm.displayedGroupKeyByID.isEmpty)
    }
}
