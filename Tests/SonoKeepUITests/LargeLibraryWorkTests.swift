import AppKit
import Combine
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Counts what an action in a large library copies or reads, instead of measuring time.
@MainActor
final class LargeLibraryWorkTests: XCTestCase {
    /// A large library whose songs are all in memory, as after opening Artists or Genres.
    private func makeState(songs count: Int = 60) async throws -> AppState {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepWork-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        state.virtualizationThreshold = 3
        await state.ensureBootstrapped()
        state.destination = .genres
        try await state.database.upsertTracks(MacRobot.songs(count))
        await state.reloadTracksFromDatabase()
        await state.ensureAllTracksHydratedIfNeeded()
        XCTAssertTrue(state.isVirtualizedLibraryMode)
        // The page asks for the songs too, and the later of the two brings them.
        let isRead = await eventually { state.allTracks.count == count && !state.isHydratingLargeLibrary }
        XCTAssertTrue(isRead, "\(state.allTracks.count) of \(count) songs")
        _ = try XCTUnwrap(state.allTracks.last)
        return state
    }

    /// What came in, in order.
    @MainActor private final class Notes {
        private(set) var all: [String] = []
        func add(_ note: String) { all.append(note) }
    }

    /// Where the dictionary lives in memory. A copy lives somewhere else.
    private func place(of songs: [UUID: Track]) -> UInt { unsafeBitCast(songs, to: UInt.self) }

    // MARK: - Ratings and loved marks

    func testOneRatingWritesTheSongListOnceAndCopiesNothingElse() async throws {
        let state = try await makeState()
        let song = state.allTracks[30]
        // Whoever still holds the lists from opening the library has let go of them after this one.
        await state.setTrackRating(trackID: state.allTracks[1].id, rating: 0)
        var lists = 0
        let watching = state.$allTracks.dropFirst().sink { _ in lists += 1 }
        defer { watching.cancel() }
        XCTAssertFalse(state.hasClassicalTracks)
        let before = place(of: state.tracksByID)
        state.applyUpsertedTracks([song])
        XCTAssertEqual(place(of: state.tracksByID), before, "all songs were copied to change one")
        XCTAssertFalse(state.hasClassicalTracks)
        lists = 0

        await state.setTrackRating(trackID: song.id, rating: 80)
        XCTAssertEqual(lists, 1, "once when it is clicked, not again when it is saved")
        await state.setTrackLoved(trackID: song.id, isLoved: true)
        XCTAssertEqual(lists, 2)
        XCTAssertEqual(place(of: state.tracksByID), before, "all songs were copied to change one")
        XCTAssertEqual(state.cachedClassicalCheckRevision, state.libraryDataRevision, "a rating says nothing about composers")

        for changed in [state.allTracks[30], try XCTUnwrap(state.tracksByID[song.id])] {
            XCTAssertEqual(changed.rating, 80)
            XCTAssertTrue(changed.isLoved)
        }
        XCTAssertEqual(state.allTracks.filter { $0.rating == 0 }.count, 59)
        let saved = try await state.database.fetchTracks(ids: [song.id]).first
        XCTAssertEqual(saved?.rating, 80)
        XCTAssertEqual(saved?.isLoved, true)

        // An edit of the tags is still looked at.
        var classical = state.allTracks[31]
        classical.composers = ["Clara Schumann"]
        state.applyUpsertedTracks([classical])
        XCTAssertTrue(state.hasClassicalTracks)
    }

