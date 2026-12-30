import AppKit
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// Music on a drive that is renamed, replaced by another one or connected at another place.
@MainActor
final class DriveJourneyTests: XCTestCase {
    private var root: URL!
    private var state: AppState!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepDriveJourney-\(UUID().uuidString)", isDirectory: true).standardizedFileURL
        let app = root.appendingPathComponent("App", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        state = AppState(appDataDirectory: app, inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
    }

    override func tearDown() async throws {
        state.folderWatcher.stopAll()
        await state.database.close()
        try? FileManager.default.removeItem(at: root)
    }

    /// Finder gives a connected drive a new name without taking it away, so no mount message comes.
    func testADriveRenamedInFinderIsLookedFor() {
        let watcher = FolderWatcher()
        let heard = expectation(description: "The drive at its new place")
        heard.assertForOverFulfill = false
        watcher.onEvent = { event in
            if case .volumeMounted = event { heard.fulfill() }
        }
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.didRenameVolumeNotification, object: NSWorkspace.shared,
            userInfo: [
                NSWorkspace.volumeURLUserInfoKey: URL(fileURLWithPath: "/"),
                NSWorkspace.oldVolumeURLUserInfoKey: URL(fileURLWithPath: "/Volumes/Old Name"),
            ]
        )
        wait(for: [heard], timeout: 5)
        watcher.stopAll()
    }

    func testAShareUnderANumberIsTheSamePlace() {
        XCTAssertTrue(FolderWatcher.isSamePlace("/Volumes/Music-1", as: "/Volumes/Music"))
        XCTAssertTrue(FolderWatcher.isSamePlace("/Volumes/Music", as: "/Volumes/Music-2"))
        XCTAssertFalse(FolderWatcher.isSamePlace("/Volumes/Films", as: "/Volumes/Music"))
        XCTAssertFalse(FolderWatcher.isSamePlace("/Volumes/Music1", as: "/Volumes/Music"))
        XCTAssertFalse(FolderWatcher.isSamePlace("/Volumes/Music", as: "0A81F3B1-51D9-3335-B3E3-169C3640360D"))
        XCTAssertFalse(FolderWatcher.isSamePlace("/Volumes/Music", as: nil))
    }

    /// Copied to a larger drive that has the name of the old one.
    func testAnotherDriveWithTheSameNameSaysWhatToDo() async throws {
        let song = root.appendingPathComponent("Music/a.wav")
        try FileManager.default.createDirectory(at: song.deletingLastPathComponent(), withIntermediateDirectories: true)
        try TestFixtures.writeTaggedWAV(to: song, title: "A", durationSeconds: 0.1)
        let folder = root.appendingPathComponent("Music")
        var source = LibrarySource(name: "Music", rootPath: folder.path, watchEnabled: false, lastScanDate: Date())
        try await state.database.upsertSource(source)
        state.sources = try await state.database.fetchSources()
        await state.scanSource(source)
        let scanned = try await state.database.fetchAllTracks()
        let row = try XCTUnwrap(scanned.first)
        await state.setTrackRating(trackID: row.id, rating: 80)
        source.volumeUUID = "0A81F3B1-51D9-3335-B3E3-169C3640360D"
        source.isOnline = false
        try await state.database.upsertSource(source)
        state.sources = try await state.database.fetchSources()

        await state.handleFileWatchEvent(.volumeMounted(volumeUUID: "ANOTHER", mountPath: root.path))
        XCTAssertEqual(state.toast?.title, "Music Folder Not Connected")
        XCTAssertEqual(state.sources.map(\.isOnline), [false])

        let away = try XCTUnwrap(state.sources.first)
        await state.reconnectSource(away, to: folder)
        XCTAssertEqual(state.sources.map(\.isOnline), [true])
        let back = try await state.database.fetchAllTracks()
        XCTAssertEqual(back.map(\.id), [row.id])
        XCTAssertEqual(back.map(\.rating), [80])
        XCTAssertEqual(back.map(\.isOffline), [false])
    }
}
