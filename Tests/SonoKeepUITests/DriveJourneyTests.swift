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

    /// The copy has the time of the original.
    private func copyLikeFinder(_ old: URL, to new: URL) throws {
        let fm = FileManager.default
        try fm.copyItem(at: old, to: new)
        for name in try fm.subpathsOfDirectory(atPath: root.path) where URL(fileURLWithPath: name, relativeTo: root).path.hasPrefix(new.path) {
            let copy = root.appendingPathComponent(name).path, original = old.path + copy.dropFirst(new.path.count)
            guard let time = try fm.attributesOfItem(atPath: original)[.modificationDate] else { continue }
            try fm.setAttributes([.modificationDate: time], ofItemAtPath: copy)
        }
    }

    /// Finder gives a connected drive a new name without taking it away, so no mount message comes.
    func testADriveRenamedInFinderIsLookedFor() {
        let watcher = FolderWatcher()
        final class Heard: @unchecked Sendable { var mounts = 0 }
        let heard = Heard()
        // The message comes on the thread that posts it.
        watcher.onEvent = { event in
            if case .volumeMounted = event { heard.mounts += 1 }
        }
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.didRenameVolumeNotification, object: NSWorkspace.shared,
            userInfo: [
                NSWorkspace.volumeURLUserInfoKey: URL(fileURLWithPath: "/"),
                NSWorkspace.oldVolumeURLUserInfoKey: URL(fileURLWithPath: "/Volumes/Old Name"),
            ]
        )
        XCTAssertEqual(heard.mounts, 1)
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

    /// The new drive was added as a folder of its own, and then the old one was removed with its songs.
    func testRemovingAnOldDriveLeavesItsStarsToTheCopies() async throws {
        var sources: [LibrarySource] = []
        let time = Date(timeIntervalSince1970: 1_600_000_000)
        for name in ["Old", "New"] {
            let folder = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let song = folder.appendingPathComponent("a.wav")
            try TestFixtures.writeTaggedWAV(to: song, title: "A", durationSeconds: 0.1)
            try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: song.path)
            let source = LibrarySource(name: name, rootPath: folder.path, watchEnabled: false, lastScanDate: Date())
            try await state.database.upsertSource(source)
            state.sources = try await state.database.fetchSources()
            await state.scanSource(source)
            sources.append(source)
            if name == "Old" {
                let rows = try await state.database.fetchAllTracks()
                let row = try XCTUnwrap(rows.first)
                await state.setTrackRating(trackID: row.id, rating: 80)
                try await state.database.upsertManualPlaylist(ManualPlaylist(name: "Party", trackIDs: [row.id]))
                try FileManager.default.removeItem(at: folder)
                await state.scanSource(source)
                XCTAssertEqual(state.sources.map(\.isOnline), [false])
            }
        }
        let old = try XCTUnwrap(state.sources.first { $0.id == sources[0].id })
        await state.removeSource(old, deleteTracks: true)
        let left = try await state.database.fetchAllTracks()
        XCTAssertEqual(left.map(\.filePath), [root.appendingPathComponent("New/a.wav").path])
        XCTAssertEqual(left.map(\.rating), [80])
        let playlists = try await state.database.fetchManualPlaylists()
        XCTAssertEqual(playlists.first { $0.name == "Party" }?.trackIDs, left.map(\.id))
    }

    /// One start without the drive a library lies on opened the main library at every start from then on.
    func testALibraryOnADriveThatIsAwayIsTriedAgain() async throws {
        let app = root.appendingPathComponent("Other App", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let main = LibraryCatalogEntry(name: "Main Library", directoryPath: app.path)
        let away = LibraryCatalogEntry(name: "Archive", directoryPath: "/Volumes/SonoKeep Test Drive That Is Away/Archive")
        let catalog = app.appendingPathComponent("libraries.json")
        try JSONEncoder().encode(LibraryCatalogDocument(version: 1, activeLibraryID: away.id, entries: [main, away])).write(to: catalog)

        let other = AppState(appDataDirectory: app, inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await other.ensureBootstrapped()
        XCTAssertEqual(other.activeLibraryEntry?.id, main.id)
        XCTAssertNotNil(other.librarySwitchRecoveryError)
        other.persistLibraryCatalog()
        let saved = try JSONDecoder().decode(LibraryCatalogDocument.self, from: Data(contentsOf: catalog))
        XCTAssertEqual(saved.activeLibraryID, away.id)
        other.folderWatcher.stopAll()
        await other.database.close()
    }

    /// Until the next start nothing in it played, and Rescan said that the drive is disconnected.
    func testAMusicFolderRenamedWhileSonoKeepIsOpenGoesOn() async throws {
        let old = root.appendingPathComponent("Music"), new = root.appendingPathComponent("Musik")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try TestFixtures.writeTaggedWAV(to: old.appendingPathComponent("a.wav"), title: "A", durationSeconds: 0.1)
        guard let bookmark = try? old.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) else {
            throw XCTSkip("Bookmarks are not available here")
        }
        let source = LibrarySource(name: "Music", rootPath: old.path, watchEnabled: false, lastScanDate: Date(), bookmarkData: bookmark)
        try await state.database.upsertSource(source)
        state.sources = try await state.database.fetchSources()
        await state.scanSource(source)
        let scanned = try await state.database.fetchAllTracks()
        let row = try XCTUnwrap(scanned.first)
        await state.setTrackRating(trackID: row.id, rating: 80)
        try FileManager.default.moveItem(at: old, to: new)

        await state.handleFileWatchEvent(.directoryRemoved(url: old, sourceID: source.id))
        let known = try await state.database.fetchAllTracks()
        XCTAssertEqual(known.map(\.id), [row.id])
        XCTAssertEqual(known.map(\.filePath), [new.appendingPathComponent("a.wav").path])
        XCTAssertEqual(known.map(\.isOffline), [false])
        XCTAssertEqual(known.map(\.rating), [80])
        XCTAssertEqual(state.sources.map(\.isOnline), [true])
    }

    func testAFolderThatIsNotWatchedStaysSoWhenItsServerIsBack() async throws {
        for isWatched in [true, false] {
            let folder = root.appendingPathComponent("Server \(isWatched)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let source = LibrarySource(
                name: "Server", rootPath: folder.path, isNetwork: true, isOnline: false, watchEnabled: isWatched, lastScanDate: Date()
            )
            try await state.database.upsertSource(source)
            state.sources = try await state.database.fetchSources()
            await state.handleFileWatchEvent(.volumeMounted(volumeUUID: "SERVER", mountPath: folder.path))
            XCTAssertEqual(state.sources.first { $0.id == source.id }?.isOnline, true)
            XCTAssertEqual(state.folderWatcher.isNetworkPollingActive(for: source.id), isWatched)
        }
    }

    /// On a server the new name of a folder only shows as files that are gone and files that are new.
    func testAnAlbumWithACueSheetRenamedByAnotherComputerKeepsItsStars() async throws {
        let share = root.appendingPathComponent("Share"), old = share.appendingPathComponent("Old")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try TestFixtures.writeTaggedWAV(to: old.appendingPathComponent("album.wav"), title: "Album", durationSeconds: 2)
        let sheet = """
        PERFORMER "Band"
        TITLE "Album"
        FILE "album.wav" WAVE
          TRACK 01 AUDIO
            TITLE "One"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Two"
            INDEX 01 00:01:00
        """
        try sheet.write(to: old.appendingPathComponent("album.cue"), atomically: true, encoding: .utf8)
        let source = LibrarySource(name: "Share", rootPath: share.path, watchEnabled: false, lastScanDate: Date())
        try await state.database.upsertSource(source)
        state.sources = try await state.database.fetchSources()
        await state.scanSource(source)
        let scanned = try await state.database.fetchAllTracks()
        XCTAssertEqual(Set(scanned.map(\.title)), ["One", "Two"])
        for row in scanned { await state.setTrackRating(trackID: row.id, rating: 80) }

        let before = FolderWatcher.snapshotSource(source)
        try FileManager.default.moveItem(at: old, to: share.appendingPathComponent("New"))
        let after = FolderWatcher.snapshotSource(source)
        for event in FolderWatcher.diffSnapshots(previous: before, current: after, sourceID: source.id) {
            await state.handleFileWatchEvent(event)
        }
        let songs = try await state.database.fetchAllTracks()
        XCTAssertEqual(Set(songs.map(\.id)), Set(scanned.map(\.id)))
        XCTAssertEqual(songs.map(\.rating), [80, 80])
        XCTAssertEqual(songs.map(\.isOffline), [false, false])
        XCTAssertTrue(songs.allSatisfy { $0.filePath.hasSuffix("/New/album.wav") })
    }

    /// Copied to the new drive, then deleted on the old one, and SonoKeep only sees that at the next scan.
    func testASongMovedToAnotherDriveUnseenTakesItsStarsAlong() async throws {
        var sources: [LibrarySource] = []
        for name in ["One", "Two"] {
            let folder = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            sources.append(LibrarySource(name: name, rootPath: folder.path, watchEnabled: false, lastScanDate: Date()))
            try await state.database.upsertSource(sources[sources.count - 1])
        }
        state.sources = try await state.database.fetchSources()
        let old = root.appendingPathComponent("One/a.wav"), new = root.appendingPathComponent("Two/a.wav")
        try TestFixtures.writeTaggedWAV(to: old, title: "A", durationSeconds: 0.1)
        try TestFixtures.writeTaggedWAV(to: root.appendingPathComponent("One/b.wav"), title: "B", durationSeconds: 0.2)
        await state.scanSource(sources[0])
        let scanned = try await state.database.fetchAllTracks()
        for row in scanned { await state.setTrackRating(trackID: row.id, rating: 80) }
        try copyLikeFinder(old, to: new)
        await state.scanSource(sources[1])
        try FileManager.default.removeItem(at: old)
        await state.scanSource(sources[0])

        let left = try await state.database.fetchAllTracks()
        XCTAssertEqual(Set(left.map(\.filePath)), [new.path, root.appendingPathComponent("One/b.wav").path])
        XCTAssertEqual(left.map(\.rating), [80, 80])
        XCTAssertEqual(left.map(\.isOffline), [false, false])
        XCTAssertEqual(Set(state.allTracks.map(\.id)), Set(left.map(\.id)))
    }

    /// The folder was removed, its songs stayed. A song deleted before it is added again looked as if it could play for good.
    func testASongDeletedBeforeItsFolderIsAddedAgainIsShownAsMissing() async throws {
        let folder = root.appendingPathComponent("Music")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for title in ["A", "B"] {
            try TestFixtures.writeTaggedWAV(to: folder.appendingPathComponent("\(title).wav"), title: title, durationSeconds: title == "A" ? 0.1 : 0.2)
        }
        await state.addSource(url: folder)
        let source = try XCTUnwrap(state.sources.first)
        await state.removeSource(source, deleteTracks: false)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("B.wav"))
        await state.addSource(url: folder)

        let rows = try await state.database.fetchAllTracks().sorted { $0.title < $1.title }
        XCTAssertEqual(rows.map(\.title), ["A", "B"])
        XCTAssertEqual(rows.map(\.isOffline), [false, true])
        XCTAssertEqual(rows.first?.sourceID, state.sources.first?.id)
    }

    /// Finder copies the album to the other drive and then deletes it on the first one.
    func testAnAlbumWithACueSheetMovedToAnotherDriveKeepsItsStars() async throws {
        var sources: [LibrarySource] = []
        for name in ["One", "Two"] {
            let folder = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            sources.append(LibrarySource(name: name, rootPath: folder.path, watchEnabled: false, lastScanDate: Date()))
            try await state.database.upsertSource(sources[sources.count - 1])
        }
        state.sources = try await state.database.fetchSources()
        let old = root.appendingPathComponent("One/Album"), new = root.appendingPathComponent("Two/Album")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try TestFixtures.writeTaggedWAV(to: old.appendingPathComponent("album.wav"), title: "Album", durationSeconds: 2)
        let sheet = """
        PERFORMER "Band"
        TITLE "Album"
        FILE "album.wav" WAVE
          TRACK 01 AUDIO
            TITLE "One"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Two"
            INDEX 01 00:01:00
        """
        try sheet.write(to: old.appendingPathComponent("album.cue"), atomically: true, encoding: .utf8)
        await state.scanSource(sources[0])
        let scanned = try await state.database.fetchAllTracks()
        for row in scanned { await state.setTrackRating(trackID: row.id, rating: row.title == "One" ? 80 : 40) }
        try copyLikeFinder(old, to: new)
        await state.scanSource(sources[1])
        try FileManager.default.removeItem(at: old)
        await state.handleFileWatchEvent(.directoryRemoved(url: old, sourceID: sources[0].id))

        let left = try await state.database.fetchAllTracks().sorted { $0.title < $1.title }
        XCTAssertEqual(left.map(\.title), ["One", "Two"])
        XCTAssertEqual(left.map(\.rating), [80, 40])
        XCTAssertEqual(left.map(\.isOffline), [false, false])
        XCTAssertEqual(Set(left.map(\.filePath)), [new.appendingPathComponent("album.wav").path])
    }
}
