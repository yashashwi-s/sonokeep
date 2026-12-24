import AppKit
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Asks the main thread for an answer every few milliseconds and remembers the longest wait.
private final class StallWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var longest = 0.0, total = 0.0, running = true

    init() {
        Thread.detachNewThread { [self] in
            while lock.withLock({ running }) {
                let asked = CFAbsoluteTimeGetCurrent()
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                answered.wait()
                let waited = CFAbsoluteTimeGetCurrent() - asked
                lock.withLock {
                    longest = max(longest, waited)
                    if waited > 0.016 { total += waited }
                }
                usleep(2_000)
            }
        }
    }

    /// Longest wait and the sum of all waits above one frame, in milliseconds, since the last call.
    func take() -> (Int, Int) {
        lock.withLock {
            defer { longest = 0; total = 0 }
            return (Int(longest * 1_000), Int(total * 1_000))
        }
    }

    func stop() { lock.withLock { running = false } }
}

/// How long the window stands still after a click, with 50,000 songs.
@MainActor
final class ClickSpeedTests: XCTestCase {
    private func say(_ text: String) { print("zprobe: error: \(text)") }

    func testStandstillAfterClicks() async throws {
        for count in [9_000, 50_000] {
            let robot = try await MacRobot(tracks: MacRobot.songs(count)) { $0.destination = .allTracks }
            defer { robot.close() }
            let state = robot.state
            state.hasStudioPassEntitlement = true
            await robot.settle(3)
            let watch = StallWatch()
            defer { watch.stop() }
            _ = watch.take()
            await robot.settle(0.6)
            var lines: [String] = ["idle \(watch.take())"]
            func measure(_ name: String, _ seconds: Double = 1, _ action: () -> Void) async {
                _ = watch.take()
                action()
                await robot.settle(seconds)
                let (longest, total) = watch.take()
                lines.append("\(name) \(longest)/\(total)")
            }
            let pages: [(String, SidebarDestination)] = [
                ("albums", .albums), ("artists", .artists), ("genres", .genres), ("folders", .folders), ("classical", .classical),
                ("years", .yearsAndDecades), ("formats", .hiResAndFormats), ("home", .home), ("recent", .recentlyAdded), ("queue", .playQueue),
                ("eq", .eqAndDSP), ("insights", .insights(.overview)), ("radio", .radio), ("devices", .devices), ("health", .libraryHealth),
                ("duplicates", .duplicateFinder), ("workbench", .tagWorkbench), ("genre cleanup", .genreCleanup), ("inbox", .inbox), ("songs", .allTracks),
            ]
            for (name, page) in pages { await measure(name) { state.destination = page } }
            for (name, page) in pages.prefix(5) { await measure("again \(name)") { state.destination = page } }
            await measure("songs again") { state.destination = .allTracks }
            await measure("sort artist") { state.sortSpec = TrackSortSpec(field: "artist", ascending: true) }
            await measure("sort title") { state.sortSpec = TrackSortSpec(field: "title", ascending: true) }
            await measure("search") { state.searchQuery = "track 0012" }
            await measure("search off") { state.searchQuery = "" }
            await measure("select one") { robot.table?.selectRowIndexes([5], byExtendingSelection: false) }
            await measure("select all") { robot.table?.selectAll(nil) }
            await measure("inspector") { state.setStudioRightPanel(.artworkInspector) }
            await measure("queue panel") { state.setStudioRightPanel(.queue) }
            await measure("select none") { robot.table?.deselectAll(nil) }
            await measure("panel off") { state.setStudioRightPanel(.none) }
            await measure("column browser") { state.toggleStudioColumnBrowser() }
            await measure("column browser off") { state.toggleStudioColumnBrowser() }
            await measure("dark look") { state.preferences.studioAppearance = StudioAppearancePreferences(skin: .graphite, scheme: .dark) }
            await measure("large text") { state.setTextSize(.large) }
            await measure("palette") { state.isCommandPalettePresented = true }
            await measure("palette off") { state.isCommandPalettePresented = false }
            await measure("customize") { state.studioPresented = true }
            await measure("customize off") { state.studioPresented = false }
            await measure("new tab") { state.openNewTab() }
            await measure("scroll") { robot.table?.scrollRowToVisible(count / 2) }
            for start in stride(from: 0, to: lines.count, by: 10) {
                say("speed \(count) \(start): " + lines[start..<min(start + 10, lines.count)].joined(separator: ", "))
            }
        }
    }
}
