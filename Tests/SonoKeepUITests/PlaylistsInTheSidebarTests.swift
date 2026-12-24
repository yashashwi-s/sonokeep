import AppKit
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Playlists, smart playlists and folders: deleting them and the way back, their keys in the sidebar and their commands.
@MainActor
final class PlaylistsInTheSidebarTests: XCTestCase {
    private func library(_ tracks: [Track]) async throws -> AppState {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepLists-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()
        return state
    }

    // MARK: Deleting and the way back

    func testADeletedPlaylistComesBackAsItWas() async throws {
        let songs = MacRobot.songs(3)
        let state = try await library(songs)
        let undo = UndoManager()
        await state.createPlaylistFolder(name: "Evenings")
        let folder = try XCTUnwrap(state.playlistFolders.first?.id)
        let order = [songs[2].id, songs[0].id, songs[2].id, songs[1].id]
        let written = ManualPlaylist(name: "Slow", folderID: folder, trackIDs: order, dateCreated: Date(timeIntervalSince1970: 1_000), description: "For later")
        try await state.database.upsertManualPlaylist(written)
        await state.createManualPlaylist(name: "Zebra")
        let page = SidebarDestination.manualPlaylist(written.id)
        let other = state.makeSecondaryBrowserState()
        state.undoManager = undo
        state.destination = page
        state.searchQuery = "track"
        let front = state.activeTabID
        state.openNewTab(destination: page, title: "My evening")
        let named = state.activeTabID
        state.openNewTab(destination: page)
        let reused = state.activeTabID
        state.selectTab(id: front)
        other.destination = page
        let before = state.tabs

        await state.deleteManualPlaylist(id: written.id)
        XCTAssertEqual(state.manualPlaylists.map(\.name), ["Zebra"])
        XCTAssertEqual(Set(state.tabs.map(\.destination)), [.allTracks])
        XCTAssertEqual(other.destination, .allTracks)
        let index = try XCTUnwrap(state.tabs.firstIndex { $0.id == reused })
        state.tabs[index].destination = .albums

        for _ in 0..<2 {
            XCTAssertTrue(undo.canUndo)
            undo.undo()
            let isBack = await eventually { state.manualPlaylists.count == 2 && state.destination == page && other.destination == page }
            XCTAssertTrue(isBack, "\(state.destination) \(other.destination)")
            let playlist = try XCTUnwrap(state.manualPlaylists.first { $0.id == written.id })
            XCTAssertEqual(playlist.trackIDs, order)
            XCTAssertEqual(playlist.folderID, folder)
            XCTAssertEqual(playlist.name, "Slow")
            XCTAssertEqual(playlist.description, "For later")
            XCTAssertEqual(playlist.dateCreated, written.dateCreated)
            XCTAssertEqual(state.manualPlaylists.map(\.name), ["Slow", "Zebra"])
            for id in [front, named] {
                XCTAssertEqual(state.tabs.first { $0.id == id }, before.first { $0.id == id })
            }
            XCTAssertEqual(state.searchQuery, "track")
            XCTAssertEqual(state.tabs.first { $0.id == reused }?.destination, .albums, "this tab was used for something else")

            XCTAssertTrue(undo.canRedo)
            undo.redo()
            let isGone = await eventually { state.manualPlaylists.count == 1 && state.destination == .allTracks && other.destination == .allTracks }
            XCTAssertTrue(isGone)
        }
        let saved = try await state.database.fetchManualPlaylists()
        XCTAssertEqual(saved.map(\.name), ["Zebra"])
    }

    /// The iPhone takes the newer of a deletion and a change.
    func testAPlaylistThatComesBackIsNewerThanItsDeletion() async throws {
        let state = try await library([])
        let old = ManualPlaylist(name: "Old", dateCreated: Date(timeIntervalSince1970: 1_000), dateModified: Date(timeIntervalSince1970: 1_000))
        try await state.database.upsertManualPlaylist(old)
        await state.createManualPlaylist(name: "Other")
        let undo = UndoManager()
        state.undoManager = undo
        let start = Date()
        await state.deleteManualPlaylist(id: old.id)
        undo.undo()
        let isBack = await eventually { state.manualPlaylists.count == 2 }
        XCTAssertTrue(isBack)
        let modified = try XCTUnwrap(state.manualPlaylists.first { $0.id == old.id }?.dateModified)
        XCTAssertGreaterThanOrEqual(modified, start)
    }

