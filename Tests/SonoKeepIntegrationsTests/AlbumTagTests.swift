import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

/// Auto-Tag for whole albums: which songs belong together, which release fits them all, and what would be written.
/// The answers have the form of MusicBrainz' own, the music in them is made up or well known.
final class AlbumTagTests: XCTestCase {
    private static let releaseID = "aaaaaaaa-0000-4000-8000-000000000001"
    private static let otherID = "aaaaaaaa-0000-4000-8000-000000000002"

    /// A music service with a few releases. `busy` answers come first, as on a bad day.
    private final class Service: @unchecked Sendable {
        struct Release { var id: String; var title: String; var artist: String; var date = "1959-08-17"; var discs: [[(String, Double)]]; var artists: [String]? }
        let releases: [Release]
        let busy: LockedBox<Int>
        let onRequest: @Sendable (Int) -> Void
        private(set) lazy var http = MockHTTPClient { [self] in try answer(to: $0) }

        init(_ releases: [Release], busy: Int = 0, onRequest: @escaping @Sendable (Int) -> Void = { _ in }) {
            (self.releases, self.busy, self.onRequest) = (releases, LockedBox(busy), onRequest)
        }

        var matcher: AlbumTagMatcher {
            AlbumTagMatcher(client: MusicBrainzClient(httpClient: http, minRequestInterval: 0, sleepHandler: { _ in try Task.checkCancellation() }))
        }
        var requests: [String] { http.recordedRequests.compactMap { $0.url?.absoluteString.removingPercentEncoding } }

        private func answer(to request: URLRequest) throws -> HTTPResponse {
            onRequest(http.recordedRequests.count)
            if busy.withValue({ $0 -= 1; return $0 >= 0 }) { return HTTPResponse(statusCode: 503) }
            let url = request.url!, asked = url.absoluteString.removingPercentEncoding ?? ""
            func json(_ value: [String: Any]) throws -> HTTPResponse {
                HTTPResponse(statusCode: 200, data: try JSONSerialization.data(withJSONObject: value), url: url)
            }
            func credit(_ name: String) -> [[String: Any]] { [["name": name, "artist": ["id": "artist-\(name)", "name": name]]] }
            func named(_ field: String) -> String? {
                asked.range(of: "\(field):\"").map { String(asked[$0.upperBound...].prefix { $0 != "\"" }) }
            }
            if asked.contains("/release/") {
                guard let release = releases.first(where: { asked.contains($0.id) }) else { return HTTPResponse(statusCode: 404) }
                var number = -1
                var media: [[String: Any]] = []
                for (disc, songs) in release.discs.enumerated() {
                    var tracks: [[String: Any]] = []
                    for (place, song) in songs.enumerated() {
                        number += 1
                        let recording: [String: Any] = ["id": "recording-\(release.id)-\(number)", "title": song.0]
                        let track: [String: Any] = [
                            "id": "t\(number)", "position": place + 1, "number": "\(place + 1)", "title": song.0, "length": Int(song.1 * 1_000),
                            "artist-credit": credit(release.artists?[number] ?? release.artist), "recording": recording
                        ]
                        tracks.append(track)
                    }
                    let medium: [String: Any] = ["position": disc + 1, "track-count": songs.count, "tracks": tracks]
                    media.append(medium)
                }
                let genres: [[String: Any]] = [["name": "modal jazz", "count": 9], ["name": "cool jazz", "count": 5]]
                let group: [String: Any] = ["id": "group-\(release.id)", "first-release-date": release.date]
                let whole: [String: Any] = [
                    "id": release.id, "title": release.title, "date": release.date, "artist-credit": credit(release.artist),
                    "genres": genres, "release-group": group, "media": media
                ]
                return try json(whole)
            }
            var found: [[String: Any]] = []
            if asked.contains("/release?") {
                let album = named("release")?.lowercased(), artist = named("artist")?.lowercased()
                for release in releases {
                    if let album, !release.title.lowercased().contains(album) { continue }
                    if let artist, !release.artist.lowercased().contains(artist) { continue }
                    let count: Int = release.discs.joined().count
                    let hit: [String: Any] = [
                        "id": release.id, "title": release.title, "score": 100, "date": release.date, "track-count": count,
                        "artist-credit": credit(release.artist)
                    ]
                    found.append(hit)
                }
                return try json(["releases": found])
            }
            // Songs by title
            let title = named("recording")?.lowercased() ?? "", artist = named("artist")?.lowercased()
            for release in releases {
                for (place, song) in release.discs.joined().enumerated() where song.0.lowercased() == title {
                    let by = release.artists?[place] ?? release.artist
                    if let artist, by.lowercased() != artist { continue }
                    let on: [String: Any] = ["id": release.id, "title": release.title, "date": release.date]
                    let hit: [String: Any] = [
                        "id": "recording-\(release.id)-\(place)", "title": song.0, "score": 100, "artist-credit": credit(by), "releases": [on]
                    ]
                    found.append(hit)
                }
            }
            return try json(["recordings": found])
        }
    }

