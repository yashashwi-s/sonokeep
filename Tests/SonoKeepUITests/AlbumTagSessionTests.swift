import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

/// A music service in memory: albums "Album 0", "Album 1" … by "The Band", with three songs each.
final class AlbumTagService: HTTPClientProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [String] = []
    /// What to answer instead, for an address.
    var instead: @Sendable (String) async throws -> HTTPResponse? = { _ in nil }
    static let picture = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
    static let titles = ["One", "Two", "Three"]

    var requests: [String] { lock.withLock { asked } }
    static func id(_ number: Int, edition: Int = 0) -> String { String(format: "aaaaaaaa-0000-4000-8%03d-%012d", edition, number) }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let url = request.url?.absoluteString.removingPercentEncoding ?? ""
        lock.withLock { asked.append(url) }
        if let answer = try await instead(url) { return answer }
        if url.contains("coverartarchive.org") {
            return url.contains("release-group") ? HTTPResponse(statusCode: 200, data: Self.picture) : HTTPResponse(statusCode: 404)
        }
        let credit: [[String: Any]] = [["name": "The Band", "artist": ["id": "the-band", "name": "The Band"]]]
        func head(_ number: Int, _ edition: Int) -> [String: Any] {
            ["id": Self.id(number, edition: edition), "title": "Album \(number)", "date": edition == 0 ? "1970" : "1990", "track-count": 3, "artist-credit": credit]
        }
        var body: [String: Any] = ["releases": [Any](), "recordings": [Any]()]
        if let found = url.range(of: #"/release/[0-9a-f-]{36}"#, options: .regularExpression) {
            let id = String(url[found].suffix(36)), number = Int(id.suffix(12)) ?? 0, edition = Int(id.dropFirst(20).prefix(3)) ?? 0
            var tracks: [[String: Any]] = []
            for (place, title) in Self.titles.enumerated() {
                let recording: [String: Any] = ["id": "recording-\(number)-\(place)"]
                tracks.append(["position": place + 1, "title": title, "length": (100 + place * 50) * 1_000, "recording": recording])
            }
            body = head(number, edition)
            body["media"] = [["position": 1, "track-count": 3, "tracks": tracks] as [String: Any]]
            body["release-group"] = ["id": "group"]
        } else if let name = url.range(of: #"release:"Album \d+""#, options: .regularExpression) {
            let number = Int(url[name].filter(\.isNumber)) ?? 0
            body["releases"] = [head(number, 0), head(number, 1)]
        }
        return HTTPResponse(statusCode: 200, data: try JSONSerialization.data(withJSONObject: body))
    }

    static func songs(ofAlbum number: Int, folder: String = "/M") -> [Track] {
        titles.indices.map { place in
            Track(
                filePath: "\(folder)/Album \(number)/\(place + 1).wav", durationSeconds: Double(100 + place * 50),
                title: "Track \(place + 1)", artists: ["The Band"], album: "Album \(number)", trackNumber: place + 1
            )
        }
    }

    @MainActor func session() -> AlbumTagSession {
        AlbumTagSession(
            musicBrainzClient: MusicBrainzClient(httpClient: self, minRequestInterval: 0, sleepHandler: { _ in try Task.checkCancellation() }),
            coverClient: CoverArtArchiveClient(httpClient: self)
        )
    }
}

/// Auto-Tag for whole albums, as the window uses it: one album after the other, stopped and continued, with covers.
@MainActor
final class AlbumTagSessionTests: XCTestCase {
    private func start(_ count: Int) async -> (AlbumTagService, AlbumTagSession) {
        let service = AlbumTagService(), session = service.session()
        await session.load((0..<count).flatMap { AlbumTagService.songs(ofAlbum: $0) })
        return (service, session)
    }

    func testFindsEveryAlbumAndAsksNothingBefore() async throws {
        let (service, session) = await start(4)
        XCTAssertEqual(session.albums.map(\.group.album), ["Album 0", "Album 1", "Album 2", "Album 3"])
        XCTAssertEqual(service.requests, [], "Online only when asked")
        session.search()
        await session.task?.value
        XCTAssertFalse(session.isLookingUp)
        XCTAssertEqual(session.ticked.count, 4)
        XCTAssertEqual(session.open, 0)
        XCTAssertEqual(session.albums.map { $0.cover?.data }, Array(repeating: AlbumTagService.picture, count: 4), "The songs have no cover yet")
        XCTAssertEqual(session.albums.first?.plan?.songs.map { $0.changes?.items.first?.entry.newValue }, ["One", "Two", "Three"])
    }

    func testCancelledInTheMiddleKeepsWhatWasFoundAndGoesOn() async throws {
        let (service, session) = await start(5)
        service.instead = { [weak session] url in
            if url.contains("Album 2") { await MainActor.run { session?.cancel() } }
            return nil
        }
        session.search()
        await session.task?.value
        XCTAssertFalse(session.isLookingUp)
        XCTAssertEqual(session.albums.map(\.state), [.found, .found, .waiting, .waiting, .waiting])
        XCTAssertFalse(service.requests.contains { $0.contains("Album 3") })
        service.instead = { _ in nil }
        session.search()
        await session.task?.value
        XCTAssertEqual(session.albums.map(\.state), Array(repeating: .found, count: 5))
        XCTAssertEqual(service.requests.filter { $0.contains("\"Album 0\"") }.count, 1, "What was found is not asked again")
    }

