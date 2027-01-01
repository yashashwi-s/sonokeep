import Foundation
import ImageIO
import SonoKeepCore
import UniformTypeIdentifiers
import XCTest
@testable import SonoKeepIntegrations

final class LookupServicesTests: XCTestCase {

    // MARK: - MusicBrainzClient Tests

    func testMusicBrainzEnforcesRateLimitAndUserAgent() async throws {
        let recordingJSON = """
        {
          "recordings": [
            {
              "id": "rec-001",
              "score": 96,
              "title": "Paranoid Android",
              "length": 383000,
              "isrcs": ["GBAYE9701377"],
              "artist-credit": [
                { "name": "Radiohead", "artist": { "id": "art-001", "name": "Radiohead" } }
              ],
              "genres": [
                { "name": "alternative rock", "count": 12 },
                { "name": "art rock", "count": 8 }
              ],
              "releases": [
                {
                  "id": "rel-001",
                  "title": "OK Computer",
                  "date": "1997-06-16",
                  "barcode": "724385522925",
                  "track-count": 12,
                  "artist-credit": [
                    { "name": "Radiohead", "artist": { "id": "art-001", "name": "Radiohead" } }
                  ],
                  "label-info": [
                    { "catalog-number": "CDNODATA 02", "label": { "name": "Parlophone" } }
                  ],
                  "media": [
                    {
                      "position": 1,
                      "track-count": 12,
                      "track": [
                        { "number": "2", "position": 2, "title": "Paranoid Android", "length": 383000 }
                      ]
                    }
                  ]
                }
              ]
            }
          ]
        }
        """

        let mockHTTP = MockHTTPClient { req in
            MockHTTPClient.jsonResponse(recordingJSON, url: req.url)
        }

        // Virtual clock and recorded sleep durations so we verify >= 1.1s spacing deterministically
        let clockState = LockedBox<(now: Date, sleeps: [TimeInterval])>(
            (Date(timeIntervalSince1970: 1_700_000_000), [])
        )

        let client = MusicBrainzClient(
            httpClient: mockHTTP,
            minRequestInterval: 1.1,
            nowProvider: {
                clockState.withValue { $0.now }
            },
            sleepHandler: { delay in
                clockState.withValue { state in
                    state.sleeps.append(delay)
                    state.now = state.now.addingTimeInterval(delay)
                }
            }
        )

        let firstResults = try await client.searchRecordings(title: "Paranoid Android", artist: "Radiohead", album: "OK Computer")
        XCTAssertEqual(firstResults.count, 1)
        let candidate = try XCTUnwrap(firstResults.first)
        XCTAssertEqual(candidate.sourceName, "MusicBrainz")
        XCTAssertEqual(candidate.title, "Paranoid Android")
        XCTAssertEqual(candidate.artists, ["Radiohead"])
        XCTAssertEqual(candidate.album, "OK Computer")
        XCTAssertEqual(candidate.year, 1997)
        XCTAssertEqual(candidate.releaseDate, "1997-06-16")
        XCTAssertEqual(candidate.trackNumber, 2)
        XCTAssertEqual(candidate.trackTotal, 12)
        XCTAssertEqual(candidate.recordLabel, "Parlophone")
        XCTAssertEqual(candidate.catalogNumber, "CDNODATA 02")
        XCTAssertEqual(candidate.barcode, "724385522925")
        XCTAssertEqual(candidate.isrc, "GBAYE9701377")
        XCTAssertEqual(candidate.musicBrainzRecordingID, "rec-001")
        XCTAssertEqual(candidate.musicBrainzReleaseID, "rel-001")
        XCTAssertEqual(candidate.musicBrainzArtistID, "art-001")
        XCTAssertEqual(candidate.durationSeconds ?? 0, 383.0, accuracy: 0.01)
        XCTAssertEqual(candidate.coverArtURL, "https://coverartarchive.org/release/rel-001/front-500")
        XCTAssertTrue(candidate.genres.contains("Alternative Rock"))

        // Second consecutive call at same virtual timestamp must sleep >= 1.1s
        _ = try await client.searchRecordings(title: "Airbag", artist: "Radiohead")

        let sleeps = clockState.withValue { $0.sleeps }

        XCTAssertEqual(sleeps.count, 1)
        XCTAssertGreaterThanOrEqual(sleeps[0], 1.1 - 0.0001)

        // Verify compliant User-Agent header on every request
        let requests = mockHTTP.recordedRequests
        XCTAssertEqual(requests.count, 2)
        for req in requests {
            XCTAssertTrue(req.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("SonoKeep/\(SonoKeepIntegrationsModule.version)") == true)
            XCTAssertTrue(req.url?.absoluteString.contains("fmt=json") == true)
        }
    }

    /// A search only lists the disc the song is on, so the second disc of an album used to become "disc 2 of 1".
    func testASongOnTheSecondDiscIsNotOnDiscTwoOfOne() async throws {
        func release(_ position: Int, tracksOnDisc: Int, of tracks: Int) -> String {
            """
            { "id": "r\(position)", "title": "Album", "track-count": \(tracks),
              "media": [{ "position": \(position), "track-count": \(tracksOnDisc), "track": [{ "number": "3", "title": "Song" }] }] }
            """
        }
        let releases = [
            release(2, tracksOnDisc: 10, of: 20), release(1, tracksOnDisc: 10, of: 20), release(1, tracksOnDisc: 10, of: 10)
        ].joined(separator: ",")
        let http = MockHTTPClient { request in
            MockHTTPClient.jsonResponse(
                "{\"recordings\":[{\"id\":\"rec\",\"title\":\"Song\",\"releases\":[\(releases)]}]}", url: request.url
            )
        }
        let found = try await MusicBrainzClient(httpClient: http, minRequestInterval: 0).searchRecordings(title: "Song")
        XCTAssertEqual(found.map(\.discNumber), [2, 1, 1])
        XCTAssertEqual(found.map(\.discTotal), [nil, nil, 1], "Only a disc that holds every song is certainly the only one")
        XCTAssertEqual(found.map(\.trackNumber), [3, 3, 3])
    }

