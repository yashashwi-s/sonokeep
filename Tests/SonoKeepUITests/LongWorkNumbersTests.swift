import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// Moves, their undo, the Inbox and the imports say how far they are, end at the total, and Stop leaves everything as it was.
@MainActor
final class LongWorkNumbersTests: XCTestCase {
    private var folder: URL!
    private var state: AppState!
    private var works: [WorkCounter] = []
    private let pattern = "%album%/%title%"

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepNumbers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        state = AppState(
            appDataDirectory: folder.appendingPathComponent("Data"), inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = .canWriteTags
        works = []
        watch(stopping: false)
    }

    override func tearDown() async throws {
        state = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func watch(stopping: Bool) {
        state.runningWork.onBeginForTesting = { [weak self] work in
            self?.works.append(work)
            if stopping { work.requestStop() }
        }
    }

    private func finished(_ total: Int, _ what: String) {
        XCTAssertEqual(works.last?.count, WorkCounter.Count(done: total, total: total), what)
    }

    private func songs(_ count: Int, in name: String) throws -> [Track] {
        let place = folder.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        return try (1...count).map { number in
            let url = place.appendingPathComponent("Song \(number).wav")
            try TestFixtures.writeTaggedWAV(to: url, title: "Song \(number)", durationSeconds: 0.05)
            return Track(filePath: url.path, format: .wav, durationSeconds: 0.05, title: "Song \(number)", artists: ["A"], album: name)
        }
    }

    /// Every file below the test's folder, with what is in it.
    private func files() throws -> [String: Data] {
        var found: [String: Data] = [:]
        for name in ["Music", "Inbox", "Target"] {
            let place = folder.appendingPathComponent(name)
            for path in (try? FileManager.default.subpathsOfDirectory(atPath: place.path)) ?? [] {
                let url = place.appendingPathComponent(path)
                found["\(name)/\(path)"] = (try? Data(contentsOf: url)) ?? Data() // Folders count too.
            }
        }
        return found
    }

    private func paths() async throws -> [String] { try await state.database.fetchAllTracks().map(\.filePath).sorted() }

    func testMovingAndItsUndoCountAndCanBeStopped() async throws {
        let tracks = try songs(4, in: "Music")
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()
        let target = folder.appendingPathComponent("Target/Artist/Album", isDirectory: true)
        let moves = tracks.map {
            FileMoveRecord(trackID: $0.id, sourcePath: $0.filePath, destinationPath: target.appendingPathComponent("\($0.title).wav").path)
        }
        let filesBefore = try files(), pathsBefore = try await paths()

        watch(stopping: true)
        do {
            _ = try await state.executeFileOrganization(moves: moves, removeEmptySourceDirs: true)
            XCTFail("It was stopped")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(try files(), filesBefore)
        let pathsAfterStop = try await paths()
        XCTAssertEqual(pathsAfterStop, pathsBefore)

        watch(stopping: false)
        let moved = try await state.executeFileOrganization(moves: moves, removeEmptySourceDirs: true)
        XCTAssertEqual(moved, 4)
        finished(4, "moving")
        let filesMoved = try files(), pathsMoved = try await paths()
        XCTAssertNotEqual(filesMoved, filesBefore)

        let edit = try XCTUnwrap(state.tagTransactions.first { !$0.isRestored && $0.fileMoves.count == 4 })
        watch(stopping: true)
        let isUndoneWhenStopped = await state.restoreTagTransaction(edit)
        XCTAssertFalse(isUndoneWhenStopped)
        XCTAssertEqual(state.toast?.title, String(localized: "Stopped"))
        XCTAssertEqual(try files(), filesMoved)
        let pathsAfterStoppedUndo = try await paths()
        XCTAssertEqual(pathsAfterStoppedUndo, pathsMoved)
        XCTAssertFalse(state.isOver(edit), "It can still be undone")

        watch(stopping: false)
        let isUndone = await state.restoreTagTransaction(edit)
        XCTAssertTrue(isUndone)
        finished(4, "undoing the move")
        let pathsUndone = try await paths()
        XCTAssertEqual(pathsUndone, pathsBefore)
        for (path, bytes) in filesBefore { XCTAssertEqual(try files()[path], bytes, path) }
    }

    /// Tags that are written are not half undone, so there is no Stop for them.
    func testOnlyTheUndoOfAMoveHasAStop() async throws {
        let track = try songs(1, in: "Music")[0]
        try await state.database.upsertTracks([track])
        await state.reloadTracksFromDatabase()
        var edited = track
        edited.title = "Edited"
        _ = await state.commitTagEdits(updatedTracks: [edited], operationName: "Edit")
        let edit = try XCTUnwrap(state.tagTransactions.first)
        watch(stopping: false)
        state.runningWork.onBeginForTesting = { [weak self] work in
            self?.works.append(work)
            self?.state.runningWork.stopAll()
        }
        let isUndone = await state.restoreTagTransaction(edit)
        XCTAssertTrue(isUndone)
        XCTAssertEqual(works.last?.stopRequested, false)
        finished(1, "undoing tags")
    }

    func testReadingTheInboxCountsAndCanBeStopped() async throws {
        _ = try songs(5, in: "Inbox")
        let store = InboxSessionStore(inboxService: NewMusicInboxService()), before = try files()
        let inbox = folder.appendingPathComponent("Inbox"), music = folder.appendingPathComponent("Music")

        let work = WorkCounter()
        let found = try await store.scan([inbox], libraryRoot: music, pattern: pattern, existingTracks: [], work: work)
        XCTAssertEqual(found.albumGroups.reduce(0) { $0 + $1.tracks.count }, 5)
        XCTAssertEqual(work.count, WorkCounter.Count(done: 5, total: 5))

        let stopped = WorkCounter()
        stopped.requestStop()
        do {
            _ = try await store.scan([inbox], libraryRoot: music, pattern: pattern, existingTracks: [], work: stopped)
            XCTFail("It was stopped")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(try files(), before)
    }

    func testUndoingAFilingCountsAndIsOfferedAgainAfterStop() async throws {
        let tracks = try songs(3, in: "Inbox")
        let store = InboxSessionStore(inboxService: NewMusicInboxService()), undo = UndoManager()
        let album = InboxAlbumGroup(
            artist: "A", album: "Inbox", sourceDirectory: folder.appendingPathComponent("Inbox"),
            tracks: tracks.map {
                let url = URL(fileURLWithPath: $0.filePath)
                return InboxTrackItem(track: $0, sourceURL: url, proposedDestinationURL: url)
            }
        )
        let before = try files()
        try await store.file(
            [album], to: folder.appendingPathComponent("Music"), pattern: pattern, appState: state, undoManager: undo
        )
        let filed = try files(), pathsFiled = try await paths()
        XCTAssertEqual(pathsFiled.count, 3)

        watch(stopping: true)
        undo.undo()
        let isOfferedAgain = await eventually { undo.canUndo }
        XCTAssertTrue(isOfferedAgain, "Stopped, it is still to undo")
        XCTAssertEqual(try files(), filed)
        let pathsAfterStop = try await paths()
        XCTAssertEqual(pathsAfterStop, pathsFiled)
        XCTAssertTrue(store.canUndoFiling(in: state))

        watch(stopping: false)
        undo.undo()
        let isBack = await eventually { !store.canUndoFiling(in: self.state) && !store.isMovingFiles }
        XCTAssertTrue(isBack)
        finished(3, "undoing the filing")
        for (path, bytes) in before { XCTAssertEqual(try files()[path], bytes, path) }
        let rest = try await paths()
        XCTAssertEqual(rest, [])
    }

    // MARK: - Imports

    private func libraryXML(_ count: Int) throws -> URL {
        var tracks: [String: Any] = [:]
        for number in 1...count {
            tracks["\(number)"] = [
                "Track ID": number, "Name": "Song \(number)", "Artist": "A", "Album": "B", "Total Time": 1000, "Track Type": "File",
                "Location": "file:///Music/Song%20\(number).mp3"
            ] as [String: Any]
        }
        let root: [String: Any] = ["Major Version": 1, "Minor Version": 1, "Tracks": tracks, "Playlists": [[String: Any]]()]
        let url = folder.appendingPathComponent("Library.xml")
        try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0).write(to: url)
        return url
    }

    func testReadingAnotherLibraryCountsAndCanBeStopped() throws {
        let url = try libraryXML(250)
        for source in [ImportSourceKind.appleMusic, .musicBee] {
            let work = WorkCounter()
            let summary = try ImportWizardEngine.runDryRun(
                source: source, primaryURL: url, existingTracks: [], onProgress: { try work.count($0, of: $1) }
            )
            XCTAssertEqual(summary.addedTrackCount, 250, "\(source)")
            XCTAssertEqual(work.count, WorkCounter.Count(done: 250, total: 250), "\(source)")

            work.requestStop()
            XCTAssertThrowsError(try ImportWizardEngine.runDryRun(
                source: source, primaryURL: url, existingTracks: [], onProgress: { try work.count($0, of: $1) }
            )) { XCTAssertTrue($0 is CancellationError, "\(source): \($0)") }
        }
    }

    func testSavingAnImportCountsAndAStoppedOneSavesNothing() async throws {
        let library = try ITunesLibraryImporter.importLibrary(from: try libraryXML(250))
        let work = WorkCounter()
        do {
            // In the middle: two hundred songs are written and go again.
            _ = try await state.importLibrary(library) { done, total in
                if done == 200 { work.requestStop() }
                try work.count(done, of: total)
            }
            XCTFail("It was stopped")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(work.count, WorkCounter.Count(done: 100, total: 250, stopRequested: true))
        let none = try await paths()
        XCTAssertEqual(none, [])
        XCTAssertEqual(state.activeWriteOperationCount, 0)

        let second = WorkCounter()
        _ = try await state.importLibrary(library) { try second.count($0, of: $1) }
        XCTAssertEqual(second.count, WorkCounter.Count(done: 250, total: 250))
        let all = try await paths()
        XCTAssertEqual(all.count, 250)
    }

    func testLookingForDuplicatesEndsAtTheTotal() async throws {
        let tracks = try songs(4, in: "Music"), before = try files()
        let work = WorkCounter(total: tracks.count)
        _ = await DuplicateFinder.findDuplicatesComputingMissing(tracks: tracks, method: .exactHash, onProgress: { done, _ in work.set(done: done) })
        XCTAssertEqual(work.count, WorkCounter.Count(done: 4, total: 4))
        XCTAssertEqual(try files(), before)
    }
}