    func testABusyServiceStopsTheSearchInsteadOfTryingHundredsOfAlbums() async throws {
        let (service, session) = await start(300)
        service.instead = { url in url.contains("Album 1\"") || !url.contains("Album 0\"") && !url.contains("/release/") ? HTTPResponse(statusCode: 503) : nil }
        session.search()
        await session.task?.value
        XCTAssertNotNil(session.note)
        XCTAssertFalse(session.isLookingUp)
        XCTAssertEqual(session.searched, 4, "One album found, then three without an answer")
        XCTAssertEqual(session.open, 299)
        XCTAssertEqual(session.ticked.count, 1)
        service.instead = { _ in nil }
        session.search()
        await session.task?.value
        XCTAssertNil(session.note)
        XCTAssertEqual(session.ticked.count, 300)
    }

    func testAnotherReleaseAndNamesTypedByHand() async throws {
        let (service, session) = await start(2)
        session.search()
        await session.task?.value
        let first = try XCTUnwrap(session.albums.first)
        XCTAssertEqual(first.plan?.sharedFields.first { $0.field == .year }?.newValue, "1970", "The oldest of two equal ones")
        let requests = service.requests.count
        await session.choose(AlbumTagService.id(0, edition: 1), for: first.id)
        XCTAssertEqual(session.albums.first?.plan?.sharedFields.first { $0.field == .year }?.newValue, "1990")
        XCTAssertEqual(session.albums.first?.isTicked, true, "Chosen by hand")
        XCTAssertGreaterThan(service.requests.count, requests)

        session.search(first.id, album: "Album 7", artist: "")
        await session.task?.value
        XCTAssertEqual(session.albums.first?.plan?.release.title, "Album 7")
        XCTAssertEqual(session.albums.last?.state, .found)
    }

    func testASearchDuringACoverDownloadStillGetsTheNewCover() async throws {
        let (service, session) = await start(1)
        let id = try XCTUnwrap(session.albums.first?.id)
        var again: Task<Void, Never>?
        service.instead = { [weak session] url in
            guard url.contains("coverartarchive.org"), url.contains(AlbumTagService.id(0)) else { return nil }
            await MainActor.run {
                guard again == nil, let session else { return }
                session.search(id, album: "Album 7", artist: "")
                again = session.task
            }
            return nil
        }
        session.search()
        let first = session.task
        await first?.value
        await again?.value
        XCTAssertEqual(session.albums[0].plan?.release.title, "Album 7")
        XCTAssertFalse(session.albums[0].isFetchingCover)
        XCTAssertEqual(session.albums[0].cover?.data, AlbumTagService.picture)
    }

    func testAReleaseThatFailedCanBePickedAgainAndASearchStartsAfresh() async throws {
        let (service, session) = await start(1)
        session.search()
        await session.task?.value
        let id = try XCTUnwrap(session.albums.first?.id), other = AlbumTagService.id(0, edition: 1)
        service.instead = { $0.contains(other) ? HTTPResponse(statusCode: 500) : nil }
        await session.choose(other, for: id)
        guard case .failed = session.albums[0].state else { return XCTFail("It could not be loaded") }
        service.instead = { _ in nil }
        await session.choose(other, for: id)
        XCTAssertEqual(session.albums[0].plan?.release.id, other)

        service.instead = { $0.contains(other) ? HTTPResponse(statusCode: 500) : nil }
        await session.choose(AlbumTagService.id(0), for: id)
        session.edit(id) { $0.state = .failed("") }
        var offered: Int?
        service.instead = { [weak session] _ in
            let count = await MainActor.run { session?.albums.first?.choices.count }
            await MainActor.run { offered = offered ?? count }
            return nil
        }
        session.search()
        await session.task?.value
        XCTAssertEqual(offered, 0, "Nothing to pick that the running search would replace")
    }

    func testOnlySongsWithoutACoverGetOneUnlessAsked() async throws {
        let service = AlbumTagService(), session = service.session()
        var songs = AlbumTagService.songs(ofAlbum: 0)
        songs[1].hasFrontCover = true
        await session.load(songs)
        session.search()
        await session.task?.value
        let id = try XCTUnwrap(session.albums.first?.id)
        XCTAssertEqual(session.albums[0].coverSongs(), [songs[0].id, songs[2].id])
        session.edit(id) { $0.replacesCovers = true }
        XCTAssertEqual(session.albums[0].coverSongs().count, 3)
        session.edit(id) { $0.plan?.setIncluded(false, song: songs[0].id) }
        XCTAssertEqual(session.albums[0].changedSongs, [songs[1].id, songs[2].id], "A song left out gets nothing at all")
        session.edit(id) { $0.usesCover = false }
        XCTAssertEqual(session.albums[0].coverSongs(), [])
    }

    func testAnotherSelectionForgetsTheSearchOfTheFirst() async throws {
        let (_, session) = await start(3)
        session.search()
        await session.load(AlbumTagService.songs(ofAlbum: 9))
        XCTAssertFalse(session.isLookingUp)
        XCTAssertEqual(session.albums.map(\.state), [.waiting])
        XCTAssertEqual(session.shown?.group.album, "Album 9")
    }
}