    func testARatingShowsInListsPlaylistsAndOtherWindows() async throws {
        let state = try await makeState()
        let other = state.makeSecondaryBrowserState()
        let first = state.allTracks[40], second = state.allTracks[20]
        let rule = SmartRulePredicate(field: .rating, op: .greaterThan, value: "50")
        let smart = SmartPlaylist(name: "Good", rootGroup: SmartRuleGroup(children: [.predicate(rule)]))
        try await state.database.upsertSmartPlaylist(smart)
        state.smartPlaylists = [smart]
        other.destination = .smartPlaylist(smart.id)
        state.sortSpec = TrackSortSpec(field: "rating", ascending: false)

        await state.setTrackRating(trackID: first.id, rating: 80)
        XCTAssertEqual(other.tracksByID[first.id]?.rating, 80)
        let before = place(of: other.tracksByID)
        await state.setTrackRating(trackID: second.id, rating: 100)
        XCTAssertEqual(place(of: other.tracksByID), before, "the other window copied all songs")
        XCTAssertEqual(other.tracksByID, state.tracksByID)
        XCTAssertEqual(other.allTracks.first { $0.id == second.id }?.rating, 100)

        let isSorted = await eventually { state.displayedTracks.prefix(2).map(\.id) == [second.id, first.id] }
        XCTAssertTrue(isSorted, "the list sorted by rating")
        let isListed = await eventually { Set(other.displayedTracks.map(\.id)) == [first.id, second.id] }
        XCTAssertTrue(isListed, "the smart playlist in the other window")

        await state.setTrackRating(trackID: second.id, rating: 20)
        let isGone = await eventually { other.displayedTracks.map(\.id) == [first.id] }
        XCTAssertTrue(isGone)
    }

    func testTracksByIDStillAnnouncesEveryChange() async throws {
        let state = try await makeState()
        let other = state.makeSecondaryBrowserState()
        var announced = 0
        let watching = state.objectWillChange.sink { announced += 1 }
        defer { watching.cancel() }
        var song = state.allTracks[0]
        song.title = "New"
        state.tracksByID[song.id] = song
        XCTAssertGreaterThan(announced, 0)
        XCTAssertEqual(other.tracksByID[song.id]?.title, "New")
        announced = 0
        state.tracksByID = [song.id: song]
        XCTAssertGreaterThan(announced, 0)
        XCTAssertEqual(other.tracksByID.count, 1)
    }

    /// The selection loses what the list no longer shows, and nothing else.
    func testSongsThatLeaveTheListLeaveTheSelection() async throws {
        let state = try await makeState()
        state.destination = .recentlyAdded
        let songs = state.allTracks
        state.selectedTrackIDs = Set(songs.prefix(3).map(\.id))
        state.pruneHiddenSelectionIfTableDestination(visibleTracks: songs)
        XCTAssertEqual(state.selectedTrackIDs.count, 3)
        state.pruneHiddenSelectionIfTableDestination(visibleTracks: Array(songs.dropFirst(2)))
        XCTAssertEqual(state.selectedTrackIDs, [songs[2].id])
        state.pruneHiddenSelectionIfTableDestination(visibleTracks: [])
        XCTAssertTrue(state.selectedTrackIDs.isEmpty)
    }

    // MARK: - Inspector with very many songs

    /// Songs that share some values and differ in others, some of them only at the very end.
    private func mixedSongs(_ count: Int) -> [Track] {
        var songs = MacRobot.songs(count)
        for index in songs.indices {
            songs[index].album = "Same"
            songs[index].year = 1_999
            songs[index].genres = index % 2 == 0 ? ["Folk", "Live"] : ["Live", "Rock"]
            songs[index].comment = index == count - 1 ? "Last" : "All"
            songs[index].customFields = index % 3 == 0 ? ["MIX": ["a", "b"]] : ["MIX": ["a", "b"], "ONLY": ["x"]]
            songs[index].rating = 60
            songs[index].isLoved = index == 0
            songs[index].isGapless = true
            songs[index].playCount = 2
        }
        return songs
    }

