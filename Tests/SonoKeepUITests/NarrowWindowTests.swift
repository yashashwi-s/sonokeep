import AppKit
import SwiftUI
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Nothing is pushed out of a small window, and no word is cut off in a row of segments.
@MainActor
final class NarrowWindowTests: XCTestCase {
    /// Panes that reach further than the window. Panes inside a page that scrolls sideways may do that.
    static func panesOutside(_ robot: MacRobot) -> [String] {
        guard let content = robot.window.contentView else { return ["no content"] }
        let edge = content.convert(content.bounds, to: nil).maxX
        return robot.views(NSSplitView.self).filter { $0.enclosingScrollView == nil }.compactMap { pane -> String? in
            let frame = pane.convert(pane.bounds, to: nil)
            guard frame.maxX > edge + 1 || frame.minX < -1 else { return nil }
            let parts = pane.arrangedSubviews.map { "\(Int($0.frame.minX))+\(Int($0.frame.width)) needs \(Int($0.fittingSize.width))" }
            return "\(Int(frame.minX))–\(Int(frame.maxX)) in \(Int(edge)), parts \(parts), safe area \(pane.safeAreaInsets.left) \(pane.safeAreaInsets.right)"
        }
    }

    /// The right panel has come in completely: the songs end where it begins. Pages without a song list always pass.
    static func panelIsIn(_ robot: MacRobot) -> Bool {
        guard let list = robot.table?.enclosingScrollView, let content = robot.window.contentView else { return true }
        return list.convert(list.bounds, to: nil).maxX <= content.convert(content.bounds, to: nil).maxX - 280
    }

    /// A panel opened while the one before still slid out was closed again by the system's late "closed".
    func testAPanelOpenedRightAfterClosingStays() async throws {
        let robot = try await MacRobot(size: NSSize(width: 1_200, height: 760), tracks: MacRobot.songs(80)) { $0.destination = .allTracks }
        defer { robot.close() }
        await robot.show()
        let state = robot.state
        state.setStudioRightPanel(.artworkInspector)
        let isThere = await eventually(within: 4) { await robot.settle(0.05); return Self.panelIsIn(robot) }
        XCTAssertTrue(isThere)
        for pause in [0.0, 0.03, 0.08, 0.15, 0.25, 0.35] {
            state.toggleStudioRightPanel()
            if pause > 0 { await robot.settle(pause) }
            state.toggleStudioRightPanel()
            await robot.settle(1)
            XCTAssertFalse(state.studioWorkspace.rightPanelSlots.isEmpty, "closed again, opened after \(pause) s")
            let isBack = await eventually(within: 3) { await robot.settle(0.05); return Self.panelIsIn(robot) }
            XCTAssertTrue(isBack, "does not show, opened after \(pause) s")
        }
        // Closing it later still works.
        state.toggleStudioRightPanel()
        let isGone = await eventually(within: 3) { await robot.settle(0.05); return !Self.panelIsIn(robot) }
        XCTAssertTrue(isGone)
        XCTAssertTrue(state.studioWorkspace.rightPanelSlots.isEmpty)
    }

    /// Before, the window needed 1,238 points as soon as the right panel was open. In a smaller one the panel lay outside.
    func testTheRightPanelIsInsideASmallWindow() async throws {
        let robot = try await MacRobot(size: NSSize(width: 900, height: 600), tracks: MacRobot.songs(120)) { state in
            state.destination = .allTracks
            state.currentTrack = state.allTracks.first
        }
        defer { robot.close() }
        await robot.show()
        let state = robot.state
        state.setStudioRightPanel(.artworkInspector)
        let pages: [SidebarDestination] = [
            .allTracks, .albums, .home, .artists, .genres, .folders, .classical, .eqAndDSP, .playQueue, .devices, .insights(.overview),
            .importExport, .libraryHealth, .tagWorkbench
        ]
        for page in pages {
            state.destination = page
            await robot.settle(0.3)
            var inside = await eventually { Self.panesOutside(robot).isEmpty }
            // Not only for the moment before the page is built.
            await robot.settle(0.4)
            if inside { inside = await eventually(within: 3) { Self.panesOutside(robot).isEmpty } }
            XCTAssertTrue(inside, "\(page): \(Self.panesOutside(robot))")
            let isIn = await eventually(within: 5) { Self.panelIsIn(robot) }
            XCTAssertTrue(isIn, "\(page): the songs reach over the place of the right panel")
        }
        XCTAssertLessThanOrEqual(robot.window.contentView?.frame.width ?? 0, 901)
        // The table keeps a useful part of the window.
        state.destination = .allTracks
        let wide = await eventually { (robot.table?.enclosingScrollView?.frame.width ?? 0) >= 280 }
        XCTAssertTrue(wide, "song list \(robot.table?.enclosingScrollView?.frame.width ?? 0) points wide")
    }

    /// Beside the right panel, the list and the songs asked for another width in every pass of the layout, without end, and the system
    /// ended the app.
    func testArtistsGenresAndFoldersStandStillBesideTheRightPanel() async throws {
        let robot = try await MacRobot(size: NSSize(width: 1_280, height: 640), tracks: MacRobot.songs(120)) { $0.destination = .folders }
        defer { robot.close() }
        await robot.show()
        let state = robot.state
        for page in [SidebarDestination.folders, .artists, .genres] {
            state.destination = page
            await robot.settle(0.6)
            for panel in [RightPanelMode.artworkInspector, .queue] {
                state.setStudioRightPanel(panel)
                await robot.settle(0.6)
                // Without the sidebar the page is wider, and with it narrower again.
                for _ in 0..<2 {
                    state.editDetails { $0.sidebar.toggle() }
                    await robot.settle(0.6)
                }
                let isIn = await eventually(within: 5) { await robot.settle(0.05); return Self.panelIsIn(robot) }
                XCTAssertTrue(isIn, "\(page): the songs reach over the place of the right panel")
            }
            state.setStudioRightPanel(.none)
            await robot.settle(0.6)
        }
    }

