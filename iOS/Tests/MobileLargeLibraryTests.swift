import Combine
import SonoKeepCore
import XCTest
@testable import SonoKeep

/// A library of 50,000 songs has to feel like one of 50. These tests compare the fast ways with the plain ones and
/// write down how long things take. The limits are wide because GitHub's simulators are slow.
@MainActor
final class MobileLargeLibraryTests: XCTestCase {
    private nonisolated static let words = [
        "Ångström", "Angstrom", "Äther", "Ether", "éclair", "Eclair", "zebra", "Zebra", "Track 2", "Track 10", "track 1",
        "The End", "End", "10 Years", "9 Years", "Привет", "漢字", "ひらがな", "Øresund", "Orient", "Night (Live)", "Night"
    ]

    private nonisolated static func songs(_ count: Int, sameGenre: Bool = false) -> [Track] {
        (0..<count).map { index in
            let word = words[(index &* 7) % words.count]
            let artist = words[(index / 60) % words.count] + " \(index / 600)"
            let album = "\(words[(index / 12) % words.count]) \(index / 24)" + (index % 24 < 12 ? " (Disc 1)" : " [CD 2]")
            return Track(
                filePath: "/Music/\(index / 500)/\(index).flac",
                dateAdded: Date(timeIntervalSince1970: Double(index % 97) * 86_400),
                format: .flac,
                durationSeconds: Double(100 + index % 300),
                isLossless: true,
                title: index % 5 == 0 ? word : "\(word) \(index % 2_000)",
                artists: index % 9 == 0 ? [artist, "Guest"] : [artist],
                album: album,
                genres: [sameGenre ? "Rock" : words[index % 8]],
                trackNumber: index % 12 + 1,
                discNumber: index % 4 == 0 ? index % 3 : nil,
                rating: (index % 6) * 20,
                playCount: index % 11,
                isLoved: index % 13 == 0
            )
        }
    }

    private func seconds(_ work: () -> Void) -> Double {
        let start = Date()
        work()
        return Date().timeIntervalSince(start)
    }

    private func note(_ text: String) {
        print("[50k] \(text)")
        XCTContext.runActivity(named: text) { _ in }
    }

    private func query(
        _ sort: MobileSongSortOption, ascending: Bool = true, filter: MobileSongFilterOption = .all
    ) -> SongListQuery {
        SongListQuery(filter: filter, sort: sort, ascending: ascending, version: 1)
    }

    // MARK: - Songs: sorting, filtering, letters

    /// Compares two songs field by field, as the list did before names had places.
    private nonisolated static func plainlyPrecedes(_ a: Track, _ b: Track, sort: MobileSongSortOption) -> Bool {
        func names(_ lhs: String, _ rhs: String) -> Bool? {
            let result = lhs.localizedStandardCompare(rhs)
            return result == .orderedSame ? nil : result == .orderedAscending
        }
        let title = names(a.displayTitle, b.displayTitle)
        let artist = names(a.artistDisplay, b.artistDisplay)
        let id = a.id.uuidString < b.id.uuidString
        switch sort {
        case .title: return title ?? artist ?? id
        case .artist: return artist ?? title ?? id
        case .album:
            let first = AlbumGrouper.stripDiscSuffix(from: a.album)
            let second = AlbumGrouper.stripDiscSuffix(from: b.album)
            if let album = names(first.baseTitle, second.baseTitle) { return album }
            if let credit = names(AlbumGrouper.resolvedAlbumArtist(for: a), AlbumGrouper.resolvedAlbumArtist(for: b)) {
                return credit
            }
            let firstDisc = (a.discNumber ?? 0) > 0 ? a.discNumber! : (first.inferredDisc ?? 1)
            let secondDisc = (b.discNumber ?? 0) > 0 ? b.discNumber! : (second.inferredDisc ?? 1)
            if firstDisc != secondDisc { return firstDisc < secondDisc }
            let firstNumber = a.trackNumber ?? Int.max
            let secondNumber = b.trackNumber ?? Int.max
            if firstNumber != secondNumber { return firstNumber < secondNumber }
            return title ?? id
        case .recentlyAdded: return a.dateAdded == b.dateAdded ? (title ?? id) : a.dateAdded < b.dateAdded
        case .mostPlayed: return a.playCount == b.playCount ? (title ?? id) : a.playCount < b.playCount
        case .rating: return a.rating == b.rating ? (title ?? id) : a.rating < b.rating
        case .duration:
            let first = a.effectiveDurationSeconds
            let second = b.effectiveDurationSeconds
            return first == second ? (title ?? id) : first < second
        }
    }