    func testTheInspectorReadsTheSameValuesInOneGo() throws {
        let songs = mixedSongs(700)
        let values = try XCTUnwrap(SelectionTagValues(of: songs))
        /// The slow way: all values of a field, then a look at how many there are.
        func only<Value: Hashable>(_ all: [Value]) -> Value? { Set(all).count == 1 ? all.first : nil }
        XCTAssertEqual(values.texts["album"], only(songs.map(\.album)))
        XCTAssertEqual(values.texts["title"], only(songs.map(\.title)) ?? "")
        XCTAssertEqual(values.texts["year"], "1999")
        XCTAssertEqual(values.texts["comment"], "")
        XCTAssertEqual(values.texts["grouping"], "")
        XCTAssertEqual(values.lists["genres"], ["Live"])
        XCTAssertEqual(values.lists["artists"], [])
        XCTAssertEqual(values.lists["composers"], [])
        XCTAssertEqual(values.customFields, [.init(key: "MIX", value: "a; b"), .init(key: "ONLY", value: "")])
        XCTAssertEqual(values.mixed, ["title", "comment", "trackNumber", "genres", "artists", "isLoved", "custom:ONLY"])
        XCTAssertEqual(values.rating, 60)
        XCTAssertFalse(values.isLoved)
        XCTAssertTrue(values.isGapless)
        XCTAssertEqual(values.stats, SelectionStats(plays: 1_400, skips: 0, lastPlayed: nil, allSkipped: false, anySkipped: false))
        XCTAssertEqual(SelectionTagValues(of: []), SelectionTagValues())
        XCTAssertNil(SelectionTagValues(of: songs, isCancelled: { true }))
    }

    func testReadingStopsAtTheFirstDifference() {
        let songs = mixedSongs(5_000)
        var read = 0
        XCTAssertNil(SharedTrackValues.value(in: songs) { song -> String in
            read += 1
            return song.pointee.title
        })
        XCTAssertEqual(read, 2)
        read = 0
        _ = SharedTrackValues.list(in: songs) { song -> [String] in
            read += 1
            return song.pointee.artists
        }
        XCTAssertEqual(read, 2)
    }

    func testOnlyTheNewestSelectionIsShown() async {
        let reader = SelectionValuesReader()
        let shown = Notes()
        let few = mixedSongs(500), many = mixedSongs(3_000)
        reader.read(few) { shown.add($0.texts["album"] ?? "") }
        XCTAssertEqual(shown.all, ["Same"], "a normal selection shows at once")

        reader.read(many) { shown.add("many \($0.stats.plays)") }
        XCTAssertEqual(shown.all.count, 1, "the click does not wait for 3,000 songs")
        reader.read(few) { shown.add("few \($0.stats.plays)") }
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(shown.all, ["Same", "few 1000"], "the selection had changed")

        reader.read(many) { shown.add("many \($0.stats.plays)") }
        let isThere = await eventually { shown.all.last == "many 6000" }
        XCTAssertTrue(isThere)
        reader.read(many) { _ in shown.add("late") }
        reader.stop()
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(shown.all.last, "many 6000")
    }

    /// The fields of 3,000 selected songs fill, open for editing, and follow the selection.
    func testTheInspectorFillsForAVeryLongSelection() async throws {
        let robot = try await MacRobot(tracks: mixedSongs(3_000)) { state in
            state.destination = .allTracks
            state.inspectorTab = .tags
        }
        defer { robot.close() }
        let state = robot.state
        func albumField() -> NSTextField? { robot.views(NSTextField.self).first { $0.isEditable && $0.stringValue == "Same" } }
        await eventually { await robot.settle(0.05); return state.displayedTracks.count == 3_000 }
        state.selectedTrackIDs = Set(state.allTracks.map(\.id))
        state.setStudioRightPanel(.artworkInspector)
        let isFilled = await eventually { await robot.settle(0.05); return albumField()?.isEnabled == true }
        XCTAssertTrue(isFilled, "\(robot.views(NSTextField.self).filter(\.isEditable).map(\.stringValue))")
        XCTAssertFalse(state.inspectorTagsDraftCoordinator.hasUnsavedChanges)
        XCTAssertNil(state.inspectorTagsDraftCoordinator.buildCommitPayload?(), "nothing was edited")

        // One song: its own title, at once.
        let song = state.allTracks[7]
        state.selectedTrackIDs = [song.id]
        let isOne = await eventually {
            await robot.settle(0.05)
            return robot.views(NSTextField.self).contains { $0.isEditable && $0.stringValue == song.title }
        }
        XCTAssertTrue(isOne)
    }

    // MARK: - Groups

    private func describe(_ rows: SongTableRows) -> [String] {
        rows.map { row in
            switch row {
            case .groupHeader(let key, let title, let subtitle, let trackIDs): return "\(key)|\(title)|\(subtitle)|\(trackIDs)"
            case .track(let track, let displayIndex): return "\(track.id) \(displayIndex)"
            }
        }
    }

