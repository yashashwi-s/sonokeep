import SonoKeepCore
import SwiftUI
import UIKit
import XCTest
@testable import SonoKeep

/// The pages of the library, the search, the tag editor and the instruments.
@MainActor
final class MobileLibraryPagesTests: XCTestCase {
    private func views<V: UIView>(in view: UIView, as type: V.Type) -> [V] {
        view.subviews.flatMap { child -> [V] in
            let own = (child as? V).map { [$0] } ?? []
            return own + views(in: child, as: type)
        }
    }

    func testProgressAppearsOnlyWhenTheWorkTakesLonger() async throws {
        let connected = await eventually { !UIApplication.shared.connectedScenes.isEmpty }
        XCTAssertTrue(connected)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        window.rootViewController = UIHostingController(rootView: MobileLateView { MobileRowPressFeedback() })
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        XCTAssertTrue(views(in: window, as: MobileRowPressFeedback.PressView.self).isEmpty, "Nothing shows at once")

        let appeared = await eventually {
            window.layoutIfNeeded()
            return !self.views(in: window, as: MobileRowPressFeedback.PressView.self).isEmpty
        }
        XCTAssertTrue(appeared)
    }

    func testButtonsOfWordsAreLargeEnoughForAFinger() {
        let button = Button("A") {}.buttonStyle(MobileTextButtonStyle())
        let size = UIHostingController(rootView: button).sizeThatFits(in: CGSize(width: 300, height: 300))
        XCTAssertGreaterThanOrEqual(size.width, 44)
        XCTAssertGreaterThanOrEqual(size.height, 44)
    }

    func testPlayAndShuffleStandBelowEachOtherWhenTheirWordsDoNotFit() {
        func height(_ width: CGFloat) -> CGFloat {
            let bar = MobilePlayShuffleBar(playTitle: "Play Everything", onPlay: {}, onShuffle: {})
                .environment(\.dynamicTypeSize, .large)
            return UIHostingController(rootView: bar).sizeThatFits(in: CGSize(width: width, height: 400)).height
        }
        XCTAssertGreaterThan(height(220), height(600) * 1.5)
    }

    // MARK: - Albums

    private func song(_ title: String, album: String = "Blue", artist: String = "Ann") -> Track {
        Track(filePath: "/tmp/\(album)/\(title).flac", format: .flac, title: title, artists: [artist], album: album)
    }

    func testAlbumSearchIgnoresTheSpaceTheKeyboardAdds() {
        let albums = AlbumGrouper.group(tracks: [song("One"), song("Two", album: "Red", artist: "Bo")])
        let query = AlbumGridQuery(filter: .all, sort: .title, version: 1, search: "blue ")
        XCTAssertEqual(query.compute(from: albums).map(\.title), ["Blue"])
        XCTAssertEqual(query, AlbumGridQuery(filter: .all, sort: .title, version: 1, search: "blue"))
    }

    func testPageWithoutAlbumsSaysWhy() {
        func reason(_ filter: MobileAlbumReleaseFilter, _ search: String) -> AlbumGridQuery.EmptyReason {
            AlbumGridQuery(filter: filter, sort: .artist, version: 1, search: search).emptyReason
        }
        XCTAssertEqual(reason(.all, ""), .noAlbums)
        XCTAssertEqual(reason(.all, "  "), .noAlbums)
        XCTAssertEqual(reason(.ep, ""), .filter)
        XCTAssertEqual(reason(.all, "xyz"), .search)
        XCTAssertEqual(reason(.ep, "xyz"), .searchWithFilter)
    }

    func testRackFindsTheAlbumsOwnedOnARecord() throws {
        let albums = AlbumGrouper.group(tracks: [song("One"), song("Two", album: "Red", artist: "Bo")])
        let blue = try XCTUnwrap(albums.first { $0.title == "Blue" })
        let first = try XCTUnwrap(blue.tracks.first)
        let edition = PhysicalEdition(
            albumKey: AlbumGrouper.canonicalAlbumKey(for: first), artist: "Ann", title: "Blue", format: .lp12
        )
        XCTAssertEqual(MobileRecordRackView.physicalFormats(of: albums, in: [edition]), [blue.id: .lp12])
        XCTAssertTrue(MobileRecordRackView.physicalFormats(of: albums, in: []).isEmpty)
    }

    // MARK: - Folders

    /// "Ann" found by its name said "0 songs", because all of its songs are in the folders inside.
    func testAFolderRowCountsTheSongsItPlays() {
        let blue = MobileFolderNode(
            id: "/Music/Ann/Blue", name: "Blue", path: "/Music/Ann/Blue", subfolders: [],
            tracks: [song("One"), song("Two")], totalTrackCount: 2
        )
        let ann = MobileFolderNode(
            id: "/Music/Ann", name: "Ann", path: "/Music/Ann", subfolders: [blue], tracks: [song("Loose")], totalTrackCount: 3
        )
        XCTAssertEqual(FoldersBrowserView.songCount(of: ann, in: .hierarchical), 3)
        XCTAssertEqual(FoldersBrowserView.songCount(of: ann, in: .flat), 1, "In one list the folder inside has its own row")
        for mode in MobileFolderBrowseMode.allCases {
            XCTAssertEqual(
                FoldersBrowserView.tracks(of: ann, in: mode).count, FoldersBrowserView.songCount(of: ann, in: mode)
            )
        }
    }

    // MARK: - Instruments

    func testTravelVaultFindsAlbumsByArtistAndSongsByTitle() {
        let tracks = [song("One"), song("Two", album: "Red", artist: "Bo")]
        let albums = AlbumGrouper.group(tracks: tracks)
        let byArtist = MobileTravelVaultView.matches("bo", albums: albums, tracks: tracks)
        XCTAssertEqual(byArtist.albums.map(\.title), ["Red"])
        XCTAssertEqual(byArtist.tracks.map(\.title), ["Two"])
        let byTitle = MobileTravelVaultView.matches("ONE", albums: albums, tracks: tracks)
        XCTAssertTrue(byTitle.albums.isEmpty)
        XCTAssertEqual(byTitle.tracks.map(\.title), ["One"])
    }
}