    private static let blue: [(String, Double)] = [
        ("So What", 562), ("Freddie Freeloader", 589), ("Blue in Green", 337), ("All Blues", 693), ("Flamenco Sketches", 566)
    ]
    private static let kindOfBlue = Service.Release(id: releaseID, title: "Kind of Blue", artist: "Miles Davis", discs: [blue])

    private func songs(
        _ list: [(String, Double)], in folder: String = "/Music/Miles Davis/Kind of Blue", album: String = "Kind of Blue", artist: String = "Miles Davis",
        change: (inout Track, Int) -> Void = { _, _ in }
    ) -> [Track] {
        list.enumerated().map { place, song in
            var track = Track(
                filePath: "\(folder)/\(String(format: "%02d", place + 1)) \(song.0).mp3", durationSeconds: song.1,
                title: song.0, artists: artist.isEmpty ? [] : [artist], album: album, trackNumber: place + 1
            )
            change(&track, place)
            return track
        }
    }

    private func onlyGroup(_ tracks: [Track], file: StaticString = #filePath, line: UInt = #line) throws -> AlbumTagGroup {
        let groups = AlbumTagGrouper.groups(of: tracks)
        XCTAssertEqual(groups.count, 1, file: file, line: line)
        return try XCTUnwrap(groups.first, file: file, line: line)
    }

    private func bestPlan(_ service: Service, _ group: AlbumTagGroup, file: StaticString = #filePath, line: UInt = #line) async throws -> (AlbumTagFit, AlbumTagPlan) {
        let choices = try await service.matcher.choices(for: group)
        let fit = try XCTUnwrap(choices.first?.fit, file: file, line: line)
        return (fit, AlbumTagPlan(group: group, fit: fit))
    }

    // MARK: - Finding the release

    func testACompleteAlbum() async throws {
        let service = Service([
            Service.Release(id: Self.otherID, title: "Kind of Blue (Legacy Edition)", artist: "Miles Davis", date: "2009-01-20", discs: [Self.blue + [("Love for Sale", 708)]]),
            Self.kindOfBlue
        ])
        let group = try onlyGroup(songs(Self.blue) { song, _ in song.genres = ["Jazz"] })
        let (fit, plan) = try await bestPlan(service, group)
        XCTAssertEqual(fit.release.id, Self.releaseID, "The release with exactly these songs, and not the one with one more")
        XCTAssertTrue(fit.isSure(for: group))
        XCTAssertTrue(fit.isComplete(for: group))
        XCTAssertEqual(service.requests.count, 2, "One search and one release. MusicBrainz allows one request a second")

        let genre = try XCTUnwrap(plan.sharedFields.first { $0.field == .genre })
        XCTAssertEqual([genre.oldValues, [genre.newValue]], [["Jazz"], ["Modal Jazz; Cool Jazz"]])
        XCTAssertFalse(genre.isSelected, "The listener's own genre stays")
        let written = plan.applied(to: group.tracks)
        XCTAssertEqual(written.map(\.genres), Array(repeating: ["Jazz"], count: 5))
        XCTAssertEqual(written.map(\.albumArtists), Array(repeating: ["Miles Davis"], count: 5))
        XCTAssertEqual(written.map(\.trackTotal), Array(repeating: 5, count: 5))
        XCTAssertEqual(written.map(\.musicBrainzRecordingID), (0..<5).map { "recording-\(Self.releaseID)-\($0)" })
    }

    func testOneSongMissing() async throws {
        let service = Service([Self.kindOfBlue])
        let four = songs(Self.blue).filter { $0.trackNumber != 3 }
        let group = try onlyGroup(four)
        let (fit, _) = try await bestPlan(service, group)
        XCTAssertEqual(four.map { fit.places[$0.id] }, [0, 1, 3, 4])
        XCTAssertEqual(fit.missing, 1)
        XCTAssertTrue(fit.isSure(for: group))
        XCTAssertFalse(fit.isComplete(for: group))
    }

    func testASongThatIsNotOnTheReleaseStaysAsItIs() async throws {
        let service = Service([Self.kindOfBlue])
        let group = try onlyGroup(songs(Self.blue + [("My Own Demo", 41)]))
        let (fit, plan) = try await bestPlan(service, group)
        XCTAssertEqual(fit.places.count, 5)
        XCTAssertFalse(fit.isSure(for: group), "Somebody should look at it first")
        XCTAssertNil(plan.songs.last?.changes)
        XCTAssertEqual(plan.applied(to: group.tracks).count, 5)
    }

