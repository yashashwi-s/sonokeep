import XCTest
@testable import SonoKeepCore

/// Quick lookups in a large library must give what looking at every song gives.
final class LargeLibraryLookupSpeedTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("lookup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private let names = ["", " ", "Groß", "GROSS", "Große", "Café", "Cafe\u{301}", "CAFÉ", "Live", "live", "LIVE  ", "Live (Disc 2)", "Live CD1", "Ärzte", "ärzte"]

    private func songs(_ count: Int, sources: [UUID?] = [nil]) -> [Track] {
        (0..<count).map { index in
            var track = Track(
                sourceID: sources.randomElement()!, filePath: "/M/\(names.randomElement()!)/\(index * 7919 % count).flac", isOffline: index % 3 == 0,
                artworkHash: [nil, "", "a\(index)", "b\(index)"].randomElement()!, title: names.randomElement()!, album: names.randomElement()!,
                trackNumber: [nil, 0, 1, 2].randomElement()!, discNumber: [nil, 1, 2].randomElement()!
            )
            track.artists = [[], [names.randomElement()!], [names.randomElement()!, names.randomElement()!]].randomElement()!
            track.albumArtists = Bool.random() ? [] : [names.randomElement()!]
            track.genres = [[], ["Jazz"], ["jazz", "Rock"], [names.randomElement()!]].randomElement()!
            return track
        }
    }

    func testSongsOfAnAlbumAreAllFound() async throws {
        let database = try LibraryDatabase(url: folder.appendingPathComponent("library.sqlite"))
        // One album in more spellings than one question to the library holds.
        let spellings = (0..<512).map { bits in
            String("abcdefghi".enumerated().map { bits >> $0.offset & 1 == 1 ? Character($0.element.uppercased()) : $0.element })
        }
        try await database.upsertTracks(songs(900) + spellings.map { Track(filePath: "/M/\($0).flac", album: $0) })
        let all = try await database.fetchAllTracks()
        func token(_ album: String) -> String { AlbumGrouper.normalizeGroupingToken(AlbumGrouper.stripDiscSuffix(from: album).0) }
        for name in names + ["Abcdefghi"] {
            let found = try await database.fetchTracks(matchingAlbum: name)
            let expected = token(name).isEmpty ? [] : all.filter { token($0.album) == token(name) }
            XCTAssertEqual(found.count, expected.count, name)
            XCTAssertEqual(Set(found.map(\.id)), Set(expected.map(\.id)), name)
            if name != "Abcdefghi" {
                let places = found.map { ($0.discNumber ?? 1) * 10 + ($0.trackNumber ?? 0) }
                XCTAssertEqual(places, places.sorted(), name)
            }
        }
        await database.close()
    }

    func testEveryValueShowsTheCoverOfTheSameSong() async throws {
        let database = try LibraryDatabase(url: folder.appendingPathComponent("library.sqlite"))
        let sources = [LibrarySource(name: "A", rootPath: "/A"), LibrarySource(name: "B", rootPath: "/B")]
        for source in sources { try await database.upsertSource(source) }
        try await database.upsertTracks(songs(700, sources: [nil, sources[0].id, sources[1].id]))
        let all = try await database.fetchAllTracks()
        let fields: [(BrowserPaneField, (Track) -> [String])] = [
            (.genre, { $0.genres }), (.albumArtist, { [$0.albumArtistDisplay] }), (.artist, { $0.artists }), (.album, { [$0.album] }), (.year, { _ in [] })
        ]
        for source in [nil, sources[0].id, UUID()] {
            let found = try await database.fetchFacetRepresentativeArtwork(fields: fields.map(\.0), sourceID: source)
            for (pane, (field, values)) in zip(found, fields) {
                var expected: [String: (hash: String?, path: String?)] = [:]
                func cover(_ song: Track) -> String? { song.artworkHash?.isEmpty == false ? song.artworkHash : nil }
                let inOrder = all.filter { source == nil || $0.sourceID == source }.sorted { a, b in
                    (cover(a) == nil) == (cover(b) == nil) ? a.filePath.utf8.lexicographicallyPrecedes(b.filePath.utf8) : cover(a) != nil
                }
                for song in inOrder {
                    for value in values(song) where !PlainText.isBlank(value) && expected[value] == nil { expected[value] = (cover(song), song.filePath) }
                }
                XCTAssertEqual(Set(pane.keys), Set(expected.keys), "\(field)")
                for (value, song) in expected {
                    XCTAssertEqual(pane[value]?.hash, song.hash, "\(field) \(value)")
                    XCTAssertEqual(pane[value]?.path, song.path, "\(field) \(value)")
                }
            }
        }
        await database.close()
    }
}