    func testGroupedRowsAreTheSameAsBefore() {
        var songs = MacRobot.songs(240)
        for index in songs.indices {
            songs[index].genres = index % 5 == 0 ? [] : [index % 2 == 0 ? "Jazz" : "jazz"]
            songs[index].year = index % 7 == 0 ? nil : 1_990 + index % 4
            songs[index].durationSeconds = Double(index)
            songs[index].format = index % 40 < 20 ? .flac : .mp3
        }
        /// Groups the songs the simple way: a list for each key, in the order in which the keys come.
        func simple(_ title: (Track) -> String) -> [String] {
            var keys: [String] = [], titles: [String: String] = [:], groups: [String: [Track]] = [:]
            for song in songs {
                let key = title(song).lowercased()
                if groups[key] == nil {
                    keys.append(key)
                    titles[key] = title(song)
                }
                groups[key, default: []].append(song)
            }
            return keys.flatMap { key -> [String] in
                let group = groups[key] ?? []
                let formats = Set(group.map(\.format.displayName))
                let format = formats.count == 1 ? formats.first ?? "" : "\(formats.count) formats"
                let length = SonoKeepFormatters.duration(group.reduce(0) { $0 + $1.effectiveDurationSeconds })
                let subtitle = "\(countText(group.count, "track")) · \(format) · \(length)"
                return ["\(key)|\(titles[key] ?? "")|\(subtitle)|\(group.map(\.id))"] + group.enumerated().map { "\($1.id) \($0 + 1)" }
            }
        }
        XCTAssertEqual(describe(SongTableRows(tracks: songs, groupedBy: "album")), simple(\.album))
        XCTAssertEqual(describe(SongTableRows(tracks: songs, groupedBy: "artist")), simple(\.artistDisplay))
        XCTAssertEqual(describe(SongTableRows(tracks: songs, groupedBy: "genre")), simple { $0.genres.first ?? "(No Genre)" })
        XCTAssertEqual(describe(SongTableRows(tracks: songs, groupedBy: "year")), simple { $0.year.map { String($0) } ?? "(Unknown Year)" })
        XCTAssertEqual(describe(SongTableRows(tracks: songs, groupedBy: nil)), songs.enumerated().map { "\($1.id) \($0 + 1)" })

        let rows = SongTableRows(tracks: songs, groupedBy: "artist")
        for (id, row) in rows.rowByTrackID() {
            guard case .track(let track, _) = rows[row] else { return XCTFail("a header at \(row)") }
            XCTAssertEqual(track.id, id)
        }
        XCTAssertEqual(rows.rowByTrackID().count, songs.count)
        for (row, content) in rows.enumerated() {
            if case .groupHeader = content { XCTAssertTrue(rows.isHeader(row)) } else { XCTAssertFalse(rows.isHeader(row)) }
        }
        var rated = songs
        rated[3].rating = 80
        XCTAssertTrue(rows.hasSameOrder(as: SongTableRows(tracks: rated, groupedBy: "artist")))
        XCTAssertFalse(rows.hasSameOrder(as: SongTableRows(tracks: songs, groupedBy: "album")))
        XCTAssertFalse(rows.hasSameOrder(as: SongTableRows(tracks: songs)))
    }