    func testADeletedSmartPlaylistComesBackWithItsRules() async throws {
        let state = try await library(MacRobot.songs(3))
        let undo = UndoManager()
        state.undoManager = undo
        let rules = SmartRuleGroup(matchMode: .any, children: [.predicate(SmartRulePredicate(field: .title, op: .contains, value: "00001"))])
        let smart = SmartPlaylist(name: "One", rootGroup: rules, sortBy: .title, sortAscending: true, wholeAlbumsMode: true)
        await state.upsertSmartPlaylist(smart)
        state.destination = .smartPlaylist(smart.id)
        await state.deleteSmartPlaylist(id: smart.id)
        XCTAssertTrue(state.smartPlaylists.isEmpty)
        XCTAssertEqual(state.destination, .allTracks)
        undo.undo()
        let isBack = await eventually { state.destination == .smartPlaylist(smart.id) }
        XCTAssertTrue(isBack)
        var back = try XCTUnwrap(state.smartPlaylists.first)
        back.dateModified = smart.dateModified
        XCTAssertEqual(back, smart)
        undo.redo()
        let isGone = await eventually { state.smartPlaylists.isEmpty }
        XCTAssertTrue(isGone)
    }

    func testADeletedFolderComesBackWithWhatWasInIt() async throws {
        let songs = MacRobot.songs(2)
        let state = try await library(songs)
        let undo = UndoManager()
        await state.createPlaylistFolder(name: "First")
        await state.createPlaylistFolder(name: "Second")
        let first = try XCTUnwrap(state.playlistFolders.first { $0.name == "First" })
        let second = try XCTUnwrap(state.playlistFolders.first { $0.name == "Second" })
        await state.createPlaylistFolder(name: "Inner", parentID: first.id)
        await state.createManualPlaylist(name: "Inside", folderID: first.id, trackIDs: [songs[1].id, songs[1].id])
        await state.createManualPlaylist(name: "Outside")
        await state.createManualPlaylist(name: "Moved", folderID: first.id)
        let before = (state.playlistFolders, state.manualPlaylists)
        state.undoManager = undo
        for _ in 0..<2 {
            await state.deletePlaylistFolder(id: first.id)
            XCTAssertEqual(state.playlistFolders.count, 2)
            XCTAssertTrue(state.manualPlaylists.allSatisfy { $0.folderID == nil })
            undo.undo()
            let isBack = await eventually { state.playlistFolders == before.0 && state.manualPlaylists == before.1 }
            XCTAssertTrue(isBack)
        }
        // What was moved elsewhere since stays there.
        await state.deletePlaylistFolder(id: first.id)
        let moved = try XCTUnwrap(state.manualPlaylists.first { $0.name == "Moved" }?.id)
        state.undoManager = nil
        await state.moveManualPlaylist(id: moved, toFolder: second.id)
        undo.undo()
        let isBack = await eventually { state.manualPlaylists.first { $0.name == "Inside" }?.folderID == first.id }
        XCTAssertTrue(isBack)
        XCTAssertEqual(state.manualPlaylists.first { $0.id == moved }?.folderID, second.id)
    }

    // MARK: Keys in the sidebar

    func testTheRowsStandInTheOrderOfTheSidebar() {
        let evenings = PlaylistFolder(name: "Evenings", sortOrder: 0), inner = PlaylistFolder(name: "Inner", parentFolderID: evenings.id)
        let slow = ManualPlaylist(name: "Slow", folderID: evenings.id), deep = ManualPlaylist(name: "Deep", folderID: inner.id)
        let zebra = ManualPlaylist(name: "Zebra"), ant = ManualPlaylist(name: "Ant")
        func rows(_ closed: Set<UUID>) -> [SidebarRow] {
            SidebarPlaylists.lines(in: nil, parent: .section(.playlists), folders: [inner, evenings],
                                   playlists: [zebra, slow, deep, ant], closed: closed).map(\.row)
        }
        func page(_ playlist: ManualPlaylist) -> SidebarRow { .page(.manualPlaylist(playlist.id)) }
        XCTAssertEqual(rows([]), [.folder(evenings.id), .folder(inner.id), page(deep), page(slow), page(ant), page(zebra)])
        XCTAssertEqual(rows([inner.id]), [.folder(evenings.id), .folder(inner.id), page(slow), page(ant), page(zebra)])
        XCTAssertEqual(rows([evenings.id]), [.folder(evenings.id), page(ant), page(zebra)])
        XCTAssertEqual(SidebarPlaylists.allPlaylists(in: evenings.id, folders: [inner, evenings], playlists: [zebra, slow, deep]).map(\.name), ["Deep", "Slow"])
    }

