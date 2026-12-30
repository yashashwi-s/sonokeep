import XCTest
@testable import SonoKeepCore

/// A setup file and an import are saved as a whole or not at all, also with playlists from the folders of another library.
final class SetupAndImportSaveTests: XCTestCase {
    private func smart(_ name: String, in folder: UUID? = nil) -> SmartPlaylist {
        SmartPlaylist(name: name, folderID: folder, rootGroup: SmartRuleGroup(children: [.predicate(SmartRulePredicate(field: .rating, op: .greaterThan, value: "60"))]))
    }

    func testASetupFromAnotherMacWithASmartPlaylistInAFolderComesBack() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let playlist = smart("Best", in: UUID())
        let tag = VirtualTagDefinition(key: "mine", displayName: "Mine", expression: "title")
        try await database.saveSetup(layouts: WorkspaceLayout.builtIns, smartPlaylists: [playlist], virtualTags: [tag])
        let stored = try await database.fetchSmartPlaylists()
        XCTAssertEqual(stored.map(\.name), ["Best"])
        XCTAssertNil(stored.first?.folderID, "Its folder is not here, so it stands on the top level")
        XCTAssertEqual(stored.first?.rootGroup, playlist.rootGroup)
        try await database.saveSetup(layouts: [], smartPlaylists: [], virtualTags: [], removing: [playlist.id, tag.id])
        let left = try await database.fetchSmartPlaylists().count
        let tags = try await database.fetchVirtualTags().map(\.id)
        XCTAssertEqual(left, 0)
        XCTAssertFalse(tags.contains(tag.id))
    }

    func testASetupReadTwiceLeavesASmartPlaylistInTheFolderItWasPutInto() async throws {
        let database = try LibraryDatabase(inMemory: true)
        var playlist = smart("Best", in: UUID())
        let fromTheOtherMac = playlist
        try await database.saveSetup(layouts: [], smartPlaylists: [fromTheOtherMac], virtualTags: [])
        let folder = PlaylistFolder(name: "Mixes")
        try await database.upsertPlaylistFolder(folder)
        playlist.folderID = folder.id
        try await database.upsertSmartPlaylist(playlist)
        try await database.saveSetup(layouts: [], smartPlaylists: [fromTheOtherMac], virtualTags: [])
        let stored = try await database.fetchSmartPlaylists()
        XCTAssertEqual(stored.map(\.folderID), [folder.id])
    }

    func testASmartPlaylistCanBeChangedAfterItsFolderWasDeleted() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let folder = PlaylistFolder(name: "Mixes")
        try await database.upsertPlaylistFolder(folder)
        try await database.upsertSmartPlaylist(smart("Best", in: folder.id))
        let inside = try await database.fetchSmartPlaylists()
        XCTAssertEqual(inside.first?.folderID, folder.id)
        try await database.deletePlaylistFolder(id: folder.id)
        var playlist = try await database.fetchSmartPlaylists()[0]
        XCTAssertNil(playlist.folderID)
        playlist.name = "The best"
        playlist.folderID = folder.id // As a window that was open all the time still has it.
        try await database.upsertSmartPlaylist(playlist)
        let names = try await database.fetchSmartPlaylists().map(\.name)
        XCTAssertEqual(names, ["The best"])
    }

    func testAnImportThatCannotBeSavedToTheEndLeavesNothing() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let song = Track(filePath: "/a.flac", title: "A")
        do {
            try await database.saveImport(
                tracks: [song], folders: [PlaylistFolder(name: "New")],
                manualPlaylists: [ManualPlaylist(name: "First", trackIDs: [song.id]), ManualPlaylist(name: "In no folder", folderID: UUID(), trackIDs: [song.id])],
                smartPlaylists: []
            )
            XCTFail("The table refuses a folder that does not exist")
        } catch {}
        let tracks = try await database.fetchTrackCount()
        let folders = try await database.fetchPlaylistFolders().count
        let playlists = try await database.fetchManualPlaylists().count
        XCTAssertEqual([tracks, folders, playlists], [0, 0, 0])
    }

    /// The list was saved, its entry for the sync was not: the Mac said that it could not save, and the phone never heard of the list.
    func testASmartPlaylistIsNotSavedWithoutItsEntryForTheSync() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let kept = smart("Kept")
        try await database.upsertSmartPlaylist(kept)
        try await database.refuseToWriteTheChangeLogForTesting()
        var renamed = kept
        renamed.name = "Renamed"
        for playlist in [smart("New"), renamed] {
            do {
                try await database.upsertSmartPlaylist(playlist)
                XCTFail("The change log took nothing")
            } catch {}
        }
        let stored = try await database.fetchSmartPlaylists()
        XCTAssertEqual(stored.map(\.name), ["Kept"])
    }

    func testAnImportNoticesWhatWasSavedMeanwhile() async throws {
        let database = try LibraryDatabase(inMemory: true)
        var song = Track(filePath: "/a.flac", title: "A")
        try await database.upsertTracks([song])
        let writes = try await database.writeCount()
        try await database.setRating(trackID: song.id, rating: 80)
        song.playCount = 7
        let isSaved = try await database.saveImport(tracks: [song], folders: [], manualPlaylists: [], smartPlaylists: [], ifWriteCountIs: writes)
        XCTAssertFalse(isSaved)
        let stored = try await database.fetchTrack(id: song.id)
        XCTAssertEqual(stored?.rating, 80)
    }

    func testAPathOfSeveralSongsIsNotTakenForOneOfThem() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let album = (1...3).map { Track(filePath: "/Album.flac", cueSheetPath: "/Album.cue", cueTrackNumber: $0, title: "Song \($0)") }
        let single = Track(filePath: "/Single.flac", title: "Single")
        try await database.upsertTracks(album + [single])
        let found = try await database.fetchTrackIDsByLowercasedPaths(["/album.flac", "/single.flac"])
        XCTAssertEqual(found, ["/single.flac": single.id])
    }

    func testAListSavedAsUnicodeTextIsRead() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("list-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        let text = "Beyoncé - Déjà Vu\r\nBjörk - Jóga\r\n"
        let written: [(String, Data?)] = [
            ("Unicode", text.data(using: .utf16)), ("UTF-8", text.data(using: .utf8)), ("Windows", Data(text.unicodeScalars.map { UInt8($0.value) }))
        ]
        for (encoding, data) in written {
            try XCTUnwrap(data, encoding).write(to: file)
            let entries = try StreamingPlaylistMatcher.parse(url: file).entries
            XCTAssertEqual(entries.map(\.artist), ["Beyoncé", "Björk"], encoding)
            XCTAssertEqual(entries.map(\.title), ["Déjà Vu", "Jóga"], encoding)
        }
    }
}

private extension LibraryDatabase {
    func refuseToWriteTheChangeLogForTesting() throws {
        try execute("CREATE TRIGGER refuse BEFORE INSERT ON change_log BEGIN SELECT RAISE(ABORT, 'full'); END;")
    }
}
