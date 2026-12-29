import AppKit
import Foundation
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

@MainActor
final class CoordinatorLifetimeSafetyTests: XCTestCase {

    private func makeTempDirectory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepCoordinatorLifetime-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func makeTestAppState(in folder: URL) async -> AppState {
        let state = AppState(
            appDataDirectory: folder.appendingPathComponent("Data"),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        return state
    }

    private func waitForDeallocation(_ weakState: () -> AppState?) async {
        for _ in 0..<40 where weakState() != nil {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    func testListeningFlightCoordinatorSurvivesAppStateDeallocationWithoutTrapping() async throws {
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        var strongState: AppState? = await makeTestAppState(in: folder)
        weak var weakState = strongState

        let coordinator = try XCTUnwrap(strongState?.listeningFlight)
        XCTAssertNotNil(coordinator.state)

        // Release AppState while the coordinator remains strongly retained.
        strongState = nil
        await waitForDeallocation { weakState }

        XCTAssertNil(weakState)
        XCTAssertNil(coordinator.state)

        // Every lifecycle method must tolerate a deallocated AppState without trapping.
        await coordinator.start()
        coordinator.pause()
        coordinator.seek(1.5)
        let kept = await coordinator.keep()
        XCTAssertFalse(kept)
        coordinator.cancel()
        XCTAssertEqual(coordinator.phase, .idle)
    }

    func testListeningFlightCoordinatorCancelsInFlightWorkOnStateReleaseAndDeinit() async throws {
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        var strongState: AppState? = await makeTestAppState(in: folder)
        weak var weakState = strongState
        var coordinator: MacListeningFlightCoordinator? = strongState?.listeningFlight
        weak var weakCoordinator = coordinator

        let inFlight = Task { @MainActor [weak coordinator] in
            await coordinator?.start()
        }

        // Release AppState while start() is in flight, then cancel and release coordinator.
        strongState = nil
        coordinator?.cancel()
        coordinator = nil

        await inFlight.value
        await waitForDeallocation { weakState }

        XCTAssertNil(weakState)
        XCTAssertNil(weakCoordinator)
    }

    func testMusicWorkspaceSurvivesAppStateDeallocationWithoutTrapping() async throws {
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        var strongState: AppState? = await makeTestAppState(in: folder)
        weak var weakState = strongState

        let workspace = try XCTUnwrap(strongState?.musicWorkspace)
        let liveLibraryID = workspace.libraryID
        workspace.show(.init(surface: .map, selection: nil))
        XCTAssertEqual(workspace.stack.count, 1)
        XCTAssertNotNil(workspace.state)
        XCTAssertNotNil(workspace.lease)

        // Release AppState while the workspace remains retained.
        strongState = nil
        await waitForDeallocation { weakState }

        XCTAssertNil(weakState)
        XCTAssertNil(workspace.state)
        XCTAssertNil(workspace.lease)
        XCTAssertNotEqual(workspace.libraryID, liveLibraryID)

        // Synchronous workspace operations must no-op or clean up safely instead of trapping.
        workspace.show(.init(surface: .bench, selection: nil))
        workspace.navigate(.lines)
        workspace.select(UUID())
        workspace.stopPreview()
        workspace.close()
        XCTAssertTrue(workspace.stack.isEmpty)

        // Async operations must reject with MusicWorkspaceError.unavailable instead of trapping.
        let selection = MusicSelection(libraryID: liveLibraryID, trackID: UUID())
        var auditionThrew = false
        do {
            try await workspace.audition(selection)
        } catch {
            auditionThrew = true
        }
        XCTAssertTrue(auditionThrew)

        var commitThrew = false
        do {
            try await workspace.commit(RouteDraft(orderedIDs: [UUID()]), action: .append)
        } catch {
            commitThrew = true
        }
        XCTAssertTrue(commitThrew)
    }

    func testMusicWorkspaceAuditionDuringAppStateReleaseDoesNotTrap() async throws {
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        var strongState: AppState? = await makeTestAppState(in: folder)
        weak var weakState = strongState

        let workspace = try XCTUnwrap(strongState?.musicWorkspace)
        let selection = MusicSelection(libraryID: workspace.libraryID, trackID: UUID())

        let auditionTask = Task { @MainActor () -> Bool in
            do {
                try await workspace.audition(selection)
                return false
            } catch {
                return true
            }
        }

        // Release AppState immediately while audition(_:) is running across await boundaries.
        strongState = nil
        let rejected = await auditionTask.value
        await waitForDeallocation { weakState }

        XCTAssertTrue(rejected)
        XCTAssertNil(weakState)
        XCTAssertNil(workspace.state)
    }

    func testRapidComparisonClicksDoNotCancelInFlightStartOrShowCancellationError() async throws {
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let state = await makeTestAppState(in: folder)
        let coordinator = state.listeningFlight
        await coordinator.prepare()
        XCTAssertEqual(coordinator.phase, .ready)
        XCTAssertTrue(coordinator.comparing)

        // A cancelled start must clear `starting` without showing an error message.
        let cancelledStart = Task { @MainActor in
            await coordinator.start()
        }
        cancelledStart.cancel()
        await cancelledStart.value
        XCTAssertNil(coordinator.message)
        XCTAssertFalse(coordinator.starting)

        // While a comparison start is already in flight (`starting == true`), clicking the other
        // comparison track (0 or 4) must switch `index` without cancelling the running start task.
        let inFlight = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
        }
        defer { inFlight.cancel() }
        coordinator.startTask = inFlight
        coordinator.starting = true

        coordinator.select(4, play: true)
        XCTAssertEqual(coordinator.index, 4)
        XCTAssertFalse(inFlight.isCancelled)

        coordinator.select(0, play: true)
        XCTAssertEqual(coordinator.index, 0)
        XCTAssertFalse(inFlight.isCancelled)

        coordinator.starting = false
        coordinator.cancel()
    }
}