    /// Many tags of PCs name the disc in the album. No release has that name, so no cover and no song was found.
    func testTheNumberOfADiscIsNoPartOfTheAlbumAskedFor() async throws {
        let http = MockHTTPClient { request in
            MockHTTPClient.jsonResponse(#"{"releases":[],"recordings":[]}"#, url: request.url)
        }
        let client = MusicBrainzClient(httpClient: http, minRequestInterval: 0)
        for album in ["The Wall (CD 2)", "The Wall [Disc 1]", "The Wall - CD1", "The Wall"] {
            _ = try await client.searchReleases(album: album, artist: "Pink Floyd")
            _ = try await client.searchRecordings(title: "Hey You", album: album)
        }
        _ = try await client.searchReleases(album: "CD 2")
        let asked = http.recordedRequests.compactMap { request in
            request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems?.first { $0.name == "query" }?.value
        }
        XCTAssertEqual(asked.count, 9)
        XCTAssertTrue(asked.prefix(8).allSatisfy { $0.contains("release:\"The Wall\"") }, asked.joined(separator: " | "))
        XCTAssertEqual(asked.last, "release:\"CD 2\"")
    }

    func testMusicBrainzIsAskedAgainWhenItIsBusy() async throws {
        let answers = LockedBox<[Int]>([503, 503, 200])
        let waits = LockedBox<[TimeInterval]>([])
        let http = MockHTTPClient { req in
            let status = answers.withValue { $0.removeFirst() }
            return HTTPResponse(
                statusCode: status, headers: status == 503 ? ["Retry-After": "5"] : [:],
                data: Data(#"{"recordings":[]}"#.utf8), url: req.url
            )
        }
        let client = MusicBrainzClient(
            httpClient: http, minRequestInterval: 0, sleepHandler: { seconds in waits.withValue { $0.append(seconds) } }
        )
        let found = try await client.searchRecordings(title: "So What", artist: "Miles Davis")
        XCTAssertTrue(found.isEmpty)
        XCTAssertEqual(http.recordedRequests.count, 3)
        XCTAssertEqual(waits.value, [5, 5])
    }

    func testMusicBrainzThatStaysBusyIsNotAskedForever() async throws {
        let waits = LockedBox<[TimeInterval]>([])
        let http = MockHTTPClient { HTTPResponse(statusCode: 503, headers: ["Retry-After": "1"], data: Data(), url: $0.url) }
        let client = MusicBrainzClient(
            httpClient: http, minRequestInterval: 0, sleepHandler: { seconds in waits.withValue { $0.append(seconds) } }
        )
        do {
            _ = try await client.searchReleases(album: "Moon Safari", artist: "Air")
            XCTFail("Busy is not an empty answer")
        } catch SonoKeepError.networkError(let detail) {
            XCTAssertTrue(detail.contains("HTTP 503"))
        }
        XCTAssertEqual(waits.value, [1, 1, 1, 2, 2, 2, 3, 3, 3])
    }

    /// "So What" has more than twenty recordings, and the original one is the last of them. A pressing of 2009 stood first.
    func testTheSongsOwnEditionComesBeforeNewPressingsAndCollections() async throws {
        func recording(_ id: String, _ release: String, _ date: String, kind: String = "Album", also: String = "") -> String {
            """
            { "id": "\(id)", "title": "So What", "score": 100, "length": 562000, "artist-credit": [{ "name": "Miles Davis" }],
              "releases": [{ "id": "r-\(id)", "title": "\(release)", "date": "\(date)", "status": "Official",
                "release-group": { "id": "g-\(id)", "primary-type": "\(kind)", "secondary-types": [\(also)] },
                "media": [{ "position": 1, "track": [{ "number": "1", "title": "So What" }] }] }] }
            """
        }
        let all = [
            recording("new", "Kind of Blue", "2009"), recording("single", "So What", "1958", kind: "Single"),
            recording("best", "Jazz Hits", "1957", also: "\"Compilation\""), recording("autumn", "Kind of Blue", "1959-11-02"),
            recording("undated", "Kind of Blue", "1959"), recording("old", "Kind of Blue", "1959-08-17")
        ].joined(separator: ",")
        let http = MockHTTPClient { MockHTTPClient.jsonResponse("{\"recordings\":[\(all)]}", url: $0.url) }
        let matcher = AutoTagMatcher(musicBrainzClient: MusicBrainzClient(httpClient: http, minRequestInterval: 0))
        func first(_ track: Track) async throws -> AutoTagCandidate? { try await matcher.lookUp(track, for: track).first?.candidate }

        let bare = Track(filePath: "/a.mp3", durationSeconds: 562, title: "So What", artists: ["Miles Davis"])
        let original = try await first(bare)
        XCTAssertEqual(original?.musicBrainzReleaseID, "r-old", "Without an album: the oldest album, and not a single or a collection")
        XCTAssertEqual(original?.coverArtURL, "https://coverartarchive.org/release-group/g-old/front-1200")
        XCTAssertTrue(http.recordedRequests.first?.url?.absoluteString.contains("limit=100") == true)

        var later = bare
        (later.album, later.year) = ("Kind of Blue", 2009)
        let own = try await first(later)
        XCTAssertEqual(own?.musicBrainzReleaseID, "r-new", "A song that names its edition gets that one")
    }

    func testANewPressingDoesNotReplaceTheYearByItself() throws {
        let song = Track(filePath: "/a.mp3", title: "So What", artists: ["Miles Davis"], album: "Kind of Blue", year: 1959)
        let found = AutoTagCandidate(
            sourceName: "MusicBrainz", confidence: 1, title: "So What", artists: ["Miles Davis"], album: "Kind Of Blue",
            year: 2009, releaseDate: "2009", trackNumber: 1
        )
        let matcher = AutoTagMatcher()
        func ticked(_ track: Track) -> Set<TagField> { Set(matcher.buildDiffPlan(for: track, candidate: found).selectedItems.map(\.entry.field)) }
        XCTAssertTrue(ticked(song).isDisjoint(with: [.year, .releaseDate]))
        XCTAssertTrue(ticked(song).contains(.trackNumber))
        var wrong = song
        wrong.album = "Greatest Hits"
        XCTAssertTrue(ticked(wrong).isSuperset(of: [.album, .year]), "Another album brings its own year")
    }

    func testAReleaseWithoutAPictureTakesTheOneOfItsAlbum() async throws {
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
        let release = "c6102664-c9e6-438e-aff7-936a1f82d16e", album = URL(string: "https://coverartarchive.org/release-group/g/front-1200")
        func client(_ albumHasOne: Bool) -> CoverArtArchiveClient {
            CoverArtArchiveClient(httpClient: MockHTTPClient { request in
                let isAlbum = request.url?.path.contains("release-group") == true
                return HTTPResponse(
                    statusCode: isAlbum && albumHasOne ? 200 : 404, headers: ["Content-Type": "image/png"], data: isAlbum ? png : Data(), url: request.url
                )
            })
        }
        let picture = try await client(true).frontCover(releaseMBID: release, otherwise: album)
        XCTAssertEqual(picture?.data, png)
        let nothing = try await client(false).frontCover(releaseMBID: release, otherwise: album)
        XCTAssertNil(nothing, "No picture anywhere is not a fault of the service")
    }

    func testMusicBrainzReleaseLookupAndAcoustID() async throws {
        let releaseJSON = """
        {
          "id": "rel-abc",
          "title": "Kind of Blue",
          "date": "1959-08-17",
          "country": "US",
          "barcode": "074646493526",
          "artist-credit": [
            { "name": "Miles Davis", "artist": { "id": "art-md", "name": "Miles Davis" } }
          ],
          "label-info": [
            { "catalog-number": "CL 1355", "label": { "name": "Columbia" } }
          ],
          "release-group": {
            "id": "rg-1",
            "first-release-date": "1959-08-17",
            "genres": [{ "name": "modal jazz", "count": 20 }]
          },
          "media": [
            {
              "position": 1,
              "track-count": 2,
              "tracks": [
                {
                  "id": "tr-1",
                  "position": 1,
                  "title": "So What",
                  "length": 562000,
                  "recording": { "id": "mb-rec-1", "title": "So What", "length": 562000, "isrcs": ["USSM15900113"] }
                },
                {
                  "id": "tr-2",
                  "position": 2,
                  "title": "Freddie Freeloader",
                  "length": 586000,
                  "recording": { "id": "mb-rec-2", "title": "Freddie Freeloader", "length": 586000 }
                }
              ]
            }
          ]
        }
        """

        let acoustIDJSON = """
        {
          "status": "ok",
          "results": [
            {
              "id": "aid-1",
              "score": 0.985,
              "recordings": [
                {
                  "id": "mb-rec-1",
                  "title": "So What",
                  "duration": 562.0,
                  "artists": [{ "id": "art-md", "name": "Miles Davis" }],
                  "releasegroups": [
                    {
                      "id": "rg-1",
                      "title": "Kind of Blue",
                      "artists": [{ "id": "art-md", "name": "Miles Davis" }],
                      "releases": [
                        {
                          "id": "rel-abc",
                          "title": "Kind of Blue",
                          "date": { "year": 1959, "month": 8, "day": 17 },
                          "medium_count": 1,
                          "mediums": [
                            {
                              "position": 1,
                              "track_count": 5,
                              "tracks": [{ "position": 1, "title": "So What" }]
                            }
                          ]
                        }
                      ]
                    }
                  ]
                }
              ]
            }
          ]
        }
        """

        let mockHTTP = MockHTTPClient { req in
            let urlStr = req.url?.absoluteString ?? ""
            if urlStr.contains("musicbrainz.org/ws/2/release/rel-abc") {
                XCTAssertTrue(urlStr.contains("inc=recordings+artists+labels+release-groups+genres") ||
                              urlStr.contains("inc=recordings%2Bartists%2Blabels%2Brelease-groups%2Bgenres"))
                return MockHTTPClient.jsonResponse(releaseJSON, url: req.url)
            } else if urlStr.contains("api.acoustid.org/v2/lookup") {
                XCTAssertEqual(req.httpMethod, "POST")
                let bodyParams = HTTPUtilities.decodeFormBody(req.httpBody ?? Data())
                XCTAssertEqual(bodyParams["client"], "test-acoust-key")
                XCTAssertEqual(bodyParams["duration"], "562")
                XCTAssertEqual(bodyParams["fingerprint"], "AQADtMmy")
                return MockHTTPClient.jsonResponse(acoustIDJSON, url: req.url)
            }
            return HTTPResponse(statusCode: 404)
        }

        let client = MusicBrainzClient(httpClient: mockHTTP, minRequestInterval: 0)
        let detail = try await client.lookupRelease(mbid: "rel-abc")
        XCTAssertEqual(detail.title, "Kind of Blue")
        XCTAssertEqual(detail.albumArtists, ["Miles Davis"])
        XCTAssertEqual(detail.recordLabel, "Columbia")
        XCTAssertEqual(detail.catalogNumber, "CL 1355")
        XCTAssertEqual(detail.tracks.count, 2)
        XCTAssertEqual(detail.tracks[0].isrc, "USSM15900113")
        XCTAssertTrue(detail.genres.contains("Modal Jazz"))

        let releaseCandidates = detail.toAutoTagCandidates()
        XCTAssertEqual(releaseCandidates.count, 2)
        XCTAssertEqual(releaseCandidates[1].trackNumber, 2)
        XCTAssertEqual(releaseCandidates[1].trackTotal, 2)

        let acoustResults = try await client.lookupAcoustID(
            fingerprint: "AQADtMmy",
            durationSeconds: 562,
            clientAPIKey: "test-acoust-key"
        )
        XCTAssertEqual(acoustResults.count, 1)
        XCTAssertEqual(acoustResults[0].sourceName, "AcoustID")
        XCTAssertEqual(acoustResults[0].confidence, 0.985, accuracy: 0.0001)
        XCTAssertEqual(acoustResults[0].musicBrainzRecordingID, "mb-rec-1")
        XCTAssertEqual(acoustResults[0].musicBrainzReleaseID, "rel-abc")
        XCTAssertEqual(acoustResults[0].year, 1959)
    }

    // MARK: - DiscogsClient Tests

    func testDiscogsSearchAndReleaseDetailWithToken() async throws {
        let searchJSON = """
        {
          "results": [
            {
              "id": 123456,
              "title": "Pink Floyd (2) - The Dark Side Of The Moon",
              "year": "1973",
              "country": "UK",
              "genre": ["Rock"],
              "style": ["Psychedelic Rock", "Prog Rock"],
              "label": ["Harvest"],
              "catno": "SHVL 804",
              "barcode": ["077774600125"],
              "cover_image": "https://img.discogs.com/cover.jpg",
              "thumb": "https://img.discogs.com/thumb.jpg"
            }
          ]
        }
        """

        let releaseJSON = """
        {
          "id": 123456,
          "title": "The Dark Side Of The Moon",
          "artists": [{ "name": "Pink Floyd (2)" }],
          "year": 1973,
          "released": "1973-03-01",
          "country": "UK",
          "genres": ["Rock"],
          "styles": ["Psychedelic Rock", "Prog Rock"],
          "labels": [{ "name": "Harvest (3)", "catno": "SHVL 804" }],
          "identifiers": [{ "type": "Barcode", "value": "077774600125" }],
          "images": [
            { "type": "secondary", "uri": "https://img.discogs.com/back.jpg" },
            { "type": "primary", "uri": "https://img.discogs.com/front.jpg" }
          ],
          "tracklist": [
            { "position": "", "type_": "heading", "title": "Side A", "duration": "" },
            { "position": "A1", "type_": "track", "title": "Speak To Me", "duration": "1:30" },
            { "position": "A2", "type_": "track", "title": "Breathe", "duration": "2:43" },
            { "position": "CD2-1", "type_": "track", "title": "Time (Live)", "duration": "6:53" }
          ]
        }
        """

        let mockHTTP = MockHTTPClient { req in
            XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Discogs token=my-secret-token")
            let urlStr = req.url?.absoluteString ?? ""
            if urlStr.contains("/database/search") {
                return MockHTTPClient.jsonResponse(searchJSON, url: req.url)
            } else if urlStr.contains("/releases/123456") {
                return MockHTTPClient.jsonResponse(releaseJSON, url: req.url)
            }
            return HTTPResponse(statusCode: 404)
        }

        let client = DiscogsClient(httpClient: mockHTTP, personalToken: "my-secret-token", minRequestInterval: 0)
        let searchHits = try await client.searchReleases(artist: "Pink Floyd", releaseTitle: "Dark Side")
        XCTAssertEqual(searchHits.count, 1)
        XCTAssertEqual(searchHits[0].artist, "Pink Floyd")
        XCTAssertEqual(searchHits[0].albumTitle, "The Dark Side Of The Moon")
        XCTAssertEqual(searchHits[0].year, 1973)

        let detail = try await client.fetchRelease(id: 123456)
        XCTAssertEqual(detail.artists, ["Pink Floyd"])
        XCTAssertEqual(detail.recordLabel, "Harvest")
        XCTAssertEqual(detail.catalogNumber, "SHVL 804")
        XCTAssertEqual(detail.barcode, "077774600125")
        XCTAssertEqual(detail.coverImageURL, "https://img.discogs.com/front.jpg")
        XCTAssertEqual(detail.genres, ["Rock"])
        XCTAssertEqual(detail.styles, ["Psychedelic Rock", "Prog Rock"])
        XCTAssertEqual(detail.tracks.count, 3) // Heading skipped
        XCTAssertEqual(detail.tracks[0].discNumber, 1)
        XCTAssertEqual(detail.tracks[0].trackNumber, 1)
        XCTAssertEqual(detail.tracks[0].durationSeconds, 90.0)
        XCTAssertEqual(detail.tracks[1].durationSeconds, 163.0)
        XCTAssertEqual(detail.tracks[2].discNumber, 2)
        XCTAssertEqual(detail.tracks[2].trackNumber, 1)

        let candidates = detail.toAutoTagCandidates()
        XCTAssertEqual(candidates.count, 3)
        XCTAssertEqual(candidates[0].discogsReleaseID, "123456")
        XCTAssertEqual(candidates[0].genres, ["Rock", "Psychedelic Rock", "Prog Rock"])
    }

    // MARK: - CoverArtArchiveClient Tests

    func testCoverArtArchiveManifestCategorizationAndImageDownload() async throws {
        let releaseID = "11111111-2222-3333-4444-555555555555"
        let missingID = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
        let manifestJSON = """
        {
          "release": "https://musicbrainz.org/release/\(releaseID)",
          "images": [
            {
              "id": "101",
              "types": ["Front"],
              "front": true,
              "back": false,
              "comment": "Original front sleeve",
              "image": "http://coverartarchive.org/release/\(releaseID)/101.png",
              "thumbnails": {
                "250": "http://coverartarchive.org/release/\(releaseID)/101-250.jpg",
                "500": "http://coverartarchive.org/release/\(releaseID)/101-500.jpg",
                "1200": "http://coverartarchive.org/release/\(releaseID)/101-1200.jpg"
              }
            },
            {
              "id": "102",
              "types": ["Back"],
              "front": false,
              "back": true,
              "comment": "Back tray",
              "image": "https://coverartarchive.org/release/\(releaseID)/102.jpg"
            },
            {
              "id": "103",
              "types": ["Booklet"],
              "front": false,
              "back": false,
              "comment": "Page 1",
              "image": "https://coverartarchive.org/release/\(releaseID)/103.jpg"
            },
            {
              "id": "104",
              "types": ["Medium"],
              "front": false,
              "back": false,
              "comment": "Disc surface",
              "image": "https://coverartarchive.org/release/\(releaseID)/104.jpg"
            }
          ]
        }
        """

        let pngBytes = try Self.makeSyntheticPNGData(width: 4, height: 3)

        let mockHTTP = MockHTTPClient { req in
            let urlStr = req.url?.absoluteString ?? ""
            if urlStr == "https://coverartarchive.org/release/\(releaseID)" {
                return MockHTTPClient.jsonResponse(manifestJSON, url: req.url)
            } else if urlStr == "https://coverartarchive.org/release/\(releaseID)/101.png" {
                return HTTPResponse(statusCode: 200, headers: ["Content-Type": "image/png"], data: pngBytes, url: req.url)
            } else if urlStr.contains(missingID) {
                return HTTPResponse(statusCode: 404, url: req.url)
            }
            return HTTPResponse(statusCode: 404, url: req.url)
        }

        let client = CoverArtArchiveClient(httpClient: mockHTTP)
        let manifest = try await client.fetchManifest(releaseMBID: releaseID)
        XCTAssertEqual(manifest.images.count, 4)
        XCTAssertEqual(manifest.frontCover?.kind, .frontCover)
        XCTAssertEqual(manifest.frontCover?.fullImageURL.scheme, "https")
        XCTAssertEqual(manifest.frontCover?.thumbnail500URL?.absoluteString, "https://coverartarchive.org/release/\(releaseID)/101-500.jpg")
        XCTAssertEqual(manifest.backCover?.kind, .backCover)
        XCTAssertEqual(manifest.bookletPages.count, 1)
        XCTAssertEqual(manifest.mediaImages.count, 1)

        let front = try XCTUnwrap(manifest.frontCover)
        let embedded = try await client.downloadImage(from: front, preferredSize: .full)
        XCTAssertEqual(embedded.kind, .frontCover)
        XCTAssertEqual(embedded.mimeType, "image/png")
        XCTAssertEqual(embedded.width, 4)
        XCTAssertEqual(embedded.height, 3)
        XCTAssertEqual(embedded.description, "Original front sleeve")

        let emptyManifest = try await client.fetchManifest(releaseMBID: missingID)
        XCTAssertTrue(emptyManifest.images.isEmpty)
    }

    // MARK: - LyricsLookupClient Tests

    func testLRCLibExactAndFallbackSearch() async throws {
        let exactJSON = """
        {
          "id": 9001,
          "trackName": "Time",
          "artistName": "Pink Floyd",
          "albumName": "The Dark Side of the Moon",
          "duration": 413.0,
          "instrumental": false,
          "plainLyrics": "Ticking away the moments that make up a dull day",
          "syncedLyrics": "[00:45.10] Ticking away the moments that make up a dull day\\n[00:50.25] Fritter and waste the hours in an offhand way"
        }
        """

        let searchJSON = """
        [
          {
            "id": 9002,
            "trackName": "Echoes",
            "artistName": "Pink Floyd",
            "albumName": "Meddle",
            "duration": 1412.0,
            "instrumental": false,
            "plainLyrics": "Overhead the albatross",
            "syncedLyrics": null
          },
          {
            "id": 9003,
            "trackName": "Echoes",
            "artistName": "Pink Floyd",
            "albumName": "Meddle",
            "duration": 1411.0,
            "instrumental": false,
            "plainLyrics": "Overhead the albatross hangs motionless upon the air",
            "syncedLyrics": "[02:58.00] Overhead the albatross hangs motionless upon the air"
          }
        ]
        """

        let mockHTTP = MockHTTPClient { req in
            let urlStr = req.url?.absoluteString ?? ""
            if urlStr.contains("/api/get") && urlStr.contains("Time") {
                return MockHTTPClient.jsonResponse(exactJSON, url: req.url)
            } else if urlStr.contains("/api/get") && urlStr.contains("Echoes") {
                return HTTPResponse(statusCode: 404, url: req.url)
            } else if urlStr.contains("/api/search") {
                return MockHTTPClient.jsonResponse(searchJSON, url: req.url)
            }
            return HTTPResponse(statusCode: 404, url: req.url)
        }

        let client = LyricsLookupClient(httpClient: mockHTTP)
        let timeTrack = Track(
            filePath: "/Music/Time.flac",
            durationSeconds: 413.0,
            title: "Time",
            artists: ["Pink Floyd"],
            album: "The Dark Side of the Moon"
        )
        let fetchedTimeLyrics = try await client.fetchLyrics(for: timeTrack)
        let lyrics = try XCTUnwrap(fetchedTimeLyrics)
        XCTAssertEqual(lyrics.source, "LRCLIB")
        XCTAssertEqual(lyrics.plainText, "Ticking away the moments that make up a dull day")
        XCTAssertEqual(lyrics.parsedSyncedLines.count, 2)
        XCTAssertEqual(lyrics.parsedSyncedLines[0].timestampSeconds, 45.10, accuracy: 0.01)

        // Fallback to /api/search chooses the synced match
        let echoesTrack = Track(
            filePath: "/Music/Echoes.flac",
            durationSeconds: 1411.0,
            title: "Echoes",
            artists: ["Pink Floyd"],
            album: "Meddle"
        )
        let fetchedEchoesLyrics = try await client.fetchLyrics(for: echoesTrack)
        let fallbackLyrics = try XCTUnwrap(fetchedEchoesLyrics)
        XCTAssertNotNil(fallbackLyrics.syncedLRC)
        XCTAssertEqual(fallbackLyrics.parsedSyncedLines.first?.text, "Overhead the albatross hangs motionless upon the air")
    }

    private func lyricsClient(_ records: [LRCLibRecord]) throws -> LyricsLookupClient {
        let data = try JSONEncoder().encode(records)
        return LyricsLookupClient(httpClient: MockHTTPClient { request in
            guard request.url?.path.hasSuffix("/search") == true else { return HTTPResponse(statusCode: 404, url: request.url) }
            return HTTPResponse(statusCode: 200, data: data, url: request.url)
        })
    }

    func testLyricsOfAnotherSongAreNeverTaken() async throws {
        let song = Track(filePath: "/a.flac", durationSeconds: 200, title: "Home", artists: ["Low Tide"], album: "Shore")
        let others = [
            LRCLibRecord(id: 1, trackName: "Home", artistName: "Someone Else", duration: 200, plainLyrics: "a", syncedLyrics: "[00:01.00] a"),
            LRCLibRecord(id: 2, trackName: "Home Again", artistName: "Low Tide", duration: 200, plainLyrics: "b", syncedLyrics: "[00:01.00] b")
        ]
        let none = try await lyricsClient(others).fetchLyrics(for: song)
        XCTAssertNil(none)

        let right = LRCLibRecord(id: 3, trackName: "Home", artistName: "Low Tide & Friend", duration: 201, plainLyrics: "c", syncedLyrics: "[00:01.00] c")
        let found = try await lyricsClient(others + [right]).fetchLyrics(for: song)
        XCTAssertEqual(found?.plainText, "c")
        XCTAssertNotNil(found?.syncedLRC)

        // Words of a longer recording are right, its times are not
        let live = LRCLibRecord(id: 4, trackName: "Home (feat. Friend)", artistName: "Low Tide", duration: 260, syncedLyrics: "[00:09.00] d\n[00:12.00] e")
        let words = try await lyricsClient([live]).fetchLyrics(for: song)
        XCTAssertEqual(words?.plainText, "d\ne")
        XCTAssertNil(words?.syncedLRC)

        // Without an artist, "Home" could be any of a thousand songs
        let untagged = Track(filePath: "/Home.flac", durationSeconds: 230, title: "Home")
        let guess = try await lyricsClient(others).fetchLyrics(for: untagged)
        XCTAssertNil(guess)
    }

    func testSongNamesWithoutGuestsAndReleaseNotes() {
        let names = [
            "Time (2011 Remastered Version)": "Time", "Time - 2011 Remaster": "Time", "Stay (feat. Mikky Ekko)": "Stay", "Stay ft. Mikky Ekko": "Stay",
            "Heroes - Single Version; 2017 Remaster": "Heroes", "Song 2 [Explicit]": "Song 2", "Feather": "Feather", "Left Behind": "Left Behind",
            "(Remastered)": "(Remastered)", "Wake Me Up (When September Ends)": "Wake Me Up (When September Ends)", "Stereo Hearts": "Stereo Hearts",
            "Nude - Live": "Nude - Live"
        ]
        for (title, name) in names { XCTAssertEqual(LyricsLookupClient.songName(title), name) }
    }

    func testPlusSignsReachTheServer() throws {
        let base = try XCTUnwrap(URL(string: "https://example.com/search"))
        let url = HTTPUtilities.url(base, query: [URLQueryItem(name: "artist", value: "Florence + The Machine"), URLQueryItem(name: "n", value: "1")])
        XCTAssertEqual(url?.absoluteString, "https://example.com/search?artist=Florence%20%2B%20The%20Machine&n=1")
    }

    func testVinylSidesAreNumberedAsOneAlbum() async throws {
        let json = """
        {"id": 5, "title": "Two Records", "released": "1973-03-00", "tracklist": [
            {"position": "", "type_": "heading", "title": "Side One"},
            {"position": "A1", "type_": "track", "title": "a"}, {"position": "A2", "type_": "track", "title": "b"},
            {"position": "B1", "type_": "track", "title": "c"}, {"position": "B2", "type_": "track", "title": "d"},
            {"position": "C1", "type_": "track", "title": "e"}, {"position": "D", "type_": "track", "title": "f"}
        ]}
        """
        let client = DiscogsClient(httpClient: MockHTTPClient { MockHTTPClient.jsonResponse(json, url: $0.url) }, minRequestInterval: 0)
        let release = try await client.fetchRelease(id: 5)
        XCTAssertEqual(release.tracks.map { [$0.discNumber, $0.trackNumber] }, [[1, 1], [1, 2], [1, 3], [1, 4], [2, 1], [2, 2]])
        XCTAssertEqual(release.releaseDate, "1973-03")
    }

    func testLookupSaysWhenAServiceCouldNotBeAsked() async throws {
        let track = Track(filePath: "/a.flac", title: "Time", artists: ["Pink Floyd"])
        let offline = MockHTTPClient { _ in throw SonoKeepError.networkError("offline") }
        let matcher = AutoTagMatcher(musicBrainzClient: MusicBrainzClient(httpClient: offline, minRequestInterval: 0, acoustIDMinRequestInterval: 0))
        do {
            _ = try await matcher.lookUp(track, for: track)
            XCTFail("An unreachable service is not an empty answer")
        } catch SonoKeepError.networkError {}

        let empty = MockHTTPClient { MockHTTPClient.jsonResponse(#"{"recordings":[]}"#, url: $0.url) }
        let working = AutoTagMatcher(musicBrainzClient: MusicBrainzClient(httpClient: empty, minRequestInterval: 0, acoustIDMinRequestInterval: 0))
        let none = try await working.lookUp(track, for: track)
        XCTAssertEqual(none, [])
    }

    // MARK: - AutoTagMatcher Confidence Scoring & Selectable Diff Tests

    func testAutoTagMatcherScoringAndSelectableFieldDiff() {
        let matcher = AutoTagMatcher()
        let localTrack = Track(
            filePath: "/Music/Radiohead/02 Paranoid Android.flac",
            durationSeconds: 383.0,
            title: "Paranoid Android",
            artists: ["Radiohead"],
            album: "OK Computer",
            trackNumber: 2,
            year: 1998 // Intentionally off by 1 year to trigger diff
        )

        let exactMatch = AutoTagCandidate(
            sourceName: "MusicBrainz",
            confidence: 0.90,
            title: "Paranoid Android",
            artists: ["Radiohead"],
            album: "OK Computer",
            albumArtists: ["Radiohead"],
            genres: ["Alternative Rock", "Art Rock"],
            year: 1997,
            releaseDate: "1997-06-16",
            trackNumber: 2,
            trackTotal: 12,
            discNumber: 1,
            discTotal: 1,
            recordLabel: "Parlophone",
            catalogNumber: "CDNODATA 02",
            barcode: "724385522925",
            isrc: "GBAYE9701377",
            musicBrainzRecordingID: "rec-001",
            musicBrainzReleaseID: "rel-001",
            durationSeconds: 383.5
        )

        let badDurationMatch = AutoTagCandidate(
            sourceName: "Discogs",
            confidence: 0.90,
            title: "Paranoid Android",
            artists: ["Radiohead"],
            album: "OK Computer",
            trackNumber: 9,
            discogsReleaseID: "dg-99",
            durationSeconds: 440.0 // 57s duration mismatch + wrong track number
        )

        let unrelatedMatch = AutoTagCandidate(
            sourceName: "MusicBrainz",
            confidence: 0.80,
            title: "Creep",
            artists: ["Radiohead"],
            album: "Pablo Honey",
            trackNumber: 2,
            durationSeconds: 238.0
        )

        let ranked = matcher.combineAndRank(candidates: [unrelatedMatch, badDurationMatch, exactMatch], for: localTrack)
        XCTAssertEqual(ranked.count, 3)
        XCTAssertEqual(ranked[0].candidate.musicBrainzRecordingID, "rec-001")
        XCTAssertEqual(ranked[0].breakdown.titleSimilarity, 1.0, accuracy: 0.001)
        XCTAssertEqual(ranked[0].breakdown.artistSimilarity, 1.0, accuracy: 0.001)
        XCTAssertEqual(ranked[0].breakdown.durationPenalty, 0.0, accuracy: 0.001)
        XCTAssertEqual(ranked[0].breakdown.trackNumberBonus, 0.08, accuracy: 0.001)
        XCTAssertGreaterThan(ranked[0].breakdown.finalScore, 0.95)

        // Bad duration + track mismatch should be penalized significantly
        XCTAssertGreaterThan(ranked[1].breakdown.durationPenalty, 0.20)
        XCTAssertLessThan(ranked[1].breakdown.trackNumberBonus, 0.0)
        XCTAssertGreaterThan(ranked[0].breakdown.finalScore, ranked[1].breakdown.finalScore)
        XCTAssertGreaterThan(ranked[1].breakdown.finalScore, ranked[2].breakdown.finalScore)

        // Build interactive diff plan and deselect `.recordLabel`
        var plan = matcher.buildDiffPlan(for: localTrack, candidate: ranked[0].candidate)
        XCTAssertTrue(plan.items.contains { $0.entry.field == .year && $0.entry.oldValue == "1998" && $0.entry.newValue == "1997" })
        XCTAssertTrue(plan.items.contains { $0.entry.field == .recordLabel && $0.entry.newValue == "Parlophone" })
        // Unchanged fields like title / album should NOT appear in the diff
        XCTAssertFalse(plan.items.contains { $0.entry.field == .title })
        XCTAssertFalse(plan.items.contains { $0.entry.field == .album })

        plan.setSelected(false, forField: .recordLabel)
        let preview = plan.toTagDiffPreview(onlySelected: true)
        XCTAssertEqual(preview.affectedTrackCount, 1)
        XCTAssertFalse(preview.entries.contains { $0.field == .recordLabel })
        XCTAssertTrue(preview.entries.contains { $0.field == .year })

        let applied = plan.applySelected(to: localTrack)
        XCTAssertEqual(applied.year, 1997)
        XCTAssertEqual(applied.genres, ["Alternative Rock", "Art Rock"])
        XCTAssertEqual(applied.musicBrainzRecordingID, "rec-001")
        XCTAssertNil(applied.recordLabel, "Deselected recordLabel field must remain unchanged")
    }

    func testAutoTagMatcherLookupAndRankAcrossProviders() async throws {
        let mbJSON = """
        {
          "recordings": [{
            "id": "mb-r1",
            "score": 90,
            "title": "So What",
            "length": 562000,
            "artist-credit": [{ "name": "Miles Davis", "artist": { "id": "a1", "name": "Miles Davis" } }],
            "releases": [{
              "id": "mb-rel1",
              "title": "Kind of Blue",
              "date": "1959-08-17",
              "media": [{ "position": 1, "track-count": 5, "track": [{ "position": 1, "title": "So What" }] }]
            }]
          }]
        }
        """
        let acoustJSON = """
        {
          "status": "ok",
          "results": [{
            "id": "aid-1",
            "score": 0.99,
            "recordings": [{
              "id": "mb-r1",
              "title": "So What",
              "duration": 562.0,
              "artists": [{ "id": "a1", "name": "Miles Davis" }],
              "releasegroups": [{
                "id": "rg-1",
                "title": "Kind of Blue",
                "releases": [{
                  "id": "mb-rel1",
                  "title": "Kind of Blue",
                  "date": { "year": 1959 },
                  "mediums": [{ "position": 1, "track_count": 5, "tracks": [{ "position": 1, "title": "So What" }] }]
                }]
              }]
            }]
          }]
        }
        """
        let dgSearchJSON = """
        {
          "results": [{ "id": 77, "title": "Miles Davis - Kind of Blue", "year": "1959" }]
        }
        """
        let dgReleaseJSON = """
        {
          "id": 77,
          "title": "Kind of Blue",
          "artists": [{ "name": "Miles Davis" }],
          "year": 1959,
          "genres": ["Jazz"],
          "styles": ["Modal"],
          "labels": [{ "name": "Columbia", "catno": "CL 1355" }],
          "tracklist": [{ "position": "A1", "type_": "track", "title": "So What", "duration": "9:22" }]
        }
        """

        let mockHTTP = MockHTTPClient { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("musicbrainz.org") { return MockHTTPClient.jsonResponse(mbJSON, url: req.url) }
            if url.contains("acoustid.org") { return MockHTTPClient.jsonResponse(acoustJSON, url: req.url) }
            if url.contains("discogs.com/database/search") { return MockHTTPClient.jsonResponse(dgSearchJSON, url: req.url) }
            if url.contains("discogs.com/releases/77") { return MockHTTPClient.jsonResponse(dgReleaseJSON, url: req.url) }
            return HTTPResponse(statusCode: 404)
        }

        let matcher = AutoTagMatcher(
            musicBrainzClient: MusicBrainzClient(httpClient: mockHTTP, minRequestInterval: 0, acoustIDMinRequestInterval: 0),
            discogsClient: DiscogsClient(httpClient: mockHTTP, minRequestInterval: 0)
        )
        let track = Track(
            filePath: "/Music/01 So What.flac",
            audioFingerprint: "AQAA123",
            durationSeconds: 562,
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            trackNumber: 1
        )

        let ranked = try await matcher.lookUp(
            track, for: track, chromaprint: ("AQAA123", 562), acoustIDAPIKey: "ak", discogsToken: "dt"
        )
        XCTAssertEqual(ranked.count, 2, "MusicBrainz and AcoustID with identical MB recording+release IDs should deduplicate, leaving MB/AcoustID + Discogs")
        XCTAssertGreaterThan(ranked[0].breakdown.finalScore, 0.95)
    }

    // MARK: - Rate-Limit Reentrancy, User-Agent, Retry-After & Artwork Size Cap Tests

    func testMusicBrainzConcurrentSlotReservationAcoustIDThrottleAndDiscogsRateLimit() async throws {
        // 1. Concurrent MusicBrainz requests must reserve distinct sequential slots BEFORE suspending
        let mbJSON = #"{"recordings":[]}"#
        let mockHTTP = MockHTTPClient { req in
            MockHTTPClient.jsonResponse(mbJSON, url: req.url)
        }
        let clockBox = LockedBox<(now: Date, sleeps: [TimeInterval])>(
            (Date(timeIntervalSince1970: 1_700_000_000), [])
        )
        let mbClient = MusicBrainzClient(
            httpClient: mockHTTP,
            minRequestInterval: 1.1,
            acoustIDMinRequestInterval: 0.35,
            nowProvider: { clockBox.withValue { $0.now } },
            sleepHandler: { delay in
                clockBox.withValue { $0.sleeps.append(delay) }
                await Task.yield()
            }
        )

        async let r1 = mbClient.searchRecordings(title: "One")
        async let r2 = mbClient.searchRecordings(title: "Two")
        async let r3 = mbClient.searchRecordings(title: "Three")
        _ = try await (r1, r2, r3)

        let mbSleeps = clockBox.withValue { $0.sleeps }.sorted()
        XCTAssertEqual(mbSleeps.count, 2)
        XCTAssertEqual(mbSleeps[0], 1.1, accuracy: 0.01)
        XCTAssertEqual(mbSleeps[1], 2.2, accuracy: 0.01)

        // 2. AcoustID 350 ms throttle
        let acoustOK = #"{"status":"ok","results":[]}"#
        let acoustHTTP = MockHTTPClient { req in
            MockHTTPClient.jsonResponse(acoustOK, url: req.url)
        }
        let acoustClock = LockedBox<(now: Date, sleeps: [TimeInterval])>(
            (Date(timeIntervalSince1970: 1_700_000_000), [])
        )
        let acoustClient = MusicBrainzClient(
            httpClient: acoustHTTP,
            minRequestInterval: 0,
            acoustIDMinRequestInterval: 0.35,
            nowProvider: { acoustClock.withValue { $0.now } },
            sleepHandler: { delay in
                acoustClock.withValue { $0.sleeps.append(delay) }
            }
        )
        _ = try await acoustClient.lookupAcoustID(fingerprint: "FP1", durationSeconds: 180, clientAPIKey: "k")
        _ = try await acoustClient.lookupAcoustID(fingerprint: "FP2", durationSeconds: 180, clientAPIKey: "k")
        let acoustSleeps = acoustClock.withValue { $0.sleeps }
        XCTAssertEqual(acoustSleeps.count, 1)
        XCTAssertEqual(acoustSleeps[0], 0.35, accuracy: 0.01)

        // 3. Discogs rate limiter
        let dgHTTP = MockHTTPClient { req in
            MockHTTPClient.jsonResponse(#"{"results":[]}"#, url: req.url)
        }
        let dgClock = LockedBox<(now: Date, sleeps: [TimeInterval])>(
            (Date(timeIntervalSince1970: 1_700_000_000), [])
        )
        let dgClient = DiscogsClient(
            httpClient: dgHTTP,
            personalToken: "tok",
            nowProvider: { dgClock.withValue { $0.now } },
            sleepHandler: { delay in
                dgClock.withValue { $0.sleeps.append(delay) }
            }
        )
        _ = try await dgClient.searchReleases(query: "Miles")
        _ = try await dgClient.searchReleases(query: "Coltrane")
        let dgSleeps = dgClock.withValue { $0.sleeps }
        XCTAssertEqual(dgSleeps.count, 1)
        XCTAssertGreaterThanOrEqual(dgSleeps[0], DiscogsClient.authenticatedSpacingSeconds - 0.01)
    }

    func testCoverArtArchiveRejectsOversizedImageOver25MiBAndRetryAfterParsing() async throws {
        // Retry-After parsing (delta-seconds + HTTP-date)
        let refNow = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(HTTPUtilities.parseRetryAfter("42", now: refNow) ?? -1, 42.0, accuracy: 0.01)
        XCTAssertEqual(HTTPUtilities.parseRetryAfter("1.5", now: refNow) ?? -1, 1.5, accuracy: 0.01)
        XCTAssertEqual(HTTPUtilities.parseRetryAfter("1e300", now: refNow), 3_600)
        XCTAssertNil(HTTPUtilities.parseRetryAfter("invalid-value", now: refNow))

        // Unified SonoKeepUserAgent
        XCTAssertTrue(SonoKeepUserAgent.value.hasPrefix("SonoKeep/"))
        XCTAssertTrue(SonoKeepUserAgent.value.contains("https://sonokeep.com"))

        // 25 MiB artwork download cap via Content-Length
        let oversizeHTTP = MockHTTPClient { req in
            HTTPResponse(
                statusCode: 200,
                headers: ["Content-Length": "\(26 * 1024 * 1024)", "Content-Type": "image/jpeg"],
                data: Data([0xFF, 0xD8, 0xFF]),
                url: req.url
            )
        }
        let client = CoverArtArchiveClient(httpClient: oversizeHTTP)
        do {
            _ = try await client.downloadImage(url: URL(string: "https://coverartarchive.org/release/r1/huge.jpg")!)
            XCTFail("Expected CoverArtArchiveClient to reject >25 MiB artwork")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("25 MiB"))
        }
    }

    // MARK: - Helpers

    private static func makeSyntheticPNGData(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let cgImage = ctx.makeImage() else {
            throw NSError(domain: "TestPNG", code: 1)
        }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "TestPNG", code: 2)
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "TestPNG", code: 3)
        }
        return data as Data
    }
}