    func testTwoDiscs() async throws {
        let first = [("Intro", 60.0), ("Night", 200), ("Rain", 210)], second = [("Intro", 62.0), ("Day", 180), ("Sun", 240)]
        let service = Service([Service.Release(id: Self.releaseID, title: "Night and Day", artist: "The Band", discs: [first, second])])
        let inFolders = songs(first, in: "/M/Night and Day/CD1", album: "Night and Day (Disc 1)", artist: "The Band")
            + songs(second, in: "/M/Night and Day/CD2", album: "Night and Day (Disc 2)", artist: "The Band")
        let group = try onlyGroup(inFolders)
        let (fit, plan) = try await bestPlan(service, group)
        XCTAssertEqual(inFolders.map { fit.places[$0.id] }, [0, 1, 2, 3, 4, 5])
        let written = plan.applied(to: inFolders)
        XCTAssertEqual(written.map(\.discNumber), [1, 1, 1, 2, 2, 2])
        XCTAssertEqual(Set(written.map(\.album)), ["Night and Day"])

        // The same album counted from 1 to 6 in one folder
        let through = songs(first + second, in: "/M/Night and Day", album: "Night and Day", artist: "The Band")
        let (throughFit, throughPlan) = try await bestPlan(service, try onlyGroup(through))
        XCTAssertEqual(through.map { throughFit.places[$0.id] }, [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(throughPlan.applied(to: through).map(\.trackNumber), [1, 2, 3, 1, 2, 3])
    }

    func testACompilation() async throws {
        let list = [("Red", 201.0), ("Green", 185), ("Yellow", 230), ("White", 199)], artists = ["Anna", "Ben", "Chor", "Dora"]
        let service = Service([Service.Release(id: Self.releaseID, title: "Summer Hits", artist: "Various Artists", discs: [list], artists: artists)])
        let tracks = songs(list, in: "/M/Summer Hits", album: "Summer Hits") { song, place in song.artists = [artists[place]] }
        let group = try onlyGroup(tracks)
        XCTAssertEqual(group.artist, "", "No single artist leads to a collection")
        let (fit, plan) = try await bestPlan(service, group)
        XCTAssertTrue(fit.isSure(for: group))
        let written = plan.applied(to: tracks)
        XCTAssertEqual(written.map(\.artists), artists.map { [$0] })
        XCTAssertEqual(Set(written.map(\.albumArtists)), [["Various Artists"]])

        // The same collection filed by artist
        let filed = tracks.map { song in
            var song = song
            song.filePath = "/M/\(song.primaryArtist)/Summer Hits/\(song.title).mp3"
            song.albumArtists = ["Various Artists"]
            return song
        }
        XCTAssertEqual(AlbumTagGrouper.groups(of: filed).map(\.tracks.count), [4])
    }

    func testWrongTitlesAreFoundByLengthAndNumber() async throws {
        let service = Service([Self.kindOfBlue])
        let tracks = songs(Self.blue) { song, place in song.title = "Track \(place + 1)" }
        let group = try onlyGroup(tracks)
        let (fit, plan) = try await bestPlan(service, group)
        XCTAssertEqual(tracks.map { fit.places[$0.id] }, [0, 1, 2, 3, 4])
        XCTAssertEqual(plan.applied(to: tracks).map(\.title), Self.blue.map(\.0))
        XCTAssertTrue(fit.isSure(for: group), "“Track 1” is no title, and every length fits")

        // Titles that say something else: the songs are found, but somebody should look first.
        let wrong = songs(Self.blue) { song, place in song.title = ["Apple", "Orange", "Cherry", "Lemon", "Plum"][place] }
        let wrongGroup = try onlyGroup(wrong)
        let (wrongFit, _) = try await bestPlan(service, wrongGroup)
        XCTAssertEqual(wrong.map { wrongFit.places[$0.id] }, [0, 1, 2, 3, 4])
        XCTAssertFalse(wrongFit.isSure(for: wrongGroup))
    }

    func testSwappedTitlesAndNoTagsAtAll() async throws {
        let service = Service([Self.kindOfBlue])
        // No numbers and another order: the titles and lengths decide.
        let mixed = songs(Self.blue) { song, place in
            song.trackNumber = nil
            song.filePath = "/Music/Kind of Blue/\(["e", "d", "c", "b", "a"][place]).mp3"
        }
        let (fit, _) = try await bestPlan(service, try onlyGroup(mixed))
        XCTAssertEqual(mixed.map { fit.places[$0.id] }, [0, 1, 2, 3, 4])

        let bare = songs(Self.blue, in: "/Music/Miles Davis - Kind of Blue (1959) [FLAC]", album: "", artist: "") { song, _ in
            (song.title, song.trackNumber) = ("", nil)
        }
        let group = try onlyGroup(bare)
        XCTAssertEqual([group.artist, group.album], ["Miles Davis", "Kind of Blue"])
        let (bareFit, _) = try await bestPlan(service, group)
        XCTAssertEqual(bare.map { bareFit.places[$0.id] }, [0, 1, 2, 3, 4])
        XCTAssertTrue(bareFit.isSure(for: group))
    }

    func testAWrongAlbumNameIsFoundByTheSongs() async throws {
        let service = Service([Self.kindOfBlue])
        let group = try onlyGroup(songs(Self.blue, in: "/Music/stuff", album: "Jazz Folder 7"))
        let (fit, plan) = try await bestPlan(service, group)
        XCTAssertEqual(fit.release.id, Self.releaseID)
        XCTAssertEqual(fit.places.count, 5)
        XCTAssertEqual(plan.sharedFields.first?.newValue, "Kind of Blue")
    }

    func testNamesInJapaneseAndCyrillic() async throws {
        let japanese = [("夜の踊り子", 258.0), ("ミュージック", 301), ("朝の歌", 190)], russian = [("Группа крови", 285.0), ("Звезда по имени Солнце", 225), ("Кукушка", 398)]
        for (title, artist, list) in [("魚図鑑", "サカナクション", japanese), ("Группа крови", "Кино", russian)] {
            let service = Service([Service.Release(id: Self.releaseID, title: title, artist: artist, discs: [list])])
            let tracks = songs(list, in: "/M/\(artist)/\(title)", album: title, artist: artist) { song, place in song.trackNumber = nil; song.filePath = "/M/\(title)/\(9 - place)x.mp3" }
            let group = try onlyGroup(tracks)
            let (fit, _) = try await bestPlan(service, group)
            XCTAssertEqual(tracks.map { fit.places[$0.id] }, [0, 1, 2], title)
            XCTAssertTrue(fit.isSure(for: group), title)
        }
    }

    func testAnotherAlbumIsNotOfferedAsAFit() async throws {
        let other = Service.Release(id: Self.releaseID, title: "Kind of Blue", artist: "Miles Davis", discs: [[("Hello", 100), ("Goodbye", 120), ("Later", 140), ("Never", 160), ("Ever", 180)]])
        let group = try onlyGroup(songs(Self.blue))
        let fit = try await Service([other]).matcher.choices(for: group).first?.fit
        XCTAssertFalse(fit?.isSure(for: group) ?? false)
        let nothing = try await Service([]).matcher.choices(for: group)
        XCTAssertTrue(nothing.isEmpty)
    }

    func testTheReleaseNamedInTheTagsNeedsOneRequest() async throws {
        let service = Service([Self.kindOfBlue])
        let group = try onlyGroup(songs(Self.blue) { song, _ in song.musicBrainzReleaseID = Self.releaseID })
        _ = try await bestPlan(service, group)
        XCTAssertEqual(service.requests.count, 1)
        // A release that MusicBrainz has removed
        let gone = try onlyGroup(songs(Self.blue) { song, _ in song.musicBrainzReleaseID = Self.otherID })
        let (fit, _) = try await bestPlan(service, gone)
        XCTAssertEqual(fit.release.id, Self.releaseID)
    }

    func testAdditionsInNamesDoNotMatter() async throws {
        let tracks = songs(Self.blue, album: "Kind of Blue (Remastered) [320 kbps]") { song, _ in song.title += " (Remastered 2009)" }
        let group = try onlyGroup(tracks), service = Service([Self.kindOfBlue])
        let (fit, _) = try await bestPlan(service, group)
        XCTAssertEqual(tracks.map { fit.places[$0.id] }, [0, 1, 2, 3, 4])
        XCTAssertTrue(fit.isSure(for: group))
        XCTAssertEqual(AlbumTagGrouper.withoutAdditions("(What's the Story) Morning Glory?"), "Morning Glory?")
        XCTAssertEqual(AlbumTagGrouper.withoutAdditions("[Untitled]"), "[Untitled]")
    }

    func testWhatWasFoundStaysWhenTheServiceStopsAnswering() async throws {
        let other = Service.Release(id: Self.otherID, title: "Kind of Blue", artist: "Miles Davis", date: "1997", discs: [Self.blue + [("Take 2", 300)]])
        let group = try onlyGroup(songs(Self.blue + [("My Demo", 50)]))
        let busy = LockedBox(false)
        let service = Service([Self.kindOfBlue, other])
        let http = MockHTTPClient { request in
            let asksForRelease = request.url?.path.contains("/release/") == true
            if busy.value { return HTTPResponse(statusCode: 503) }
            if asksForRelease { busy.withValue { $0 = true } }
            return try await service.http.send(request)
        }
        let matcher = AlbumTagMatcher(client: MusicBrainzClient(httpClient: http, minRequestInterval: 0, sleepHandler: { _ in }))
        let choices = try await matcher.choices(for: group)
        XCTAssertEqual(choices.count, 2)
        XCTAssertNotNil(choices.first?.fit)
    }

    // MARK: - Groups

    func testWhichSongsBelongTogether() {
        // Two albums in one folder, a song without an album in a folder with one album, and the same album as MP3 and FLAC
        let two = songs(Self.blue, in: "/M/mix", album: "One") + songs(Self.blue, in: "/M/mix", album: "Two")
        XCTAssertEqual(AlbumTagGrouper.groups(of: two).map(\.tracks.count), [5, 5])
        XCTAssertEqual(AlbumTagGrouper.groups(of: songs(Self.blue) { song, place in if place == 2 { song.album = "" } }).map(\.tracks.count), [5])
        let flac = songs(Self.blue).map { song in
            var song = song
            song.id = UUID()
            song.filePath = song.filePath.replacingOccurrences(of: ".mp3", with: ".flac")
            return song
        }
        XCTAssertEqual(AlbumTagGrouper.groups(of: songs(Self.blue) + flac).map(\.tracks.count), [5, 5])
        // One album between loose songs takes none of them in
        let loose = songs((0..<20).map { ("Loose \($0)", 200) }, in: "/M/mix", album: "", artist: "")
        XCTAssertEqual(AlbumTagGrouper.groups(of: songs(Self.blue, in: "/M/mix") + loose).map(\.tracks.count), [5, 20])
        // Part 1 and part 2 are two albums, disc 1 and disc 2 are one
        XCTAssertEqual(AlbumTagGrouper.withoutDisc("Hits [CD 2]"), "Hits")
        XCTAssertEqual(AlbumTagGrouper.withoutDisc("Hits, Vol. 2"), "Hits, Vol. 2")
        XCTAssertEqual(AlbumTagGrouper.withoutDisc("Abcd 2"), "Abcd 2")
        XCTAssertNil(AlbumTagGrouper.discNumber(ofFolder: "CDs of 1999"))
        XCTAssertNil(AlbumTagGrouper.discNumber(ofFolder: "Disco 2000"))
        XCTAssertEqual(AlbumTagGrouper.discNumber(ofFolder: "Disc 2 - Live"), 2)
    }

    // MARK: - What is written

    func testSingleFieldsSongsLeftOutAndCorrections() async throws {
        let tracks = songs(Self.blue) { song, place in song.title = "Track \(place + 1)"; song.year = place == 1 ? nil : 1958; song.genres = place == 0 ? ["Jazz"] : [] }
        let group = try onlyGroup(tracks)
        var (_, plan) = try await bestPlan(Service([Self.kindOfBlue]), group)
        let year = try XCTUnwrap(plan.sharedFields.first { $0.field == .releaseDate })
        XCTAssertFalse(year.isSelected, "The same album with a later date: the year of the tags stays")
        XCTAssertNil(plan.songs[1].changes?.items.first { $0.entry.field == .releaseDate })
        plan.setIncluded(false, song: tracks[4].id)
        plan.set(.title, ofSong: tracks[0].id, value: "So What (Mono)")
        plan.set(.title, ofSong: tracks[2].id, selected: false)
        plan.setShared(.albumArtist, value: "Miles Davis Sextet")
        plan.setShared(.trackTotal, value: "five")
        let written = plan.applied(to: tracks)
        XCTAssertEqual(written.map(\.title), ["So What (Mono)", "Freddie Freeloader", "Track 3", "All Blues"])
        XCTAssertEqual(Set(written.map(\.albumArtists)), [["Miles Davis Sextet"]])
        XCTAssertEqual(written.map(\.year), Array(repeating: 1958, count: 4), "All songs of the album keep one year")
        XCTAssertEqual(written.map(\.trackTotal), [nil, nil, nil, nil], "A word is no number, so the field stays as it is")
        XCTAssertEqual(written.map(\.genres), [["Jazz"], ["Modal Jazz", "Cool Jazz"], ["Modal Jazz", "Cool Jazz"], ["Modal Jazz", "Cool Jazz"]])

        plan.setShared(.albumArtist, value: " ")
        XCTAssertEqual(Set(plan.applied(to: tracks).map(\.albumArtists)), [[]], "An emptied field is not written")

        // Rated while the window was open: the change goes on top of the song as it is now.
        var rated = tracks
        rated[0].rating = 100
        XCTAssertEqual(plan.applied(to: rated).first?.rating, 100)
    }

    func testSpacesInANumberDoNotEraseIt() async throws {
        let tracks = songs(Self.blue) { song, _ in (song.year, song.trackTotal) = (1999, 9) }
        var (_, plan) = try await bestPlan(Service([Self.kindOfBlue]), try onlyGroup(tracks))
        plan.setShared(.year, value: "1970 ")
        plan.setShared(.trackTotal, value: " 10")
        plan.setShared(.albumArtist, value: " ; ")
        let written = plan.applied(to: tracks)
        XCTAssertEqual(Set(written.map(\.year)), [1970])
        XCTAssertEqual(Set(written.map(\.trackTotal)), [10])
        XCTAssertFalse(plan.sharedFields.contains { $0.field == .albumArtist && $0.isSelected }, "Nothing but a separator is no name")
    }

    func testAFieldShownForTheAlbumIsTickedForAllOrNone() async throws {
        let tracks = songs(Self.blue) { song, place in song.genres = place == 2 ? [] : ["Jazz"] }
        let (_, plan) = try await bestPlan(Service([Self.kindOfBlue]), try onlyGroup(tracks))
        XCTAssertNil(plan.sharedFields.first { $0.field == .genre }, "One song would get it and four not, so it stands under each song")
        for field in plan.sharedFields {
            let ticks = plan.songs.compactMap { $0.changes?.items.first { $0.entry.field == field.field && $0.entry.customKey == field.customKey }?.isSelected }
            XCTAssertEqual(Set(ticks), [field.isSelected])
        }
    }

    func testAnotherSongInTheSamePlaceIsNotSure() async throws {
        var list = Self.blue
        list[4].0 = "Whiskey Lullaby"
        let group = try onlyGroup(songs(list))
        let (fit, _) = try await bestPlan(Service([Self.kindOfBlue]), group)
        XCTAssertFalse(fit.isSure(for: group), "Same number and length, but a different title: somebody should look")
    }

    func testAnAlbumInDiscsKeepsItsOriginalYear() async throws {
        var edition = Self.kindOfBlue
        edition.date = "1997-03-25"
        let tracks = songs(Self.blue, album: "Kind of Blue (Disc 1)") { song, place in song.year = place == 3 ? nil : 1959 }
        let (_, plan) = try await bestPlan(Service([edition]), try onlyGroup(tracks))
        XCTAssertEqual(plan.applied(to: tracks).map(\.year), Array(repeating: 1959, count: 5))
    }

    func testTwoAlbumsWithOneNameInOneFolder() {
        let queen = songs(Self.blue, in: "/M/all", album: "Greatest Hits", artist: "Queen"), abba = songs(Self.blue, in: "/M/all", album: "Greatest Hits", artist: "ABBA")
        XCTAssertEqual(AlbumTagGrouper.groups(of: queen + abba).map(\.artist), ["Queen", "ABBA"])
    }

    func testASimpleGenreStaysInTheSingleSongWindowToo() {
        let matcher = AutoTagMatcher()
        let found = AutoTagCandidate(sourceName: "MusicBrainz", confidence: 1, title: "So What", genres: ["Modal Jazz", "Cool Jazz"])
        var song = Track(filePath: "/a.mp3", title: "So What", genres: ["Jazz"])
        var plan = matcher.buildDiffPlan(for: song, candidate: found)
        XCTAssertEqual(plan.applySelected(to: song).genres, ["Jazz"])
        plan.setSelected(true, forField: .genre)
        XCTAssertEqual(plan.applySelected(to: song).genres, ["Modal Jazz", "Cool Jazz"])
        song.genres = []
        XCTAssertEqual(matcher.buildDiffPlan(for: song, candidate: found).applySelected(to: song).genres, ["Modal Jazz", "Cool Jazz"])
    }

    // MARK: - A bad day

    func testABusyServiceIsAskedAgainAndThenNamed() async throws {
        let group = try onlyGroup(songs(Self.blue))
        let (fit, _) = try await bestPlan(Service([Self.kindOfBlue], busy: 6), group)
        XCTAssertEqual(fit.release.id, Self.releaseID)
        do {
            _ = try await Service([Self.kindOfBlue], busy: .max).matcher.choices(for: group)
            XCTFail("“Nothing found” would be wrong")
        } catch {
            XCTAssertTrue("\(error)".contains("503"), "\(error)")
        }
    }

    func testCancelledInTheMiddleAsksNothingMore() async throws {
        let group = try onlyGroup(songs(Self.blue))
        let running = LockedBox<Task<[AlbumTagChoice], Error>?>(nil)
        let started = expectation(description: "started")
        let service = Service([Self.kindOfBlue]) { _ in
            while running.value == nil { usleep(1_000) }
            running.value?.cancel()
        }
        let matcher = service.matcher
        running.withValue { $0 = Task { started.fulfill(); return try await matcher.choices(for: group) } }
        await fulfillment(of: [started], timeout: 5)
        let answer = await running.value?.result
        XCTAssertThrowsError(try answer?.get())
        XCTAssertEqual(service.requests.count, 1)
    }

    func testThreeHundredAlbumsInOneGo() async throws {
        var albums: [Service.Release] = []
        for number in 0..<300 {
            var list: [(String, Double)] = []
            for song in 0..<12 {
                let seconds: Int = 120 + (song * 37 + number * 11) % 200
                list.append(("Song \(song) of \(number)", Double(seconds)))
            }
            let id: String = String(format: "aaaaaaaa-0000-4000-8000-%012d", number)
            albums.append(Service.Release(id: id, title: "Album \(number) end", artist: "Band \(number)", discs: [list]))
        }
        let service = Service(albums)
        var all: [Track] = []
        for album in albums { all += songs(album.discs[0], in: "/M/\(album.artist)/\(album.title)", album: album.title, artist: album.artist) }
        let groups = AlbumTagGrouper.groups(of: all.shuffled())
        XCTAssertEqual(groups.count, 300)
        let matcher = service.matcher
        var right = 0
        for group in groups {
            guard let fit = try await matcher.choices(for: group).first?.fit, fit.isSure(for: group), fit.release.title == group.album else { continue }
            if group.tracks.allSatisfy({ song in fit.places[song.id].map { fit.release.tracks[$0].title == song.title } ?? false }) { right += 1 }
        }
        XCTAssertEqual(right, 300)
        XCTAssertEqual(service.requests.count, 600, "Two requests an album, so 300 albums take about eleven minutes")
    }

    func testTheBestPairsAreReallyTheBest() {
        func sum(_ worth: [[Double]], _ pairs: [(Int, Int)]) -> Double { pairs.reduce(0) { $0 + worth[$1.0][$1.1] } }
        func best(_ worth: [[Double]], _ row: Int = 0, _ used: Set<Int> = []) -> Double {
            guard row < worth.count else { return 0 }
            return worth[row].indices.filter { !used.contains($0) }.map { worth[row][$0] + best(worth, row + 1, used.union([$0])) }.max() ?? 0
        }
        for _ in 0..<200 {
            let rows = Int.random(in: 1...5), width = Int.random(in: rows...6)
            let worth = (0..<rows).map { _ in (0..<width).map { _ in Double.random(in: 0...1) } }
            XCTAssertEqual(sum(worth, AlbumTagMatcher.bestPairs(worth)), best(worth), accuracy: 1e-9)
            let turned = (0..<width).map { column in worth.map { $0[column] } }
            XCTAssertEqual(sum(turned, AlbumTagMatcher.bestPairs(turned)), best(worth), accuracy: 1e-9)
        }
    }

    // MARK: - What a second reader found

    func testACorrectionReachesTheSongsThatWereRightAlready() async throws {
        let tracks = songs(Self.blue) { song, place in song.album = place < 3 ? "Kind of Blue" : "Kind Of Blue" }
        var (_, plan) = try await bestPlan(Service([Self.kindOfBlue]), try onlyGroup(tracks))
        for typed in ["Kind of Blu", "Kind of Blue (Mono)"] { plan.setShared(.album, value: typed) }
        XCTAssertEqual(Set(plan.applied(to: tracks).map(\.album)), ["Kind of Blue (Mono)"], "Or the album falls apart")
        XCTAssertEqual(plan.sharedFields.first { $0.field == .album }?.songCount, 5)
    }

    func testACorrectedYearReachesTheDateAndTheOtherWayRound() async throws {
        var newer = Self.kindOfBlue
        newer.date = "1997-03-25"
        let tracks = songs(Self.blue)
        var (_, plan) = try await bestPlan(Service([newer]), try onlyGroup(tracks))
        for typed in ["199", "19", "195", "1959"] { plan.setShared(.year, value: typed) }
        var written = plan.applied(to: tracks)
        XCTAssertEqual(Set(written.map(\.year)), [1959])
        XCTAssertEqual(Set(written.map(\.releaseDate)), ["1959"], "A file keeps the date, and the year is its beginning")
        plan.setShared(.releaseDate, value: "1960-01-02")
        written = plan.applied(to: tracks)
        XCTAssertEqual(Set(written.map(\.year)), [1960])
        XCTAssertEqual(Set(written.map(\.releaseDate)), ["1960-01-02"])
    }

    func testAYearAloneDoesNotReplaceTheWholeDate() async throws {
        var release = Self.kindOfBlue
        release.date = "1959"
        let tracks = songs(Self.blue) { song, _ in (song.year, song.releaseDate) = (1959, "1959-08-17") }
        let (_, plan) = try await bestPlan(Service([release]), try onlyGroup(tracks))
        XCTAssertEqual(Set(plan.applied(to: tracks).map(\.releaseDate)), ["1959-08-17"])
    }

    func testAnotherTakeOfASongIsNotTicked() async throws {
        let tracks = songs(Self.blue) { song, place in
            if place == 2 { (song.title, song.durationSeconds) = ("Blue in Green (Live)", 600) }
        }
        let group = try onlyGroup(tracks)
        let (fit, _) = try await bestPlan(Service([Self.kindOfBlue]), group)
        XCTAssertFalse(fit.isSure(for: group), "Minutes longer than the one on the release")
    }

    func testWhatWasEditedSinceTheSearchStays() async throws {
        let tracks = songs(Self.blue) { song, place in if place == 0 { song.title = "So Wat" } }
        let (_, plan) = try await bestPlan(Service([Self.kindOfBlue]), try onlyGroup(tracks))
        XCTAssertEqual(plan.applied(to: tracks).first?.title, "So What")
        var now = tracks
        now[0].title = "So What (my take)"
        XCTAssertEqual(plan.applied(to: now).first?.title, "So What (my take)", "Nobody has seen this value in the window")
        now = tracks
        now[0].rating = 5
        XCTAssertEqual(plan.applied(to: now).first?.title, "So What", "A rating has nothing to do with the title")
    }

    func testACollectionDoesNotLendTheYearOfOneSongToAnother() async throws {
        let release = Service.Release(id: Self.releaseID, title: "Summer Hits", artist: "Various Artists", date: "1999-05-01", discs: [Self.blue])
        let years: [Int?] = [1977, 1983, 1969, 1991, nil]
        let tracks = songs(Self.blue, in: "/M/Summer Hits", album: "Summer Hits") { song, place in
            song.year = years[place]
            song.artists = ["Singer \(place)"]
        }
        let (_, plan) = try await bestPlan(Service([release]), try onlyGroup(tracks))
        XCTAssertNotEqual(plan.applied(to: tracks).last?.year, 1977)
    }

    func testARecordingThatIsTwiceOnAReleaseKeepsItsNumber() throws {
        let places = [3, 5, 12].map { number in
            MusicBrainzReleaseTrack(
                discNumber: 1, discTotal: 1, trackNumber: number, trackTotalOnDisc: 12, title: "Theme", artists: ["A"], recordingID: "theme", durationSeconds: 60
            )
        }
        let release = MusicBrainzReleaseDetail(id: Self.releaseID, title: "X", albumArtists: ["A"], tracks: places)
        let song = Track(
            filePath: "/M/X/12 Theme.mp3", durationSeconds: 60, title: "Theme", artists: ["A"], album: "X", trackNumber: 12, musicBrainzRecordingID: "theme"
        )
        XCTAssertEqual(AlbumTagMatcher.fit(release, to: try onlyGroup([song])).places[song.id], 2)
    }

    // MARK: - What a third reader found

    func testACorrectedDateReachesAYearThatWasRightBefore() async throws {
        var newer = Self.kindOfBlue
        newer.date = "1997-03-25"
        let tracks = songs(Self.blue) { song, _ in song.year = 1997 }
        var (_, plan) = try await bestPlan(Service([newer]), try onlyGroup(tracks))
        plan.setShared(.releaseDate, value: "1959-08-17")
        let written = plan.applied(to: tracks)
        XCTAssertEqual(Set(written.map(\.releaseDate)), ["1959-08-17"])
        XCTAssertEqual(Set(written.map(\.year)), [1959], "The library would say 1997 and the file 1959")
        XCTAssertEqual(plan.sharedFields.first { $0.field == .year }?.newValue, "1959", "And the window shows it")

        // The album keeps its older year, so the year is not ticked. The corrected date would leave it behind.
        let older = songs(Self.blue) { song, _ in song.year = 1959 }
        (_, plan) = try await bestPlan(Service([newer]), try onlyGroup(older))
        plan.setShared(.releaseDate, value: "1960-01-02")
        XCTAssertEqual(Set(plan.applied(to: older).map(\.year)), [1960])
    }

    func testACorrectedYearKeepsTheWholeDateOfThatYear() async throws {
        var newer = Self.kindOfBlue
        (newer.date, newer.title) = ("1997-03-25", "Kind of Blue (Remastered)")
        let tracks = songs(Self.blue) { song, _ in (song.year, song.releaseDate) = (1959, "1959-08-17") }
        var (_, plan) = try await bestPlan(Service([newer]), try onlyGroup(tracks))
        for typed in ["199", "19", "195", "1959"] { plan.setShared(.year, value: typed) }
        XCTAssertEqual(Set(plan.applied(to: tracks).map(\.releaseDate)), ["1959-08-17"])
        for typed in ["195", "1997"] { plan.setShared(.year, value: typed) }
        XCTAssertEqual(Set(plan.applied(to: tracks).map(\.releaseDate)), ["1997-03-25"], "Typed back, it is the date of the release again")
    }

    func testALongerTakeDoesNotGetTheNameOfAnotherSong() async throws {
        let list: [(String, Double)] = [("So What", 562), ("Interlude One", 60), ("All Blues", 693), ("Interlude Two", 75), ("Flamenco Sketches", 566), ("Freddie Freeloader", 589)]
        var release = Self.kindOfBlue
        release.discs = [list]
        // The fourth song is not there, and the second has 15 seconds of silence at its end.
        let tracks = songs(list) { song, place in if place == 1 { song.durationSeconds = 75 } }.filter { $0.trackNumber != 4 }
        let group = try onlyGroup(tracks)
        let (fit, plan) = try await bestPlan(Service([release]), group)
        XCTAssertEqual(fit.places[tracks[1].id], 1)
        XCTAssertEqual(plan.applied(to: tracks)[1].title, "Interlude One")
        XCTAssertFalse(fit.isSure(for: group))
    }

    func testAYearThatWasEditedSinceTheSearchIsNotReplacedByTheDate() async throws {
        var newer = Self.kindOfBlue
        newer.date = "1997-03-25"
        let tracks = songs(Self.blue)
        let (_, plan) = try await bestPlan(Service([newer]), try onlyGroup(tracks))
        var now = tracks
        now[0].year = 1959
        let written = try XCTUnwrap(plan.applied(to: now).first)
        XCTAssertEqual(written.year, 1959)
        XCTAssertNotEqual(written.releaseDate, "1997-03-25", "A file keeps the date, and it would say 1997")
    }

    func testAnEditedDateThatTheReleaseDoesNotNameStays() async throws {
        var newer = Self.kindOfBlue
        newer.date = "1997-03-25"
        let tracks = songs(Self.blue) { song, place in song.year = place == 4 ? nil : 1959 }
        var (_, plan) = try await bestPlan(Service([newer]), try onlyGroup(tracks))
        plan.setShared(.releaseDate, value: "1959-08-17")
        XCTAssertEqual(plan.sharedFields.first { $0.field == .releaseDate }?.oldValues, [""], "No song has the date of the release")
        var now = tracks
        now[4].releaseDate = "1959-08-18"
        XCTAssertEqual(plan.applied(to: now).last?.releaseDate, "1959-08-18")
    }
}
