import AppKit
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Temporary: small pictures of whole windows to look at.
@MainActor
final class ZZPictureTests: XCTestCase {
    private func send(_ robot: MacRobot, _ name: String) {
        guard let bitmap = onScreen(robot.window) ?? robot.picture(), let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.3]) else {
            return print("zprobe: error: PIC \(name) none")
        }
        print("zprobe: error: PIC \(name) \(data.base64EncodedString())")
    }

    /// What the window server shows of the window.
    private func onScreen(_ window: NSWindow) -> NSBitmapImageRep? {
        typealias Grab = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let grab = unsafeBitCast(symbol, to: Grab.self)
        return grab(.null, 1 << 3, UInt32(window.windowNumber), 1 << 4).map { NSBitmapImageRep(cgImage: $0.takeRetainedValue()) }
    }

    private func columns(_ robot: MacRobot, _ name: String) {
        var views = [robot.window.contentView].compactMap { $0 }, found: [String] = []
        while let view = views.popLast() {
            if view is NSSplitView || view is NSScrollView {
                let frame = view.convert(view.bounds, to: nil)
                found.append("\(type(of: view).description().suffix(24)) \(Int(frame.minX))–\(Int(frame.maxX))")
            }
            views += view.subviews
        }
        print("zprobe: error: columns \(name): window \(robot.window.frame.size) \(found.joined(separator: ", "))")
    }

    func testSmallWindow() async throws {
        let words = ["Symphony No. 9 in D Minor, Op. 125 “Choral”: IV. Finale. Presto – Allegro assai", "Night", "The Long and Winding Road to Nowhere (Remastered 2009)", "Echo"]
        let songs = MacRobot.songs(120).enumerated().map { index, song in
            var song = song
            song.title = words[index % words.count] + " \(index)"
            song.album = index % 24 < 12 ? "Berliner Philharmoniker: The Complete Recordings on Deutsche Grammophon" : "Blue \(index / 12)"
            song.rating = (index % 6) * 20
            song.year = 1_960 + index % 60
            song.genres = ["Classical"]
            song.composers = index % 3 == 0 ? ["Ludwig van Beethoven"] : []
            song.durationSeconds = Double(120 + index * 7)
            return song
        }
        let robot = try await MacRobot(size: NSSize(width: 900, height: 600), tracks: songs) { state in
            state.hasStudioPassEntitlement = true
            state.destination = .allTracks
            state.currentTrack = state.allTracks.first
            state.playbackProgress.durationSeconds = 240
            state.playbackProgress.currentTimeSeconds = 80
        }
        defer { robot.close() }
        let state = robot.state
        await robot.show()
        await robot.settle(1)
        send(robot, "songs-small")
        columns(robot, "songs-small")
        state.isScanning = true
        state.editWorkspace { $0.pinnedToolbarCommands = [.openEqualizer, .goToInbox] }
        await robot.settle(1)
        send(robot, "toolbar-full")
        state.isScanning = false
        state.editWorkspace { $0.pinnedToolbarCommands = [] }
        state.setStudioRightPanel(.artworkInspector)
        state.toggleStudioColumnBrowser()
        robot.table?.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        await robot.settle(1)
        send(robot, "songs-small-panels")
        columns(robot, "songs-small-panels")
        state.toggleStudioColumnBrowser()
        state.destination = .albums
        await robot.settle(1)
        send(robot, "albums-small-panel")
        columns(robot, "albums-small-panel")
        state.setStudioRightPanel(.none)
        for (name, page) in [("eq", SidebarDestination.eqAndDSP), ("devices", .devices), ("insights", .insights(.overview)), ("queue", .playQueue), ("home", .home)] {
            state.destination = page
            await robot.settle(1.2)
            send(robot, "\(name)-small")
            columns(robot, "\(name)-small")
        }
    }
}