    /// A long list keeps its old rows until the new groups are there: never empty, never half of each.
    func testALongTableWaitsForItsGroups() async throws {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        let table = SonoKeepNSTableView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        let scroll = NSScrollView(frame: table.frame)
        scroll.documentView = table
        let coordinator = AppKitTrackTableRepresentable.Coordinator(appState: state)
        table.dataSource = coordinator
        table.delegate = coordinator
        coordinator.tableView = table
        func update(_ songs: [Track], revision: Int, groupedBy field: String?) {
            coordinator.applyUpdate(
                tracks: songs, displayedTracksRevision: revision, isUsingAppStateDisplayedTracks: true, isVirtualizedMode: false,
                virtualizedRowCount: 0, virtualizedQueryRevision: 0, virtualizedQuery: "", virtualizedSourceID: nil,
                virtualizedSortSpec: TrackSortSpec(), columns: TableColumnConfig.defaults, sortSpec: TrackSortSpec(), groupByField: field,
                destination: .allTracks, selectedTrackIDs: [], currentTrackID: nil, playbackStatus: .stopped, virtualTags: [],
                textSize: .standard, palette: SKTokens.palette(for: .studio), pendingRevealTrackID: nil, onRevealCompleted: nil
            )
        }
        let songs = MacRobot.songs(3_000), fewer = MacRobot.songs(2_400)
        update(songs, revision: 1, groupedBy: "album")
        XCTAssertEqual(table.numberOfRows, 3_250, "an empty table does not wait")

        update(songs, revision: 1, groupedBy: "artist")
        XCTAssertEqual(table.numberOfRows, 3_250, "the click does not wait for the groups")
        let isGrouped = await eventually { table.numberOfRows != 3_250 }
        XCTAssertTrue(isGrouped)
        XCTAssertEqual(table.numberOfRows, 3_040)

        // Two changes in a row: only the last one counts.
        update(fewer, revision: 2, groupedBy: "artist")
        update(fewer, revision: 2, groupedBy: "album")
        XCTAssertEqual(table.numberOfRows, 3_040)
        let isLast = await eventually { table.numberOfRows != 3_040 }
        XCTAssertTrue(isLast)
        XCTAssertEqual(table.numberOfRows, 2_600)

        // Groups that came with the list show at once, and so does a list without groups.
        state.groupedRows.keep(GroupedRowsCache.prepared(songs, groupedBy: "album"))
        update(fewer, revision: 3, groupedBy: "artist")
        update(songs, revision: 4, groupedBy: "album")
        XCTAssertEqual(table.numberOfRows, 3_250)
        update(songs, revision: 4, groupedBy: nil)
        XCTAssertEqual(table.numberOfRows, 3_000)
        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(table.numberOfRows, 3_000, "groups nobody waits for any more")
    }

    func testAPageBringsItsGroupsWithIt() async throws {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        state.activeLayout.groupByField = "album"
        try await state.database.upsertTracks(MacRobot.songs(3_000))
        await state.reloadTracksFromDatabase()
        let isListed = await eventually { state.displayedTracks.count == 3_000 }
        XCTAssertTrue(isListed)
        XCTAssertEqual(state.groupedRows.rows(for: state.displayedTracks, groupedBy: "album")?.count, 3_250)
        XCTAssertNil(state.groupedRows.rows(for: state.displayedTracks, groupedBy: "artist"))
        XCTAssertNil(GroupedRowsCache.prepared(MacRobot.songs(100), groupedBy: "album"))
    }

    // MARK: - Drives that do not answer

    /// Lets one lookup wait like a sleeping drive does, and notes on which thread lookups run.
    private final class SleepingDrive: @unchecked Sendable {
        private let lock = NSLock()
        private let answer = DispatchSemaphore(value: 0)
        private var asked = 0, askedOnMain = false
        var sleeping: UUID?

        func lookUp(_ id: UUID) {
            lock.withLock {
                asked += 1
                if Thread.isMainThread { askedOnMain = true }
            }
            if id == sleeping { _ = answer.wait(timeout: .now() + 60) }
        }
        func wakeUp() { answer.signal() }
        var count: Int { lock.withLock { asked } }
        var wasOnMain: Bool { lock.withLock { askedOnMain } }
    }