    /// The list of artists took half of the page, and the songs beside it were cut off.
    func testTheListLeavesRoomForTheSongsInASmallWindow() async throws {
        let robot = try await MacRobot(size: NSSize(width: 900, height: 600), tracks: MacRobot.songs(120)) { $0.destination = .artists }
        defer { robot.close() }
        await robot.show()
        for page in [SidebarDestination.artists, .genres, .folders] {
            robot.state.destination = page
            /// List and songs, without what lies below the sidebar.
            func panes() -> [CGFloat] {
                // The split view of the page is the one nearest to the songs.
                var view = robot.table?.superview
                while let here = view, !(here is NSSplitView) { view = here.superview }
                guard let split = view as? NSSplitView, var widths = Optional(split.arrangedSubviews.map(\.frame.width)), !widths.isEmpty else { return [] }
                widths[0] -= split.safeAreaInsets.left
                return widths
            }
            let fits = await eventually {
                let widths = panes()
                return widths.count == 2 && widths[0] <= 262 && (robot.table?.enclosingScrollView?.frame.width ?? 0) >= 400
            }
            XCTAssertTrue(fits, "\(page): panes \(panes()), songs \(robot.table?.enclosingScrollView?.frame.width ?? 0)")
        }
        XCTAssertEqual(ListPaneWidth.limit(page: 1_600, most: 330, share: 0.36), 330, "a large window keeps the full width")
        XCTAssertEqual(ListPaneWidth.limit(page: 0, most: 330, share: 0.36), 330)
        XCTAssertEqual(ListPaneWidth.limit(page: 420, most: 330, share: 0.36), 180)
    }

    /// The scroll bar for a mouse took 17 points that the columns had been given.
    func testAllColumnsFitInASmallWindow() async throws {
        let robot = try await MacRobot(size: NSSize(width: 900, height: 600), tracks: MacRobot.songs(120)) { $0.destination = .allTracks }
        defer { robot.close() }
        await robot.show()
        func room() -> (columns: CGFloat, clip: CGFloat) {
            (robot.table?.frame.width ?? 9_999, robot.table?.enclosingScrollView?.contentView.bounds.width ?? 0)
        }
        let fits = await eventually { room().columns <= room().clip + 1 }
        XCTAssertTrue(fits, "\(room())")
    }

    func testSegmentsAreNeverCutOff() async throws {
        struct Row: View {
            @State private var choice = 0
            var body: some View {
                HStack {
                    Picker("Order", selection: $choice) {
                        Text("Nach Wiedergaben").tag(0)
                        Text("Nach aktuellem Titel").tag(1)
                    }
                    .segmentsOrMenu()
                    Spacer(minLength: 0)
                }
            }
        }
        func segments(_ width: CGFloat) async -> [NSView] {
            let host = NSHostingView(rootView: Row().frame(width: width))
            host.frame = NSRect(x: 0, y: 0, width: width, height: 40)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(50))
            var found: [NSView] = [], queue: [NSView] = [host]
            while let view = queue.popLast() {
                if view is NSSegmentedControl { found.append(view) }
                queue += view.subviews
            }
            return found
        }
        let wide = await segments(600)
        XCTAssertEqual(wide.count, 1)
        for control in wide { XCTAssertGreaterThanOrEqual(control.frame.width + 1, control.intrinsicContentSize.width) }
        let narrow = await segments(150)
        XCTAssertEqual(narrow.count, 0, "too narrow for both words: a menu stands there")
    }

    /// Beside each other with room, below each other without, and every control exists once.
    func testTwoPartsShareARowOrStandBelowEachOther() async throws {
        struct Row: View {
            var body: some View {
                RowOrStack(spacing: 10, lineSpacing: 6) {
                    Color.red.frame(width: 100, height: 20)
                    Button("Save as Playlist") {}.frame(width: 120, height: 30)
                }
            }
        }
        func size(_ width: CGFloat) -> CGSize {
            let host = NSHostingView(rootView: Row().frame(width: width).fixedSize(horizontal: false, vertical: true))
            return host.fittingSize
        }
        XCTAssertEqual(size(400).height, 30, accuracy: 0.6)
        XCTAssertEqual(size(230).height, 30, accuracy: 0.6, "exactly enough room")
        XCTAssertEqual(size(180).height, 56, accuracy: 0.6)
    }

    func testOnlyPagesWithSongsSpeakOfSelectedOnes() async throws {
        let robot = try await MacRobot(tracks: MacRobot.songs(12)) { $0.destination = .allTracks }
        defer { robot.close() }
        await robot.show()
        robot.state.selectedTrackIDs = Set(robot.state.allTracks.prefix(3).map(\.id))
        let said = await eventually { robot.window.subtitle.contains("3") && robot.window.subtitle.contains("selected") }
        XCTAssertTrue(said, robot.window.subtitle)
        robot.state.destination = .home
        let gone = await eventually { !robot.window.subtitle.contains("selected") }
        XCTAssertTrue(gone, robot.window.subtitle)
    }
}
