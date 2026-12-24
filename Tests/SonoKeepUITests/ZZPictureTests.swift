import AppKit
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Temporary: small pictures of whole windows to look at.
@MainActor
final class ZZPictureTests: XCTestCase {
    private func send(_ robot: MacRobot, _ name: String) {
        guard let bitmap = robot.picture(), let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.3]) else {
            return print("zprobe: error: PIC \(name) none")
        }
        print("zprobe: error: PIC \(name) \(data.base64EncodedString())")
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
        await robot.settle(1)
        send(robot, "songs-small")
        state.setStudioRightPanel(.artworkInspector)
        state.toggleStudioColumnBrowser()
        robot.table?.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        await robot.settle(1)
        send(robot, "songs-small-panels")
        state.toggleStudioColumnBrowser()
        state.destination = .albums
        await robot.settle(1)
        send(robot, "albums-small-panel")
        state.setStudioRightPanel(.none)
        for (name, page) in [("eq", SidebarDestination.eqAndDSP), ("devices", .devices), ("insights", .insights(.overview)), ("queue", .playQueue), ("home", .home)] {
            state.destination = page
            await robot.settle(1.2)
            send(robot, "\(name)-small")
        }
    }
}
