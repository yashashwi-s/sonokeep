import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

final class TrackNumberColumnPolicyTests: XCTestCase {
    private func makeTrack(
        title: String,
        album: String,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        discTotal: Int? = nil
    ) -> Track {
        Track(
            sourceID: UUID(),
            filePath: "/Music/\(album)/\(title).flac",
            format: .flac,
            durationSeconds: 180,
            title: title,
            artists: ["Artist"],
            album: album,
            trackNumber: trackNumber,
            discNumber: discNumber,
            discTotal: discTotal
        )
    }

    func testFlatMultiAlbumAllTracksUsesSequentialNumbers() {
        let tracks = [
            makeTrack(title: "Track A1", album: "Kind of Blue", trackNumber: 1),
            makeTrack(title: "Track A2", album: "Kind of Blue", trackNumber: 2),
            makeTrack(title: "Track B1", album: "A Love Supreme", trackNumber: 1),
            makeTrack(title: "Track B2", album: "A Love Supreme", trackNumber: 2)
        ]

        let isSingle = TrackNumberColumnPolicy.isSingleAlbum(tracks: tracks)
        XCTAssertFalse(isSingle)

        let useAlbumNumbers = TrackNumberColumnPolicy.shouldUseAlbumTrackNumbers(
            groupByField: nil,
            destination: .allTracks,
            sortField: "album",
            isSingleAlbumContext: isSingle
        )
        XCTAssertFalse(useAlbumNumbers)

        let rendered = tracks.enumerated().map { idx, track in
            TrackNumberColumnPolicy.formattedTrackNumber(
                for: track,
                displayIndex: idx + 1,
                useAlbumTrackNumbers: useAlbumNumbers
            )
        }
        XCTAssertEqual(rendered, ["1", "2", "3", "4"])
    }

    func testSingleAlbumFilteredViewUsesAlbumTrackNumbers() {
        let tracks = [
            makeTrack(title: "So What", album: "Kind of Blue", trackNumber: 1, discNumber: 1, discTotal: 2),
            makeTrack(title: "Freddie Freeloader", album: "kind of blue ", trackNumber: 2, discNumber: 1, discTotal: 2),
            makeTrack(title: "Flamenco Sketches (Alt)", album: "KIND OF BLUE", trackNumber: 1, discNumber: 2, discTotal: 2)
        ]

        let isSingle = TrackNumberColumnPolicy.isSingleAlbum(tracks: tracks)
        XCTAssertTrue(isSingle)

        XCTAssertTrue(
            TrackNumberColumnPolicy.shouldUseAlbumTrackNumbers(
                groupByField: nil,
                destination: .allTracks,
                sortField: "album",
                isSingleAlbumContext: isSingle
            )
        )
        XCTAssertTrue(
            TrackNumberColumnPolicy.shouldUseAlbumTrackNumbers(
                groupByField: nil,
                destination: .allTracks,
                sortField: "trackNumber",
                isSingleAlbumContext: isSingle
            )
        )
        XCTAssertFalse(
            TrackNumberColumnPolicy.shouldUseAlbumTrackNumbers(
                groupByField: nil,
                destination: .allTracks,
                sortField: "title",
                isSingleAlbumContext: isSingle
            )
        )

        let rendered = tracks.enumerated().map { idx, track in
            TrackNumberColumnPolicy.formattedTrackNumber(
                for: track,
                displayIndex: idx + 1,
                useAlbumTrackNumbers: true
            )
        }
        XCTAssertEqual(rendered, ["1-1", "1-2", "2-1"])
    }

    func testGroupedByAlbumAlwaysUsesAlbumTrackNumbers() {
        let tracks = [
            makeTrack(title: "A1", album: "Album One", trackNumber: 1),
            makeTrack(title: "B3", album: "Album Two", trackNumber: 3)
        ]

        let isSingle = TrackNumberColumnPolicy.isSingleAlbum(tracks: tracks)
        XCTAssertFalse(isSingle)

        let useAlbumNumbers = TrackNumberColumnPolicy.shouldUseAlbumTrackNumbers(
            groupByField: "album",
            destination: .allTracks,
            sortField: "title",
            isSingleAlbumContext: isSingle
        )
        XCTAssertTrue(useAlbumNumbers)
    }

    func testGroupedByArtistUsesSequentialGroupNumbers() {
        let tracks = [
            makeTrack(title: "A1", album: "Single Album", trackNumber: 5),
            makeTrack(title: "A2", album: "Single Album", trackNumber: 6)
        ]

        let isSingle = TrackNumberColumnPolicy.isSingleAlbum(tracks: tracks)
        XCTAssertTrue(isSingle)

        let useAlbumNumbers = TrackNumberColumnPolicy.shouldUseAlbumTrackNumbers(
            groupByField: "artist",
            destination: .allTracks,
            sortField: "album",
            isSingleAlbumContext: isSingle
        )
        XCTAssertFalse(useAlbumNumbers)

        let rendered = tracks.enumerated().map { idx, track in
            TrackNumberColumnPolicy.formattedTrackNumber(
                for: track,
                displayIndex: idx + 1,
                useAlbumTrackNumbers: useAlbumNumbers
            )
        }
        XCTAssertEqual(rendered, ["1", "2"])
    }

    func testManualPlaylistAndRecentlyAddedNeverUseAlbumTrackNumbersWhenUngrouped() {
        XCTAssertFalse(
            TrackNumberColumnPolicy.shouldUseAlbumTrackNumbers(
                groupByField: nil,
                destination: .manualPlaylist(UUID()),
                sortField: "album",
                isSingleAlbumContext: true
            )
        )
        XCTAssertFalse(
            TrackNumberColumnPolicy.shouldUseAlbumTrackNumbers(
                groupByField: nil,
                destination: .recentlyAdded,
                sortField: "trackNumber",
                isSingleAlbumContext: true
            )
        )
    }

    func testEmptyOrBlankAlbumIsNotSingleAlbumContext() {
        XCTAssertFalse(TrackNumberColumnPolicy.isSingleAlbum(tracks: []))
        let blankTracks = [
            makeTrack(title: "Untitled 1", album: "   ", trackNumber: 1),
            makeTrack(title: "Untitled 2", album: "", trackNumber: 2)
        ]
        XCTAssertFalse(TrackNumberColumnPolicy.isSingleAlbum(tracks: blankTracks))
    }
}
