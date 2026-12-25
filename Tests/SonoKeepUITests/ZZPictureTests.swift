import AppKit
import SwiftUI
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Small pictures of pages to look at (`zprobe: error: PIC name base64`), and with each one that nothing lies outside the window.
@MainActor
final class ZZPictureTests: XCTestCase {
    /// At most 1,000 points wide, so that all of them fit into the result.
    private func send(_ window: NSWindow, _ name: String) {
        guard let image = Self.onScreen(window) else { return print("zprobe: error: PIC \(name) none") }
        let scale = min(1, 1_000 / CGFloat(image.width))
        let width = Int(CGFloat(image.width) * scale), height = Int(CGFloat(image.height) * scale)
        guard let small = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        small.setFillColor(CGColor(gray: 1, alpha: 1))
        small.fill(CGRect(x: 0, y: 0, width: width, height: height))
        small.interpolationQuality = .high
        small.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let made = small.makeImage(),
              let data = NSBitmapImageRep(cgImage: made).representation(using: .jpeg, properties: [.compressionFactor: 0.3]) else { return }
        print("zprobe: error: PIC \(name) \(data.base64EncodedString())")
    }

    /// What the window server shows of the window.
    static func onScreen(_ window: NSWindow) -> CGImage? {
        typealias Grab = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let grab = unsafeBitCast(symbol, to: Grab.self)
        // Without the shadow (1): it is as wide as a page margin.
        return grab(.null, 1 << 3, UInt32(window.windowNumber), 1 | 1 << 4)?.takeRetainedValue()
    }

    private func send(_ robot: MacRobot, _ name: String) {
        send(robot.window, name)
        XCTAssertEqual(NarrowWindowTests.panesOutside(robot), [], name)
    }

    /// A view of its own, such as a sheet or the mini player.
    private func send<V: View>(_ view: V, _ state: AppState, _ size: NSSize, _ name: String) async {
        let host = NSHostingView(rootView: view.environmentObject(state).skThemedPresentation(appState: state))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        for _ in 0..<40 {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(20))
        }
        send(window, name)
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    private func library(_ size: NSSize) async throws -> MacRobot {
        let words = ["Symphony No. 9 in D Minor, Op. 125 “Choral”: IV. Finale. Presto – Allegro assai", "Night", "The Long and Winding Road to Nowhere (Remastered 2009)", "Echo"]
        let artists = ["Berliner Philharmoniker, Herbert von Karajan & Wiener Singverein", "Nina Simone", "Echo & the Bunnymen", "Björk"]
        let songs = MacRobot.songs(120).enumerated().map { index, song in
            var song = song
            song.title = words[index % words.count]
            song.artists = [artists[(index / 12) % artists.count]]
            song.album = index % 24 < 12 ? "The Complete Recordings on Deutsche Grammophon, Vol. \(index / 24 + 1)" : "Blue \(index / 12)"
            song.rating = (index % 6) * 20
            song.isLoved = index % 5 == 2
            song.year = 1_960 + index % 60
            song.genres = [["Classical", "Jazz & Blues", "Alternative and Independent Rock", "Electronic"][(index / 12) % 4]]
            if (index / 12) % 4 == 0 {
                song.composers = ["Ludwig van Beethoven"]
                song.work = "Symphony No. 9 in D Minor, Op. 125 “Choral”"
                song.movement = words[0]
                song.movementNumber = index % 12 + 1
                song.conductors = ["Herbert von Karajan"]
            }
            song.durationSeconds = Double(120 + index * 7)
            if index >= 100 { song.format = index < 112 ? .mp3 : .aiff }
            return song
        }
        let robot = try await MacRobot(size: size, tracks: songs) { state in
            state.hasStudioPassEntitlement = true
            state.destination = .allTracks
            state.currentTrack = state.allTracks.first
            state.playbackProgress.durationSeconds = 240
            state.playbackProgress.currentTimeSeconds = 80
        }
        await robot.show()
        return robot
    }

    private let small = NSSize(width: 900, height: 600)

    override func setUp() async throws {
        try await super.setUp()
        // The window asks the Studio Pass itself, so setting it in the state would not last.
        StudioPassManager.shared.setOwnedForTesting(true)
    }

    override func tearDown() async throws {
        StudioPassManager.shared.setOwnedForTesting(false)
        try await super.tearDown()
    }