    private func makeSource(_ name: String, in folder: URL) throws -> LibrarySource {
        let place = folder.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        guard let bookmark = try? place.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) else {
            throw XCTSkip("Bookmarks are not available here")
        }
        return LibrarySource(name: name, rootPath: place.standardizedFileURL.path, watchEnabled: false, lastScanDate: Date(), bookmarkData: bookmark)
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepDrives-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testASleepingDriveHoldsUpNeitherTheWindowNorOtherDrives() async throws {
        let folder = try makeFolder()
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        let slow = try makeSource("Slow", in: folder), quick = try makeSource("Quick", in: folder)
        for source in [slow, quick] { try await state.database.upsertSource(source) }
        state.sources = [slow, quick]
        var song = Track(filePath: quick.rootPath + "/1.flac", title: "One")
        song.sourceID = quick.id
        try await state.database.upsertTracks([song])
        let moved = folder.appendingPathComponent("Quick Moved", isDirectory: true)
        try FileManager.default.moveItem(atPath: quick.rootPath, toPath: moved.path)

        let drive = SleepingDrive()
        drive.sleeping = slow.id
        state.onFolderLookupForTesting = { drive.lookUp($0) }
        let answers = Notes()
        let lookup = Task {
            let hasMoved = await state.resolveSecurityScopedBookmarksForSources()
            answers.add("moved: \(hasMoved)")
        }
        let isQuickThere = await eventually { state.sources.first { $0.id == quick.id }?.rootPath.hasSuffix("/Quick Moved") == true }
        XCTAssertTrue(isQuickThere, "the other drive is there already")
        XCTAssertEqual(answers.all, [], "one drive has not answered yet")
        XCTAssertEqual(drive.count, 2)
        XCTAssertFalse(drive.wasOnMain, "the window stood still for the drive")

        drive.wakeUp()
        await lookup.value
        XCTAssertEqual(answers.all, ["moved: true"])
        let row = try await state.database.fetchTracks(ids: [song.id]).first
        XCTAssertEqual(row?.filePath.hasSuffix("/Quick Moved/1.flac"), true, row?.filePath ?? "")
        XCTAssertEqual(state.sources.first { $0.id == slow.id }?.rootPath, slow.rootPath)
    }

    func testASourceRemovedWhileItsDriveSleepsStaysRemoved() async throws {
        let folder = try makeFolder()
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        let slow = try makeSource("Slow", in: folder)
        try await state.database.upsertSource(slow)
        state.sources = [slow]
        try FileManager.default.moveItem(atPath: slow.rootPath, toPath: folder.appendingPathComponent("Elsewhere").path)
        let drive = SleepingDrive()
        drive.sleeping = slow.id
        state.onFolderLookupForTesting = { drive.lookUp($0) }
        let lookup = Task { await state.resolveSecurityScopedBookmarksForSources() }
        await eventually { drive.count == 1 }
        await state.removeSource(slow, deleteTracks: true)
        drive.wakeUp()
        let hasMoved = await lookup.value
        XCTAssertFalse(hasMoved)
        XCTAssertTrue(state.sources.isEmpty)
        XCTAssertNil(state.activeSecurityScopedURLs[slow.id])
        let stored = try await state.database.fetchSources()
        XCTAssertTrue(stored.isEmpty)
    }

    /// At launch the songs show before the drive answers, and a folder that moved is followed before anything is scanned.
    func testTheLibraryShowsBeforeASleepingDriveAnswers() async throws {
        let folder = try makeFolder()
        let slow = try makeSource("Slow", in: folder)
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        let drive = SleepingDrive()
        drive.sleeping = slow.id
        state.onFolderLookupForTesting = { drive.lookUp($0) }
        var song = Track(filePath: slow.rootPath + "/1.flac", title: "One")
        song.sourceID = slow.id
        await state.ensureBootstrapped()
        try await state.database.upsertSource(slow)
        try await state.database.upsertTracks([song])
        // The first launch found an empty library. This is the next one.
        try FileManager.default.moveItem(atPath: slow.rootPath, toPath: folder.appendingPathComponent("Moved").path)

        let launch = Task { await state.performBootstrap() }
        let isShown = await eventually { state.allTracks.map(\.title) == ["One"] }
        XCTAssertTrue(isShown, "the library waited for the drive")
        XCTAssertFalse(drive.wasOnMain)
        drive.wakeUp()
        await launch.value
        XCTAssertEqual(state.allTracks.first?.filePath.hasSuffix("/Moved/1.flac"), true)
        XCTAssertEqual(state.sources.first?.rootPath.hasSuffix("/Moved"), true)
        XCTAssertEqual(state.allTracks.first?.isOffline, false)
    }
}
