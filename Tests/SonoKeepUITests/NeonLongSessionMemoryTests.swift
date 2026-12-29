#if os(macOS)
import AppKit
#endif
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

@MainActor
final class NeonLongSessionMemoryTests: XCTestCase {
    override func setUp() {
        super.setUp()
        #if os(macOS)
        _ = NSApplication.shared
        #endif
    }

    private func makePrimaryState() async throws -> AppState {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepNeonMem-\(UUID().uuidString)", isDirectory: true)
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

    // MARK: - Commit 1: Secondary window Inspector retain cycles & ToolbarName cleanup

    func testSecondaryAppStatesWithInspectorHandlersDeallocateAfterReleaseWindowViewClosures() async throws {
        let primary = try await makePrimaryState()
        var weakStates: [() -> AppState?] = []
        var weakCoordinators: [() -> InspectorTagsDraftCoordinator?] = []

        for _ in 0..<20 {
            autoreleasepool {
                let secondary = primary.makeSecondaryBrowserState()
                let coordinator = secondary.inspectorTagsDraftCoordinator

                // Simulate strong view closures that previously trapped secondary AppState in cycles.
                secondary.inspectorUnsavedTransitionHandler = { continuation in
                    _ = secondary.inspectorTab
                    continuation()
                }
                secondary.pendingInspectorGuardedAction = {
                    _ = secondary.showInspector
                }
                coordinator.applyHandler = { _ in
                    _ = secondary.inspectorTab
                    return .committed(true)
                }
                coordinator.discardHandler = {
                    _ = secondary.inspectorTab
                }
                coordinator.buildCommitPayload = {
                    _ = secondary.tracksByID.count
                    return nil
                }
                coordinator.currentDraft = {
                    _ = secondary.tracksByID.count
                    return nil
                }
                secondary.activeCoverPreviewOnApplied = {
                    _ = secondary.libraryDataRevision
                }
                secondary.toastActionHandler = {
                    _ = secondary.toast
                }

                weakStates.append { [weak secondary] in secondary }
                weakCoordinators.append { [weak coordinator] in coordinator }

                secondary.releaseWindowViewClosures()
            }
        }

        let leakedStates = weakStates.filter { $0() != nil }.count
        let leakedCoordinators = weakCoordinators.filter { $0() != nil }.count
        XCTAssertEqual(leakedStates, 0, "Expected 0/20 leaked secondary AppState instances")
        XCTAssertEqual(leakedCoordinators, 0, "Expected 0/20 leaked InspectorTagsDraftCoordinator instances")
        XCTAssertTrue(primary.secondaryWindowStates.allObjects.isEmpty)
    }

    func testSecondaryToolbarNamesRemoveDefaultsKeysOnDeinitPreservingMain() throws {
        let suite = "SonoKeepNeonToolbarMem-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefix = "NSToolbar Configuration "
        let mainKey = prefix + ToolbarName.main
        defaults.set(["TB Display Mode": 2], forKey: mainKey)

        var createdSecondary = 0
        while createdSecondary < 50 {
            autoreleasepool {
                let name = ToolbarName(defaults: defaults)
                if name.value != ToolbarName.main {
                    createdSecondary += 1
                    XCTAssertNotNil(defaults.dictionary(forKey: prefix + name.value))
                }
            }
        }

        let remainingSecondaryKeys = defaults.dictionaryRepresentation().keys.filter {
            $0.hasPrefix("NSToolbar Configuration") && !$0.hasSuffix(ToolbarName.main)
        }
        XCTAssertEqual(remainingSecondaryKeys.count, 0, "Secondary toolbar defaults keys should be removed on deinit")
        XCTAssertEqual(defaults.dictionary(forKey: mainKey)?["TB Display Mode"] as? Int, 2, "ToolbarName.main key must remain intact")
    }

    // MARK: - Commit 2: UndoManager retain cycle, dead marks/callbacks & queue snapshot history

    func testLastFMRegisterPlayCountUndoDoesNotRetainUndoManager() async throws {
        let state = try await makePrimaryState()
        var weakManagers: [() -> UndoManager?] = []

        for _ in 0..<20 {
            autoreleasepool {
                let um = UndoManager()
                um.groupsByEvent = false
                um.beginUndoGrouping()
                state.registerPlayCountUndo(
                    [PlayCountChange(trackID: UUID(), addedPlays: 3, gaveHeart: true)],
                    isApplied: true,
                    on: um
                )
                um.endUndoGrouping()
                weakManagers.append { [weak um] in um }
            }
        }

        let leaked = weakManagers.filter { $0() != nil }.count
        XCTAssertEqual(leaked, 0, "Expected 0/20 leaked UndoManager instances after LastFM play-count undo registration")
    }

    func testEphemeralUndoManagersPruneDeadUndoMarksAndCallbacks() async throws {
        let state = try await makePrimaryState()
        let primaryUM = UndoManager()
        primaryUM.groupsByEvent = false

        for i in 0..<20 {
            autoreleasepool {
                let ephemeralUM = UndoManager()
                ephemeralUM.groupsByEvent = false
                let tx = TagEditTransaction(operationName: "Edit \(i)")
                ephemeralUM.beginUndoGrouping()
                state.registerTagCommitUndo(
                    transaction: tx,
                    redoTracks: [],
                    operationName: tx.operationName,
                    artworkEdits: [:],
                    on: ephemeralUM
                )
                ephemeralUM.endUndoGrouping()
                state.pendingAfterRestoreCallbacks[tx.id] = {}
            }
        }

        state.trackRegisteredUndoManager(primaryUM)
        XCTAssertTrue(state.undoMarkByTransaction.isEmpty, "Dead ephemeral UndoManager marks must be pruned")
        XCTAssertTrue(state.pendingAfterRestoreCallbacks.isEmpty, "Dead ephemeral UndoManager restore callbacks must be pruned")
    }

    func testRecordQueueReplacementUndoStripsHistory() async throws {
        let state = try await makePrimaryState()
        let trackA = UUID()
        let trackB = UUID()
        let history = (0..<50).map { i in
            PlayHistoryEntry(
                trackID: UUID(),
                trackTitle: "Song \(i)",
                artistDisplay: "Artist",
                album: "Album",
                playedAt: Date(),
                durationPlayedSeconds: 180,
                completed: true
            )
        }
        let previous = PlayQueueSnapshot(
            queue: [trackA, trackB],
            originalOrder: [trackA, trackB],
            currentIndex: 0,
            history: history
        )

        state.recordQueueReplacementUndoIfNeeded(previous: previous, previousTime: 42, wasPlaying: true)
        let saved = try XCTUnwrap(state.lastReplacedQueueSnapshot)
        XCTAssertEqual(saved.queueSnapshot.queue, [trackA, trackB])
        XCTAssertTrue(saved.queueSnapshot.history.isEmpty, "Queue replacement undo snapshot must strip history")
    }
}
