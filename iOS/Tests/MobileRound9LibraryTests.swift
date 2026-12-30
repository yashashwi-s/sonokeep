import SonoKeepCore
import XCTest
@testable import SonoKeep

/// A person who tidies the library while its pages are open.
@MainActor
final class MobileRound9LibraryTests: XCTestCase {
    private var folder: URL!
    private var suite = ""

    override func setUp() async throws {
        suite = "audio.sonokeep.tests.round9.\(UUID().uuidString)"
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    private func makeStore(_ songs: [Track]) async throws -> MobileLibraryStore {
        let database = try LibraryDatabase(inMemory: true)
        try await database.upsertTracks(songs)
        let store = MobileLibraryStore(
            database: database,
            artworkCache: MobileArtworkCache(cacheDirectory: folder, database: database),
            userDefaults: try XCTUnwrap(UserDefaults(suiteName: suite))
        )
        await store.reload()
        return store
    }

    private func song(_ title: String, _ number: Int) -> Track {
        Track(
            filePath: "/Music/\(title).flac", format: .flac, title: title, artists: ["Tess Ardn"],
            album: "Low Tyde", albumArtists: ["Tess Ardn"], trackNumber: number
        )
    }

    /// The page of a renamed album hung on its first song. Removing that one closed the page.
    func testTheRenamedAlbumStaysOpenWhenItsFirstSongIsRemoved() async throws {
        let songs = [song("One", 1), song("Two", 2)]
        let store = try await makeStore(songs)
        let opened = try XCTUnwrap(store.album(containing: songs[0].id))
        let before = AlbumPagePlace(opened)

        var draft = MobileTagEditDraft()
        draft.album = .set("Low Tide")
        try await store.applyTagEdits(draft, to: songs.map(\.id))
        XCTAssertNil(store.album(by: opened.id))
        let renamed = try XCTUnwrap(before.album(in: store))
        XCTAssertEqual(renamed.title, "Low Tide")

        let after = AlbumPagePlace(renamed)
        try await store.deleteTracks(ids: [try XCTUnwrap(after.songID)])
        XCTAssertEqual(after.album(in: store)?.trackCount, 1)

        try await store.deleteTracks(ids: store.tracks.map(\.id))
        XCTAssertNil(after.album(in: store))
    }

    func testTheRenamedArtistStaysOpenWhenTheFirstSongIsRemoved() async throws {
        let songs = [song("One", 1), song("Two", 2)]
        let store = try await makeStore(songs)
        let opened = try XCTUnwrap(store.listedArtist(of: songs[0].id))
        let before = ArtistPagePlace(opened)

        var draft = MobileTagEditDraft()
        draft.artists = .set(["Mira Vale"])
        draft.albumArtists = .set(["Mira Vale"])
        try await store.applyTagEdits(draft, to: songs.map(\.id))
        let renamed = try XCTUnwrap(before.artist(in: store))
        XCTAssertEqual(renamed.name, "Mira Vale")

        let after = ArtistPagePlace(renamed)
        try await store.deleteTracks(ids: [try XCTUnwrap(after.songID)])
        XCTAssertEqual(after.artist(in: store)?.name, "Mira Vale")
    }

    /// The Record Rack forgot that an album is owned on a record as soon as the album had another name.
    func testTheRackStillKnowsTheRecordOfARenamedAlbum() throws {
        let songs = [song("One", 1), song("Two", 2)]
        let album = try XCTUnwrap(AlbumGrouper.group(tracks: songs).first)
        let copy = PhysicalEdition(albumKey: "the old name", artist: "Tess Arden", title: "Low Tide", format: .lp12)
        let links = [copy.id: [PhysicalEditionLink(editionID: copy.id, trackID: songs[1].id)]]
        XCTAssertTrue(MobileRecordRackView.physicalFormats(of: [album], in: [copy]).isEmpty)
        XCTAssertEqual(MobileRecordRackView.physicalFormats(of: [album], in: [copy], links: links), [album.id: .lp12])
    }

    /// "is between" stayed when a rule changed from Year to Date Added. Both dates were shown, but Save stayed grey.
    func testARangeOfDatesIsCompleteFromTheStart() {
        let year = SmartRulePredicate(field: .year, op: .between, value: "1990", secondaryValue: "1999")
        let date = SmartRuleRows.rule(year, asking: .dateAdded)
        XCTAssertEqual(date.op, .between)
        XCTAssertEqual(date.id, year.id)
        XCTAssertTrue(SmartRuleRows.canSave(SmartRuleGroup(children: [.predicate(date)])))
        XCTAssertFalse(SmartRuleRows.canSave(SmartRuleGroup(children: [.predicate(SmartRuleRows.rule(year, asking: .bpm))])))
    }

    /// The keyboard adds a space after a word it suggested. With it, "Artist contains Radiohead" found nothing.
    func testASpaceFromTheKeyboardDoesNotEmptyASmartPlaylist() {
        let tracks = [Track(filePath: "/m/1.flac", title: "One", artists: ["Radiohead"], genres: ["Jazz"]),
                      Track(filePath: "/m/2.flac", title: "The Two", artists: ["Low"], genres: ["Pop"])]
        func found(_ group: SmartRuleGroup) -> [String] {
            SmartPlaylistEvaluator().evaluate(SmartPlaylist(name: "Mine", rootGroup: group), tracks: tracks).map(\.title)
        }
        let old = SmartRulePredicate(field: .title, op: .contains, value: "The ")
        let typed = SmartRuleGroup(matchMode: .any, children: [
            .predicate(old),
            .predicate(SmartRulePredicate(field: .artist, op: .contains, value: "Radiohead ")),
            .group(SmartRuleGroup(children: [.predicate(SmartRulePredicate(field: .genre, op: .equals, value: "Jazz "))]))
        ])
        XCTAssertEqual(found(typed), ["The Two"])
        let saved = SmartRuleRows.withoutTypedSpaces(typed, since: SmartRuleGroup(children: [.predicate(old)]))
        XCTAssertEqual(Set(found(saved)), ["One", "The Two"])
        XCTAssertEqual(saved.children.map(\.id), typed.children.map(\.id))
        XCTAssertEqual(saved.children.first, .predicate(old), "A rule that was there before stays as it is")

        let start = SmartRuleGroup(children: [.predicate(SmartRulePredicate(field: .title, op: .startsWith, value: "The "))])
        XCTAssertEqual(SmartRuleRows.withoutTypedSpaces(start, since: SmartRuleGroup()), start)
    }

    /// "Unlink Local Tracks" on a new copy said it was unlinked, and Save linked it to the same album again.
    func testACopyThatWasUnlinkedIsNotLinkedAgain() {
        func looks(isNew: Bool = true, key: String? = nil, songs: [UUID] = [], chose: Bool = false) -> Bool {
            PhysicalEditionEditorSheet.looksForAlbum(isNew: isNew, albumKey: key, songs: songs, didChooseLinks: chose)
        }
        XCTAssertTrue(looks())
        XCTAssertFalse(looks(chose: true))
        XCTAssertFalse(looks(isNew: false))
        XCTAssertFalse(looks(key: "album"))
        XCTAssertFalse(looks(songs: [UUID()]))
    }
}