    func testSongsKeepExactlyTheirOldOrder() {
        let library = Self.songs(900)
        let order = SongNameOrder()
        for sort in MobileSongSortOption.allCases {
            let expected = library.sorted { Self.plainlyPrecedes($0, $1, sort: sort) }.map(\.id)
            XCTAssertEqual(query(sort).rows(in: library, order: order).map(\.id), expected, "\(sort) ascending")
            XCTAssertEqual(query(sort).rows(in: library).map(\.id), expected, "\(sort) with nothing remembered")
            let backwards = library.sorted { Self.plainlyPrecedes($1, $0, sort: sort) }.map(\.id)
            XCTAssertEqual(query(sort, ascending: false).rows(in: library, order: order).map(\.id), backwards, "\(sort) descending")
        }
        let loved = library.filter(\.isLoved).sorted { Self.plainlyPrecedes($0, $1, sort: .title) }.map(\.id)
        XCTAssertEqual(query(.title, filter: .loved).rows(in: library, order: order).map(\.id), loved)
    }

    func testNamesLearnedLaterFindTheirPlace() {
        let order = SongNameOrder()
        let library = Self.songs(6_000)
        // Few names first, then many, then one: each step joins the names in a different way.
        for count in [30, 5_000, 5_001, 6_000] {
            let part = Array(library.prefix(count))
            let expected = query(.title).rows(in: part).map(\.id)
            XCTAssertEqual(query(.title).rows(in: part, order: order).map(\.id), expected, "\(count) songs")
        }
        // With this many names the sorting is shared between the cores.
        let plain = library.sorted { Self.plainlyPrecedes($0, $1, sort: .title) }.map(\.id)
        XCTAssertEqual(query(.title).rows(in: library).map(\.id), plain)
        let places = order.places(of: Self.words)
        for one in Self.words {
            for other in Self.words {
                let result = one.localizedStandardCompare(other)
                let first = places[one] ?? -1
                let second = places[other] ?? -1
                XCTAssertEqual(result == .orderedAscending, first < second, "\(one), \(other)")
                XCTAssertEqual(result == .orderedSame, first == second, "\(one), \(other)")
            }
        }
    }

    func testLetterIndexIsTheSameAsLookingAtEveryName() {
        let library = Self.songs(900)
        for sort in [MobileSongSortOption.title, .artist, .album] {
            let rows = query(sort).rows(in: library)
            var seen = Set<String>()
            var expected: [AlphabetIndexAnchor] = []
            for (index, track) in rows.enumerated() {
                let letter = LibraryDatabase.alphabetBucket(for: SongListQuery.alphabetKey(for: track, sort: sort))
                if seen.insert(letter).inserted { expected.append(AlphabetIndexAnchor(letter: letter, firstRowIndex: index)) }
            }
            XCTAssertEqual(SongsListView.computeAlphabetAnchors(tracks: rows, sort: sort), expected, "\(sort)")
        }
        var letters = SongLetters()
        for name in ["", " Space", "\u{00A0}x", "1", "é", "e\u{301}", "漢", "\n", "(a)", "ß"] {
            XCTAssertEqual(letters.letter(for: name), LibraryDatabase.alphabetBucket(for: name), name)
        }
    }