    func testTheRingGoesToTheNextRowWhenItsRowIsGone() {
        let pages: [SidebarDestination] = [.home, .albums, .artists, .genres]
        let lines = pages.map { SidebarLine(row: .page($0)) }
        let cursor = SidebarCursor()
        cursor.move(.down, in: lines, page: .home)
        cursor.move(.down, in: lines, page: .home)
        XCTAssertEqual(cursor.shown, .page(.artists))
        let fewer = lines.filter { $0.row != .page(.artists) }
        cursor.settle(in: fewer, page: .home)
        XCTAssertEqual(cursor.shown, .page(.genres))
        cursor.move(.down, in: fewer, page: .home)
        XCTAssertEqual(cursor.shown, .page(.genres), "the end of the list")
        cursor.move(.first, in: fewer, page: .home)
        cursor.move(.up, in: fewer, page: .home)
        XCTAssertEqual(cursor.shown, .page(.home))
        cursor.leave()
        XCTAssertNil(cursor.shown)
    }

    func testTheSidebarAnswersTheKeyboard() async throws {
        let sections = ["library", "playlists"].map { "sidebar.\($0).expanded" }
        let saved = sections.map { UserDefaults.standard.object(forKey: $0) }
        for key in sections { UserDefaults.standard.set(true, forKey: key) }
        defer { for (key, value) in zip(sections, saved) { UserDefaults.standard.set(value, forKey: key) } }
        let robot = try await MacRobot(tracks: MacRobot.songs(60)) { state in
            await state.createPlaylistFolder(name: "Evenings")
            await state.createManualPlaylist(name: "Slow", folderID: state.playlistFolders.first?.id)
            await state.createManualPlaylist(name: "Zebra")
        }
        defer { robot.close() }
        let state = robot.state
        await robot.settle(0.5)
        XCTAssertFalse(robot.window.firstResponder is SidebarKeyCatcher, "the sidebar never takes the keyboard by itself")
        let slow = try XCTUnwrap(state.manualPlaylists.first { $0.name == "Slow" }?.id)
        let zebra = try XCTUnwrap(state.manualPlaylists.first { $0.name == "Zebra" }?.id)

        // ⇧Tab goes from the songs to the sidebar, Tab goes back.
        robot.window.makeFirstResponder(robot.table)
        await robot.press("tab", .shift)
        XCTAssertTrue(robot.window.firstResponder is SidebarKeyCatcher, robot.focus)
        await robot.press("tab")
        let isBack = await eventually { robot.window.firstResponder is SonoKeepNSTableView }
        XCTAssertTrue(isBack, robot.focus)
        await robot.press("tab", .shift)

        let library = state.preferences.sidebarConfig.visibleItems(in: .library)
        XCTAssertEqual(Array(library.prefix(3)), [.home, .allTracks, .recentlyAdded])
        await robot.press("down")
        XCTAssertEqual(state.destination, .allTracks, "the arrows only move the ring")
        await robot.press("return")
        XCTAssertEqual(state.destination, .recentlyAdded)
        XCTAssertTrue(robot.window.firstResponder is SidebarKeyCatcher, robot.focus)

        // Up from Zebra: the playlist in the folder. Left goes to its folder, left again closes it.
        state.destination = .manualPlaylist(zebra)
        await robot.settle(0.3)
        await robot.press("up")
        await robot.press("return")
        XCTAssertEqual(state.destination, .manualPlaylist(slow))
        await robot.press("left")
        await robot.press("left")
        await robot.press("down")
        await robot.press("return")
        XCTAssertEqual(state.destination, .manualPlaylist(zebra), "the folder is closed")
        await robot.press("up")
        await robot.press("right")
        await robot.press("right")
        await robot.press("return")
        XCTAssertEqual(state.destination, .manualPlaylist(slow), "the folder is open again")

        // Delete asks first.
        await robot.show()
        await robot.press("delete")
        let asks = await eventually { robot.window.attachedSheet != nil }
        XCTAssertTrue(asks)
        XCTAssertEqual(state.manualPlaylists.count, 2)
        if let sheet = robot.window.attachedSheet { robot.window.endSheet(sheet) }
    }