    func testPagesOfListening() async throws {
        let robot = try await library(NSSize(width: 1_000, height: 700))
        defer { robot.close() }
        let state = robot.state
        state.queueManager.replaceQueue(state.allTracks.map(\.id), startAt: 3, tracksByID: state.tracksByID)
        state.syncQueueSnapshot()
        for (name, page) in [("home", SidebarDestination.home), ("queue-full", .playQueue), ("radio", .radio), ("equalizer", .eqAndDSP),
                             ("insights", .insights(.overview)), ("years", .yearsAndDecades), ("devices", .devices)] {
            state.destination = page
            await robot.settle(1.5)
            send(robot, name)
        }
    }

    func testPagesOfWork() async throws {
        let robot = try await library(NSSize(width: 1_000, height: 700))
        defer { robot.close() }
        robot.state.editLook { $0.scheme = .dark }
        for (name, page) in [("dark-workbench", SidebarDestination.tagWorkbench), ("dark-health", .libraryHealth),
                             ("dark-duplicates", .duplicateFinder), ("dark-inbox", .inbox)] {
            robot.state.destination = page
            await robot.settle(1.5)
            send(robot, name)
        }
    }

    func testAnEmptyLibrary() async throws {
        let robot = try await MacRobot(size: small, tracks: []) { $0.destination = .allTracks }
        defer { robot.close() }
        await robot.show()
        for (name, page) in [("empty-songs", SidebarDestination.allTracks), ("empty-home", .home), ("empty-artists", .artists)] {
            robot.state.destination = page
            await robot.settle(1.2)
            send(robot, name)
        }
    }

    func testBrowsePages() async throws {
        let robot = try await library(small)
        defer { robot.close() }
        // The marks of the current and of loved songs at the end of their titles.
        robot.state.playbackStatus = .paused
        robot.state.destination = .allTracks
        await robot.settle(1.2)
        send(robot, "songs-marks")
        for (name, page) in [("artists", SidebarDestination.artists), ("genres", .genres), ("classical", .classical)] {
            robot.state.destination = page
            await robot.settle(1.2)
            send(robot, name)
        }
        robot.state.setStudioRightPanel(.artworkInspector)
        for (name, page) in [("folders-panel", SidebarDestination.folders), ("import-panel", .importExport)] {
            robot.state.destination = page
            await robot.settle(1.2)
            // A page that opens together with the panel takes its narrow form when the panel has come to rest.
            let start = Date()
            let isIn = await eventually(within: 5) { NarrowWindowTests.panesOutside(robot).isEmpty && NarrowWindowTests.panelIsIn(robot) }
            XCTAssertTrue(isIn, "\(name): the right panel is not in")
            print("zprobe: error: \(name) fits after 1.2 s and \(Int(Date().timeIntervalSince(start) * 1_000)) ms")
            await robot.settle(0.2)
            send(robot, name)
        }
    }

    func testPlayers() async throws {
        let robot = try await library(small)
        defer { robot.close() }
        robot.state.destination = .theater
        await robot.settle(1.2)
        send(robot, "theater")
        robot.state.listeningBinding(\.miniPlayerStyle).wrappedValue = .compactDeck
        await send(FloatingPlayerView(openLibrary: {}), robot.state, NSSize(width: 320, height: 232), "mini-player")
    }

    func testGerman() async throws {
        try await OtherLanguage.show("de") {
            let robot = try await library(small)
            defer { robot.close() }
            let state = robot.state
            print("zprobe: error: German words: \(String(localized: "All Tracks")), title \(robot.window.title)")
            state.setStudioRightPanel(.artworkInspector)
            await robot.settle(1.2)
            send(robot, "german-songs-panel")
            state.setStudioRightPanel(.none)
            state.destination = .albums
            await robot.settle(1.2)
            send(robot, "german-albums")
            state.destination = .playQueue
            await robot.settle(1.2)
            send(robot, "german-queue")
            await send(PreferencesView(initialPane: .general), state, NSSize(width: 780, height: 540), "german-settings")
            await send(SmartPlaylistEditorSheet(existing: nil), state, NSSize(width: 780, height: 560), "german-smart-playlist")
        }
    }

    func testAllPanelsOpen() async throws {
        let robot = try await library(NSSize(width: 1_920, height: 1_080))
        defer { robot.close() }
        let state = robot.state
        state.setStudioRightPanel(.artworkInspector)
        if !state.studioFilters { state.toggleStudioColumnBrowser() }
        state.studioPresented = true
        await robot.settle(1.5)
        send(robot, "all-panels-1920")
        state.editLook { $0.scheme = .dark }
        robot.window.setContentSize(NSSize(width: 1_100, height: 700))
        await robot.settle(1.5)
        send(robot, "all-panels-dark-1100")
    }
}