    func testSortingFiftyThousandSongs() {
        let library = Self.songs(50_000)
        let order = SongNameOrder()
        let learning = seconds { SongListQuery.learnNames(of: library, in: order) }
        note("names compared for the first time: \(learning) s")
        for sort in MobileSongSortOption.allCases {
            var rows: [Track] = []
            let sorting = seconds { rows = query(sort).rows(in: library, order: order) }
            let letters = seconds { _ = SongsListView.computeAlphabetAnchors(tracks: rows, sort: sort) }
            note("\(sort): \(sorting) s, letters \(letters) s")
            XCTAssertEqual(rows.count, library.count)
            XCTAssertLessThan(sorting, timeLimit(6), "\(sort)")
            XCTAssertLessThan(letters, timeLimit(6), "\(sort)")
        }
    }

    // MARK: - Reading the library

    func testOneLargeGenreAndArtistAreGroupedQuickly() {
        var library = Self.songs(20_000, sameGenre: true)
        for index in library.indices { library[index].albumArtists = ["Various Artists"] }
        let albumIDs = Dictionary(uniqueKeysWithValues: library.enumerated().map { ($1.id, "album \($0 / 12)") })

        var genres: [MobileCategoryGroup] = []
        let genreTime = seconds {
            genres = MobileLibraryStore.buildCategoryGroups(tracks: library, albumsByID: [:], albumIDs: albumIDs) { $0.genres }
        }
        var artists: [MobileArtistGroup] = []
        let artistTime = seconds {
            artists = MobileLibraryStore.buildArtistGroups(albums: [], tracks: library, albumIDs: albumIDs, splitMultiValue: true)
        }
        note("20,000 songs of one genre: \(genreTime) s, of one artist: \(artistTime) s")
        XCTAssertEqual(genres.map(\.name), ["Rock"])
        XCTAssertEqual(genres.first?.tracks.map(\.id), library.map(\.id))
        XCTAssertEqual(artists.map(\.name), ["Various Artists"])
        XCTAssertEqual(artists.first?.tracks.map(\.id), library.map(\.id))
        XCTAssertLessThan(genreTime, timeLimit(4))
        XCTAssertLessThan(artistTime, timeLimit(4))
    }

    // MARK: - Changing songs

