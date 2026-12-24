import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

/// Music folders that were read only in part, came back late or may not be read.
@MainActor
final class FolderFaultTests: XCTestCase {
    private func folders(songs: Int = 2) throws -> (app: URL, music: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepFolderFaults-\(UUID().uuidString)", isDirectory: true).standardizedFileURL
        let app = root.appendingPathComponent("App", isDirectory: true), music = root.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        for number in 0..<songs {
            try TestFixtures.writeTaggedWAV(to: music.appendingPathComponent("song\(number).wav"), title: "Song \(number)")
        }
        return (app, music)
    }

    private func start(_ app: URL) async -> AppState {
        let state = AppState(appDataDirectory: app, inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        let database = state.database
        addTeardownBlock { database.closeSynchronously() }
        return state
    }

    // MARK: - R-61

    func testAFirstScanEndedByQuitGoesOnAtTheNextStart() async throws {
        let (app, music) = try folders()
        let before = await start(app)
        // What is left when SonoKeep is closed during the first scan: the folder is known, its scan never ended.
        try await before.database.upsertSource(LibrarySource(name: "Music", rootPath: music.path))
        await before.waitForPendingSavesForTesting()
        before.database.closeSynchronously()

        let after = await start(app)
        let isRead = await eventually { after.sources.first?.lastScanDate != nil && after.allTracks.count == 2 }
        XCTAssertTrue(isRead, "\(after.allTracks.count) songs, \(after.sources.count) folders")
    }

    func testChoosingAFolderAgainScansTheOneThatIsThere() async throws {
        let (app, music) = try folders()
        let state = await start(app)
        let known = LibrarySource(name: "My Music", rootPath: music.path, watchEnabled: false)
        try await state.database.upsertSource(known)
        await state.addSource(url: music)
        XCTAssertEqual(state.sources.map(\.id), [known.id])
        XCTAssertEqual(state.sources.first?.name, "My Music")
        XCTAssertEqual(state.sources.first?.watchEnabled, false)
        XCTAssertNotNil(state.sources.first?.lastScanDate)
        XCTAssertEqual(state.allTracks.count, 2)
        XCTAssertTrue(state.allTracks.allSatisfy { $0.sourceID == known.id })
        XCTAssertNotEqual(state.toast?.isError, true)
    }

    // MARK: - R-41

    func testADriveConnectedWhileAnotherOneIsAskedIsNotMarkedAsAway() async throws {
        let (app, music) = try folders(songs: 0)
        let state = await start(app)
        let early = LibrarySource(name: "Early", rootPath: music.appendingPathComponent("Early").path, watchEnabled: false, lastScanDate: Date())
        let slow = LibrarySource(name: "Slow", rootPath: music.appendingPathComponent("Slow").path, watchEnabled: false, lastScanDate: Date())
        for source in [early, slow] { try await state.database.upsertSource(source) }
        state.sources = [early, slow]
        // Neither is there. The first one is connected while the second one is asked.
        state.onDriveAskedForTesting = { id in
            if id == slow.id { try? FileManager.default.createDirectory(atPath: early.rootPath, withIntermediateDirectories: true) }
        }
        state.startFolderWatchers()
        let isAway = await eventually { state.sources.first { $0.id == slow.id }?.isOnline == false }
        XCTAssertTrue(isAway)
        XCTAssertEqual(state.sources.first { $0.id == early.id }?.isOnline, true)
    }
}
