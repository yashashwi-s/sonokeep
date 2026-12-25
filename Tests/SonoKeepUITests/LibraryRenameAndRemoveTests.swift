import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// A new name has to last, and removing a library may only ever move the folder SonoKeep made for it.
@MainActor
final class LibraryRenameAndRemoveTests: XCTestCase {
    private var folder: URL!
    private var state: AppState!
    private var leftInTrash: [URL] = []

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepLibraries-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await openState()
    }

    override func tearDown() async throws {
        await state?.database.close()
        state = nil
        for url in leftInTrash + [folder!] { try? FileManager.default.removeItem(at: url) }
        leftInTrash = []
    }

    private func openState() async {
        state = AppState(
            appDataDirectory: folder.appendingPathComponent("Data"), inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
    }

    private func relaunch() async {
        await state.database.close()
        await openState()
    }

    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    private func isListed(_ entry: LibraryCatalogEntry) -> Bool { state.libraryCatalog.contains { $0.id == entry.id } }

    // MARK: - Rename

    func testANewNameShowsInBothWindowsAndStaysAfterARelaunch() async throws {
        let main = try XCTUnwrap(state.activeLibraryEntry)
        let other = try state.createNewLibrary(name: "Other")
        let second = state.makeSecondaryBrowserState()

        XCTAssertTrue(second.renameLibrary(main, to: "  At Home "))
        XCTAssertTrue(state.renameLibrary(other, to: "Studio"))
        XCTAssertFalse(state.renameLibrary(other, to: "  "), "An empty name was taken")
        for window in [state!, second] {
            XCTAssertEqual(window.activeLibraryEntry?.name, "At Home")
            XCTAssertEqual(Set(window.libraryCatalog.map(\.name)), ["At Home", "Studio"])
        }

        await relaunch()
        XCTAssertEqual(state.activeLibraryEntry?.id, main.id)
        XCTAssertEqual(state.activeLibraryEntry?.name, "At Home")
        XCTAssertEqual(state.libraryCatalog.first { $0.id == other.id }?.name, "Studio")
        XCTAssertTrue(exists(other.directoryPath))
    }

    /// The question about the music that is playing holds the entry, and the switch writes that entry into the list.
    func testANewNameSurvivesASwitchThatWasWaitingForAnAnswer() async throws {
        let other = try state.createNewLibrary(name: "Other")
        state.pendingLibrarySwitchPrecheck = LibrarySwitchPrecheck(destination: other, isPlaybackActive: true)
        XCTAssertTrue(state.renameLibrary(other, to: "Studio"))
        let waiting = try XCTUnwrap(state.pendingLibrarySwitchPrecheck?.destination)
        let opened = await state.switchLibrary(to: waiting, stopActivePlayback: true)
        XCTAssertTrue(opened.succeeded)
        XCTAssertEqual(state.activeLibraryEntry?.name, "Studio")
    }

    // MARK: - Remove

    func testTheOpenAndTheMainLibraryStay() async throws {
        let main = try XCTUnwrap(state.activeLibraryEntry)
        let other = try state.createNewLibrary(name: "Other")
        XCTAssertNil(state.folderFate(for: main))

        let opened = await state.switchLibrary(to: other)
        XCTAssertTrue(opened.succeeded)
        for entry in [main, other] {
            XCTAssertFalse(state.canRemoveLibrary(entry))
            XCTAssertNil(try state.removeLibrary(entry, agreed: .movesFolderToTrash))
            XCTAssertTrue(isListed(entry))
            XCTAssertTrue(exists(entry.databaseFileURL.path))
        }
    }

    /// A library that was in use, with everything the app writes into its folder.
    func testOnlyItsOwnFolderGoesToTheTrashAndOpensAgainFromThere() async throws {
        let main = try XCTUnwrap(state.activeLibraryEntry)
        let song = folder.appendingPathComponent("song.flac")
        try Data("music".utf8).write(to: song)
        let neighbour = try state.createNewLibrary(name: "Neighbour")
        let other = try state.createNewLibrary(name: "Other")
        let there = await state.switchLibrary(to: other)
        XCTAssertTrue(there.succeeded)
        try await state.database.upsertTracks([
            Track(filePath: song.path, format: .flac, title: "One", artists: ["A"], album: "B")
        ])
        await state.reloadTracksFromDatabase()
        let backedUp = await state.createDatabaseBackup()
        XCTAssertTrue(backedUp)
        let edit = URL(fileURLWithPath: other.directoryPath).appendingPathComponent("TagSnapshots/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: edit, withIntermediateDirectories: true)
        for name in ["transaction.json", "snapshots.wal.jsonl", "\(UUID().uuidString).sktagbak"] {
            try Data().write(to: edit.appendingPathComponent(name))
        }
        let back = await state.switchLibrary(to: main)
        XCTAssertTrue(back.succeeded)

        XCTAssertEqual(state.folderFate(for: other), .movesFolderToTrash)
        let done = try XCTUnwrap(try state.removeLibrary(other, agreed: .movesFolderToTrash))
        XCTAssertEqual(done.removal, .movesFolderToTrash)
        let trashed = try XCTUnwrap(done.folderInTrash)
        leftInTrash.append(trashed)
        XCTAssertFalse(exists(other.directoryPath))
        XCTAssertTrue(exists(trashed.appendingPathComponent("library.sqlite").path), "The folder is not in the Trash")
        XCTAssertTrue(exists(song.path))
        XCTAssertTrue(exists(neighbour.databaseFileURL.path))
        XCTAssertTrue(exists(main.databaseFileURL.path))

        await relaunch()
        XCTAssertFalse(isListed(other))
        XCTAssertTrue(isListed(neighbour))

        // Put Back in Finder, then Open Existing.
        let place = URL(fileURLWithPath: other.directoryPath, isDirectory: true)
        try FileManager.default.moveItem(at: trashed, to: place)
        let again = await state.switchLibrary(to: try state.openExistingLibrary(at: place))
        XCTAssertTrue(again.succeeded)
        XCTAssertEqual(state.libraryStats.totalTracks, 1)
    }

    func testAFolderWithSomethingElseInItStays() throws {
        let foreign: [(name: String, inside: String)] = [
            ("Song", "song.flac"), ("Hidden", ".notes"), ("Backup", "Backups/mine.sqlite"), ("Snapshot", "TagSnapshots/song.flac"),
            ("Deep", "TagSnapshots/\(UUID().uuidString)/song.flac"), ("Folder", "Music/song.flac")
        ]
        for (name, inside) in foreign {
            let entry = try state.createNewLibrary(name: name)
            let file = URL(fileURLWithPath: entry.directoryPath).appendingPathComponent(inside)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("mine".utf8).write(to: file)
            XCTAssertEqual(state.folderFate(for: entry), .keepsFolder, inside)
            // Also when the file came after the question.
            let done = try XCTUnwrap(try state.removeLibrary(entry, agreed: .movesFolderToTrash))
            XCTAssertEqual(done.removal, .keepsFolder, inside)
            XCTAssertNil(done.folderInTrash)
            XCTAssertFalse(isListed(entry))
            XCTAssertTrue(exists(file.path), inside)
            XCTAssertTrue(exists(entry.databaseFileURL.path), inside)
        }
    }

    func testAFolderSomewhereElseAndALinkedOneStay() throws {
        let elsewhere = try state.createNewLibrary(name: "Elsewhere", at: folder.appendingPathComponent("Mine-0A1B2C3D"))
        XCTAssertEqual(state.folderFate(for: elsewhere), .keepsFolder)

        let linked = try state.createNewLibrary(name: "Linked")
        let real = folder.appendingPathComponent("Real")
        try FileManager.default.moveItem(at: URL(fileURLWithPath: linked.directoryPath), to: real)
        try FileManager.default.createSymbolicLink(at: URL(fileURLWithPath: linked.directoryPath), withDestinationURL: real)
        XCTAssertEqual(state.folderFate(for: linked), .keepsFolder)
        for entry in [elsewhere, linked] {
            XCTAssertEqual(try state.removeLibrary(entry, agreed: .keepsFolder)?.removal, .keepsFolder)
            XCTAssertFalse(isListed(entry))
            XCTAssertTrue(exists(entry.databaseFileURL.path))
        }
    }

    func testAnEntryWithoutItsFolderOnlyLeavesTheList() async throws {
        let gone = try state.createNewLibrary(name: "Gone")
        try FileManager.default.removeItem(atPath: gone.directoryPath)
        XCTAssertEqual(state.folderFate(for: gone), .folderNotFound)
        let done = try XCTUnwrap(try state.removeLibrary(gone, agreed: .folderNotFound))
        XCTAssertEqual(done.removal, .folderNotFound)
        XCTAssertNil(done.folderInTrash)
        await relaunch()
        XCTAssertFalse(isListed(gone))
    }
}