    private func makeStore(_ songs: [Track]) async throws -> MobileLibraryStore {
        let database = try LibraryDatabase.inMemory()
        try await database.upsertTracks(songs)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("large-library-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let suite = "large-library-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let store = MobileLibraryStore(
            database: database,
            artworkCache: MobileArtworkCache(cacheDirectory: folder, database: database),
            userDefaults: defaults
        )
        await store.reload()
        return store
    }

    func testAHeartReachesEveryPlaceAndRedrawsTheScreen() async throws {
        let store = try await makeStore(Self.songs(3_000, sameGenre: true))
        let ids = store.tracks.prefix(200).map(\.id)
        let before = store.tracks
        var redraws = 0
        let watcher = store.objectWillChange.sink { redraws += 1 }
        defer { watcher.cancel() }

        let one = seconds { store.applySurgicalTrackPatches(trackIDs: [ids[0]]) { $0.rating = 100 } }
        XCTAssertGreaterThan(redraws, 0)
        let many = seconds { store.applySurgicalTrackPatches(trackIDs: ids) { $0.isLoved = true; $0.rating = 60 } }
        note("3,000 songs of one genre: one song changed in \(one) s, 200 songs in \(many) s")
        XCTAssertLessThan(many, timeLimit(6))

        let changed = Set(ids)
        XCTAssertEqual(store.tracks.map(\.id), before.map(\.id))
        for (index, track) in store.tracks.enumerated() {
            if changed.contains(track.id) {
                XCTAssertEqual(track.rating, 60)
                XCTAssertTrue(track.isLoved)
            } else {
                XCTAssertEqual(track, before[index])
            }
        }
        func check(_ songs: [Track], _ place: String) {
            XCTAssertFalse(songs.isEmpty, place)
            XCTAssertTrue(songs.allSatisfy { store.track(by: $0.id) == $0 }, "\(place) shows an old copy")
        }
        check(store.genres.flatMap(\.tracks), "Genres")
        check(store.genres.flatMap(\.albums).flatMap(\.tracks), "Albums of genres")
        check(store.artists.flatMap(\.tracks), "Artists")
        check(store.artists.flatMap(\.albums).flatMap(\.tracks), "Albums of artists")
        check(store.groupedAlbums.flatMap(\.tracks), "Albums")
        check(store.folders.flatMap(\.allTracksRecursive), "Folders")
    }

    func testThePageOfLovedSongsFollowsEveryChange() async throws {
        let store = try await makeStore(Self.songs(3_000))
        func check(_ place: String) {
            XCTAssertEqual(store.allLovedTracks, store.tracks.filter(\.isLoved), place)
        }
        check("At the start")
        let count = store.allLovedTracks.count
        XCTAssertGreaterThan(count, 128)

        let notLoved = try XCTUnwrap(store.tracks.first { !$0.isLoved }).id
        await store.setLoved(true, for: [notLoved])
        XCTAssertEqual(store.allLovedTracks.count, count + 1)
        check("After a heart")

        store.applySurgicalTrackPatches(trackIDs: [notLoved]) { $0.rating = 100 }
        XCTAssertEqual(store.allLovedTracks.first { $0.id == notLoved }?.rating, 100)
        check("After a rating")

        await store.setLoved(false, for: [notLoved])
        XCTAssertEqual(store.allLovedTracks.count, count)
        await store.reload()
        check("After reading the library again")
    }

    func testSeveralChangedSongsReachThePlayerTogether() async throws {
        let store = try await makeStore(Self.songs(60))
        var calls: [[UUID]] = []
        store.onTrackUpdated = { calls.append([$0.id]) }
        store.onTracksUpdated = { calls.append($0.map(\.id)) }
        let ids = store.tracks.prefix(12).map(\.id)
        await store.setLoved(true, for: ids)
        await store.setRawRating(80, for: [ids[3]])
        XCTAssertEqual(calls, [ids, [ids[3]]])
    }

    func testASongLovedInTheListIsPlayedWithItsHeart() async throws {
        let store = try await makeStore(Self.songs(40))
        let list = store.tracks
        let place = try XCTUnwrap(list.firstIndex { !$0.isLoved })
        let id = list[place].id
        await store.setLoved(true, for: [id])

        var played: [Track] = []
        store.onPlayTracks = { songs, _ in played = songs }
        store.play(tracks: list, startingAt: place)
        await eventually { !played.isEmpty }
        XCTAssertEqual(played.map(\.id), list.map(\.id))
        XCTAssertEqual(played.first { $0.id == id }?.isLoved, true)

        var queued: [Track] = []
        store.onEnqueueLast = { queued = $0 }
        store.addToQueue([list[place]])
        XCTAssertEqual(queued.first?.isLoved, true)
    }

    func testASongPlayedAgainFromTheSameListCountsOn() async throws {
        let store = try await makeStore(Self.songs(40))
        let list = store.tracks
        let plays = list[3].playCount
        store.applySurgicalTrackPatches(trackIDs: [list[3].id]) { $0.playCount = plays + 1 }

        var queued: [Track] = []
        store.onEnqueueLast = { queued = $0 }
        store.addToQueue(list)
        XCTAssertEqual(queued.map(\.id), list.map(\.id))
        XCTAssertEqual(queued[3].playCount, plays + 1)
    }

    func testHomeListsKeepTheirOrder() {
        var library = Self.songs(1_500)
        for index in library.indices {
            if index % 3 == 0 { library[index].lastPlayed = Date(timeIntervalSince1970: Double(index % 40) * 3_600) }
            if index % 26 == 0 { library[index].lovedUpdatedAt = Date(timeIntervalSince1970: Double(index % 7) * 3_600) }
        }
        func title(_ a: Track, _ b: Track) -> Bool {
            a.displayTitle.localizedStandardCompare(b.displayTitle) == .orderedAscending
        }
        let added = library.sorted { $0.dateAdded == $1.dateAdded ? title($0, $1) : $0.dateAdded > $1.dateAdded }
        let played = library.filter { $0.lastPlayed != nil }.sorted { a, b in
            let first = a.lastPlayed ?? .distantPast
            let second = b.lastPlayed ?? .distantPast
            return first == second ? title(a, b) : first > second
        }
        let most = library.filter { $0.playCount > 0 }.sorted { a, b in
            if a.playCount != b.playCount { return a.playCount > b.playCount }
            let first = a.lastPlayed ?? .distantPast
            let second = b.lastPlayed ?? .distantPast
            return first == second ? title(a, b) : first > second
        }
        let loved = library.filter(\.isLoved).sorted { a, b in
            let first = a.lovedUpdatedAt ?? a.dateAdded
            let second = b.lovedUpdatedAt ?? b.dateAdded
            return first == second ? title(a, b) : first > second
        }
        typealias Store = MobileLibraryStore
        XCTAssertEqual(Store.computeRecentlyAddedTracks(from: library, limit: 64).map(\.id), added.prefix(64).map(\.id))
        XCTAssertEqual(Store.computeRecentlyPlayedTracks(from: library, limit: 128).map(\.id), played.prefix(128).map(\.id))
        XCTAssertEqual(Store.computeMostPlayedTracks(from: library, limit: 64).map(\.id), most.prefix(64).map(\.id))
        XCTAssertEqual(Store.computeLovedTracks(from: library, limit: 128).map(\.id), loved.prefix(128).map(\.id))
    }

    // MARK: - Changes that meet each other

    func testPlaylistsAndGroupingChosenDuringARefreshStay() async throws {
        let store = try await makeStore(Self.songs(3_000))
        store.splitMultiValueArtists = false
        let joined = await eventually { !store.artists.contains { $0.name == "Guest" } }
        XCTAssertTrue(joined)
        var names: [String] = []
        for round in 1...6 {
            let refresh = Task { await store.reload() }
            try await Task.sleep(for: .milliseconds(Double(round * round) * 6))
            let name = "Made in round \(round)"
            try await store.createManualPlaylist(name: name, trackIDs: [store.tracks[round].id])
            names.append(name)
            store.groupArtistsByTrackArtist = round.isMultiple(of: 2)
            await refresh.value
            XCTAssertEqual(Set(store.manualPlaylists.map(\.name)), Set(names), "round \(round)")
            let grouped = await eventually {
                store.artists.contains { $0.name == "Guest" } == store.groupArtistsByTrackArtist
            }
            XCTAssertTrue(grouped, "round \(round)")
        }
    }

    func testASmartPlaylistFollowsAHeartWhenAnotherChangeComesRightAfter() async throws {
        let store = try await makeStore(Self.songs(3_000))
        let smart = SmartPlaylist(
            name: "Loved",
            rootGroup: SmartRuleGroup(
                matchMode: .all,
                children: [.predicate(SmartRulePredicate(field: .isLoved, op: .isTrue, value: "true"))]
            )
        )
        try await store.upsertSmartPlaylist(smart)
        let id = try XCTUnwrap(store.tracks.first { !$0.isLoved }?.id)
        store.applySurgicalTrackPatches(trackIDs: [id]) { $0.isLoved = true }
        // The place in a song is saved when it starts, and doesn't matter to playlists.
        store.applySurgicalTrackPatches(trackIDs: [id], refreshSmartPlaylists: false) { $0.resumePositionSeconds = 20 }
        let current = try XCTUnwrap(store.smartPlaylist(by: smart.id))
        let followed = await eventually { store.tracks(for: current).contains { $0.id == id } }
        XCTAssertTrue(followed)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(store.tracks(for: current).contains { $0.id == id }, "An older result must not come back")
    }

    // MARK: - Covers

    func testNamesOfCoverFilesStayTheSame() {
        XCTAssertEqual(
            MobileArtworkCache.sha256Hex(Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        XCTAssertEqual(
            MobileArtworkCache.sha256Hex(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        let time = seconds {
            for index in 0..<2_000 { _ = MobileArtworkCache.pathCacheHash(for: "/Music/Artist/Album/\(index).flac") }
        }
        note("2,000 cover names: \(time) s")
    }
}
