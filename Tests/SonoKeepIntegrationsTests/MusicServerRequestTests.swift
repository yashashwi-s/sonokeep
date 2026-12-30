import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

/// Questions other music apps ask the Mac's own music server, in the words they really use.
final class MusicServerRequestTests: XCTestCase {
    private var folder: URL!
    private var server: MacOpenSubsonicServer!
    private var port: UInt16 = 0
    private let sound = Data((0..<1_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sk-requests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func song(_ title: String, artist: String, album: String, genre: String, year: Int) throws -> Track {
            let file = folder.appendingPathComponent("\(UUID().uuidString).flac")
            try sound.write(to: file)
            return Track(
                filePath: file.path, fileSize: Int64(sound.count), format: .flac, durationSeconds: 200, title: title,
                artists: [artist], album: album, albumArtists: [artist], genres: [genre], year: year
            )
        }
        let database = try LibraryDatabase(inMemory: true)
        try await database.upsertTracks([
            song("Dancing Queen", artist: "ABBA", album: "Arrival", genre: "Pop", year: 1976),
            song("Mamma Mia", artist: "Abba", album: "ABBA", genre: "Pop", year: 1975),
            song("So What", artist: "Miles Davis", album: "Kind of Blue", genre: "Jazz", year: 1959)
        ])
        server = MacOpenSubsonicServer(database: database)
        port = try await server.start(port: 0, username: "me", password: "secret")
    }

    override func tearDown() async throws {
        server?.stop()
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func url(_ endpoint: String, _ query: [String: String] = [:]) throws -> URL {
        var parts = try XCTUnwrap(URLComponents(string: "http://127.0.0.1:\(port)/rest/\(endpoint)"))
        parts.queryItems = OpenSubsonicAuth.makeQueryItems(username: "me", password: "secret")
            + query.map { URLQueryItem(name: $0.key, value: $0.value) }
        return try XCTUnwrap(parts.url)
    }

    private func answer(_ endpoint: String, _ query: [String: String] = [:]) async throws -> [String: Any] {
        let (data, _) = try await URLSession.shared.data(from: url(endpoint, query))
        let top = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(top["subsonic-response"] as? [String: Any])
    }

    private func titles(_ endpoint: String, _ box: String, _ query: [String: String]) async throws -> [String] {
        let songs = (try await answer(endpoint, query)[box] as? [String: Any])?["song"] as? [[String: Any]]
        return try XCTUnwrap(songs).compactMap { $0["title"] as? String }.sorted()
    }

    /// Apps that copy the whole library ask for `""`, others put a star behind every word.
    func testASearchForNothingInQuotesReturnsEverything() async throws {
        let all = ["Dancing Queen", "Mamma Mia", "So What"]
        for query in ["", "\"\"", "*"] {
            let found = try await titles("search3", "searchResult3", ["query": query])
            XCTAssertEqual(found, all, query)
        }
        for query in ["queen*", "\"dancing queen\""] {
            let found = try await titles("search3", "searchResult3", ["query": query])
            XCTAssertEqual(found, ["Dancing Queen"], query)
        }
    }

    func testRandomSongsKeepToTheGenreAndTheYears() async throws {
        let jazz = try await titles("getRandomSongs", "randomSongs", ["genre": "jazz", "size": "50"])
        XCTAssertEqual(jazz, ["So What"])
        let seventies = try await titles("getRandomSongs", "randomSongs", ["fromYear": "1970", "toYear": "1979", "size": "50"])
        XCTAssertEqual(seventies, ["Dancing Queen", "Mamma Mia"])
        let all = try await titles("getRandomSongs", "randomSongs", ["size": "50"])
        XCTAssertEqual(all.count, 3)
    }

    /// "ABBA" and "Abba" have one ID, so an app must not get two artists with it.
    func testAnArtistWrittenInTwoWaysIsListedOnce() async throws {
        let index = (try await answer("getArtists")["artists"] as? [String: Any])?["index"] as? [[String: Any]]
        let artists = try XCTUnwrap(index).flatMap { $0["artist"] as? [[String: Any]] ?? [] }
        XCTAssertEqual(artists.count, 2)
        XCTAssertEqual(Set(artists.compactMap { $0["id"] as? String }).count, 2)
        let abba = artists.first { ($0["name"] as? String)?.lowercased() == "abba" }
        XCTAssertEqual(abba?["albumCount"] as? Int, 2)
    }

    /// An app that goes on with a song it already has completely must hear that nothing is left, not get the song again.
    func testAPartBehindTheEndOfTheSongIsRefused() async throws {
        let found = try await answer("search3", ["query": "so what"])["searchResult3"] as? [String: Any]
        let id = try XCTUnwrap((found?["song"] as? [[String: Any]])?.first?["id"] as? String)
        func part(_ range: String) async throws -> (status: Int, place: String?, data: Data) {
            var request = URLRequest(url: try url("stream", ["id": id]))
            request.setValue(range, forHTTPHeaderField: "Range")
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = try XCTUnwrap(response as? HTTPURLResponse)
            return (http.statusCode, http.value(forHTTPHeaderField: "Content-Range"), data)
        }
        for range in ["bytes=1000-", "bytes=5000-6000", "bytes=-0"] {
            let (status, place, data) = try await part(range)
            XCTAssertEqual(status, 416, range)
            XCTAssertEqual(place, "bytes */1000", range)
            XCTAssertTrue(data.isEmpty, range)
        }
        let last = try await part("bytes=999-")
        XCTAssertEqual(last.status, 206)
        XCTAssertEqual(last.data, sound.suffix(1))
        let beyond = try await part("bytes=990-5000")
        XCTAssertEqual(beyond.place, "bytes 990-999/1000")
        XCTAssertEqual(beyond.data, sound.suffix(10))
        // What makes no sense is not a range at all.
        for range in ["bytes=5-3", "bytes=a-b", "seconds=1-2"] {
            let whole = try await part(range)
            XCTAssertEqual(whole.status, 200, range)
            XCTAssertEqual(whole.data, sound, range)
        }
    }
}