    func testAFieldKeepsItsKeys() async throws {
        let robot = try await MacRobot(tracks: MacRobot.songs(60))
        defer { robot.close() }
        NotificationCenter.default.post(name: Notification.Name("audio.sonokeep.focusSearch"), object: nil,
                                        userInfo: ["stateID": ObjectIdentifier(robot.state)])
        let types = await eventually { await robot.settle(0.05); return robot.isTyping }
        XCTAssertTrue(types, robot.focus)
        await robot.settle(0.3)
        await robot.type("album")
        await robot.press("left")
        await robot.press("delete")
        XCTAssertEqual(robot.typedText, "albm", robot.focus)
        XCTAssertEqual(robot.state.destination, .allTracks)
    }

    // MARK: Commands

    func testThePlayerAndTheQueueGoToTheAlbumArtistLikeTheSongList() {
        let guest = Track(filePath: "/Records/1.flac", title: "Duet", artists: ["Guest"], album: "Together", albumArtists: ["Host"])
        XCTAssertEqual(SongPlacesMenu.artist(of: guest), "Host")
        let alone = Track(filePath: "/Records/2.flac", title: "Solo", artists: ["Singer"], album: "Alone")
        XCTAssertEqual(SongPlacesMenu.artist(of: alone), "Singer")
        let unknown = Track(filePath: "/Records/3.flac", title: "Nobody", album: "")
        XCTAssertEqual(SongPlacesMenu.artist(of: unknown), "")
    }

    func testSortingAPlaylistChangesItsOrderAndCanBeUndone() async throws {
        let songs = ["Cello", "Alto", "Bass"].enumerated().map { index, title in
            Track(filePath: "/Records/\(index).flac", title: title, artists: ["Artist"], album: "Album", rating: index * 20)
        }
        let (cello, alto, bass) = (songs[0].id, songs[1].id, songs[2].id), gone = UUID()
        let state = try await library(songs)
        let start = [cello, gone, alto, cello, bass]
        await state.createManualPlaylist(name: "Strings", trackIDs: start)
        let id = try XCTUnwrap(state.manualPlaylists.first?.id)
        let undo = UndoManager()
        state.undoManager = undo
        func order() -> [UUID] { state.manualPlaylists.first?.trackIDs ?? [] }

        await state.sortManualPlaylist(id: id, by: .title)
        XCTAssertEqual(order(), [alto, bass, cello, cello, gone])
        undo.undo()
        let isBack = await eventually { order() == start }
        XCTAssertTrue(isBack)
        await state.sortManualPlaylist(id: id, by: .rating)
        XCTAssertEqual(order(), [bass, alto, cello, cello, gone], "the best rated first")

        undo.removeAllActions()
        let sorted = order()
        await state.removeDuplicates(fromManualPlaylist: id)
        XCTAssertEqual(order(), [bass, alto, cello, gone])
        undo.undo()
        let hasCopies = await eventually { order() == sorted }
        XCTAssertTrue(hasCopies)
    }

    func testTheSongMenuStartsWithWhatIsUsedEveryDay() throws {
        let songs = MacRobot.songs(2)
        func actions(_ targets: [Track], in page: SidebarDestination) -> [TrackContextMenuAction] {
            TrackContextMenuDescriptor.build(context: TrackContextMenuContext.forTracks(
                primary: songs[0], targets: targets, destination: page, manualPlaylists: [], visibleColumnIDs: [], resumeThresholdMinutes: 20
            )).map(\.action)
        }
        XCTAssertEqual(Array(actions([songs[0]], in: .allTracks).prefix(10)), [
            .play, .playNext, .addToQueue, .startRadio, .separator, .addToPlaylist, .showInPlaylists, .separator, .goToAlbum, .goToArtist
        ])
        for targets in [[songs[0]], songs] {
            let all = actions(targets, in: .manualPlaylist(UUID()))
            XCTAssertEqual(Array(all.suffix(2)), [.separator, .removeFromLibrary])
            let playlist = try XCTUnwrap(all.firstIndex(of: .showInPlaylists))
            XCTAssertEqual(all[playlist + 1], .removeFromPlaylist)
            for (a, b) in zip(all, all.dropFirst()) { XCTAssertFalse(a == .separator && b == .separator) }
        }
    }
}
