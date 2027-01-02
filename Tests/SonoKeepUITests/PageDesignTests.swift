import AppKit
import SwiftUI
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Things the pictures of the pages showed: words with too little room, rows with too much, buttons in the wrong place.
@MainActor
final class PageDesignTests: XCTestCase {
    /// Enough albums to scroll.
    private static let albumSongs: [Track] = (0..<60).map {
        Track(filePath: "/Music/\($0).flac", format: .flac, isLossless: true, title: "Song \($0)", artists: ["Artist \($0 % 30)"], album: "Album \($0)")
    }


    override func setUp() async throws {
        try await super.setUp()
        StudioPassManager.shared.setOwnedForTesting(true)
    }

    override func tearDown() async throws {
        StudioPassManager.shared.setOwnedForTesting(false)
        try await super.tearDown()
    }

    private func opened(_ size: NSSize, dark: Bool = false, _ page: SidebarDestination, songs: [Track]? = nil) async throws -> MacRobot {
        let robot = try await MacRobot(size: size, tracks: songs ?? MacRobot.songs(48)) { $0.destination = page }
        if dark { robot.state.editLook { $0.scheme = .dark } }
        await robot.show(forPicture: true)
        await robot.settle(1)
        return robot
    }

    /// How many points of a part of the window fulfil something. Measured from the top left corner of the window, in points.
    private func count(_ robot: MacRobot, _ part: NSRect, where fits: (_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> Bool) throws -> Int {
        let picture = NSBitmapImageRep(cgImage: try XCTUnwrap(ZZPictureTests.onScreen(robot.window)))
        let scale = CGFloat(picture.pixelsWide) / robot.window.frame.width
        var found = 0
        for x in Int(part.minX)..<Int(part.maxX) {
            for y in Int(part.minY)..<Int(part.maxY) {
                let place = (x: Int(CGFloat(x) * scale), y: Int(CGFloat(y) * scale))
                guard place.x < picture.pixelsWide, place.y < picture.pixelsHigh,
                      let color = picture.colorAt(x: place.x, y: place.y)?.usingColorSpace(.sRGB) else { continue }
                if fits(color.redComponent, color.greenComponent, color.blueComponent) { found += 1 }
            }
        }
        return found
    }

    private let window = NSSize(width: 1_000, height: 700)

    /// Before the first scan there was only a line of text at the top.
    func testTheEmptyDuplicatesPageHasItsButtonInTheMiddle() async throws {
        let before = DuplicateUndoSessionStore.shared.hasScanned
        DuplicateUndoSessionStore.shared.hasScanned = false
        defer { DuplicateUndoSessionStore.shared.hasScanned = before }
        let robot = try await opened(window, .duplicateFinder)
        defer { robot.close() }
        let blue = try count(robot, NSRect(x: 500, y: 250, width: 220, height: 220)) { red, _, blue in blue > 0.6 && blue - red > 0.4 }
        XCTAssertGreaterThan(blue, 300, "no button in the middle of the page")
    }

    /// The buttons beside them left 117 points for the words, and one sentence took four lines.
    func testTheWordsOfAHealthProblemHaveTheWidthOfTheRow() async throws {
        let robot = try await opened(window, dark: true, .libraryHealth)
        defer { robot.close() }
        let checked = await eventually { !robot.state.isHealthScanning && robot.state.latestHealthReport != nil }
        XCTAssertTrue(checked)
        await robot.settle(0.6)
        // Below the place of the old buttons, right of the old column of words.
        let bright = try count(robot, NSRect(x: 740, y: 172, width: 120, height: 60)) { red, green, blue in min(red, green, blue) > 0.4 }
        XCTAssertGreaterThan(bright, 20, "the words do not use the width of the row")
        // The chosen category was grey.
        let accent = try count(robot, NSRect(x: 230, y: 195, width: 220, height: 80)) { red, _, blue in blue - red > 0.1 }
        XCTAssertGreaterThan(accent, 1_500, "the chosen category does not have the accent")
    }

    /// The word "Title" stood 20 points to the left of the titles, which leave room for a mark before them.
    func testTheHeaderStandsAboveTheTitles() async throws {
        let robot = try await opened(window, .allTracks, songs: MacRobot.songs(24))
        defer { robot.close() }
        let table = try XCTUnwrap(robot.table)
        func words(_ name: String) throws -> (x: CGFloat, indent: CGFloat) {
            let index = try XCTUnwrap(table.tableColumns.firstIndex { $0.identifier.rawValue == name })
            let cell = try XCTUnwrap(table.view(atColumn: index, row: 0, makeIfNecessary: true) as? NSTableCellView)
            cell.layoutSubtreeIfNeeded()
            return (try XCTUnwrap(cell.textField).frame.minX, SongTableHeaderCell.indent(of: table.tableColumns[index]))
        }
        let title = try words("title"), artist = try words("artist")
        XCTAssertEqual(title.x - title.indent, artist.x - artist.indent, accuracy: 1)
    }

    /// Always shown, as with a mouse, it stood half outside the window, and the covers 8 points too far left.
    func testTheScrollBarOfTheAlbumsIsInTheWindow() async throws {
        let robot = try await MacRobot(size: NSSize(width: 900, height: 640), tracks: Self.albumSongs) { $0.destination = .albums }
        defer { robot.close() }
        await robot.show(forPicture: true)
        await robot.settle(0.5)
        func bars() -> [NSRect] {
            robot.views(NSScroller.self).filter { !$0.isHiddenOrHasHiddenAncestor && $0.bounds.height > $0.bounds.width }
                .map { $0.convert($0.bounds, to: nil) }
        }
        for width in [900.0, 1_200, 1_000] {
            robot.window.setContentSize(NSSize(width: width, height: 640))
            await robot.settle(0.6)
            print("zprobe: error: scroll bars at \(width): \(bars().map { "\(Int($0.minX))-\(Int($0.maxX))" })")
            for bar in bars() { XCTAssertLessThanOrEqual(bar.maxX, width + 0.5, "\(bar)") }
        }
    }

    /// The covers took as much of the height as the songs, whether they needed it or not.
    func testTheAlbumsOfAGenreLeaveTheHeightToTheSongs() async throws {
        let songs = MacRobot.songs(48).map { song in
            var song = song
            song.genres = ["Jazz"]
            return song
        }
        let robot = try await opened(NSSize(width: 900, height: 600), .genres, songs: songs)
        defer { robot.close() }
        let high = await eventually(within: 5) { (robot.table?.enclosingScrollView?.frame.height ?? 0) > 255 }
        XCTAssertTrue(high, "the songs have \(robot.table?.enclosingScrollView?.frame.height ?? 0) points")
    }
}
