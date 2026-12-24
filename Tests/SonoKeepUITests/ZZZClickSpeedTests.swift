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
final class ZZZClickSpeedTests: XCTestCase {
    private func say(_ text: String) { print("zprobe: error: \(text)") }

    func testStandstillAfterClicks() async throws {
        for count in [50_000] {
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
            let rated = state.allTracks[30].id
            await measure("rate") { Task { await state.setTrackRating(trackID: rated, rating: 80) } }
            await measure("love") { Task { await state.setTracksLoved(trackIDs: [rated], isLoved: true) } }
            state.queueManager.replaceQueue(state.allTracks.map(\.id), startAt: 20, tracksByID: state.tracksByID)
            await measure("whole library queued") { state.syncQueueSnapshot() }
            await measure("queue page, full") { state.destination = .playQueue }
            await measure("songs after it") { state.destination = .allTracks }
            await measure("next song") { state.currentTrack = state.allTracks[21] }
            for start in stride(from: 0, to: lines.count, by: 10) {
                say("speed \(count) \(start): " + lines[start..<min(start + 10, lines.count)].joined(separator: ", "))
            }
        }
    }

    /// What the main thread did during an action: the app's own functions with the number of samples of 1 ms.
    private func startSampling() -> (Process, URL)? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("sample-\(UUID().uuidString).txt")
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        tool.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "8", "2", "-mayDie", "-file", file.path]
        tool.standardOutput = FileHandle.nullDevice
        tool.standardError = FileHandle.nullDevice
        do { try tool.run() } catch { return nil }
        return (tool, file)
    }

    private func summary(of file: URL) -> String {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return "no file" }
        var most: [String: Int] = [:], isMain = false, lines = 0
        for line in text.split(separator: "\n") {
            lines += 1
            if line.contains("Thread_") { isMain = line.contains("main-thread") || line.contains("com.apple.main") }
            guard isMain, line.contains("(in SonoKeepPackageTests)") else { continue }
            let parts = line.trimmingCharacters(in: CharacterSet(charactersIn: " +!:|")).split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let count = Int(parts[0]) else { continue }
            let function = String(parts[1].components(separatedBy: "  (in ")[0].prefix(110))
            if function.contains("thunk for") || function.contains("MacRobot") || function.contains("ClickSpeedTests") { continue }
            most[function] = max(most[function] ?? 0, count)
        }
        let top = most.sorted { $0.value > $1.value }.prefix(30).map { "\($0.value) \($0.key)" }
        return "\(lines) lines, " + top.joined(separator: " | ")
    }

    private func profile(_ name: String, _ robot: MacRobot, _ action: @MainActor () -> Void) async {
        print("zprobe: error: profile \(name) starts")
        guard let (tool, file) = startSampling() else { say("profile \(name): no tool"); return }
        await robot.settle(3.5)
        action()
        await robot.settle(4)
        var turns = 0
        while tool.isRunning, turns < 100 {
            turns += 1
            await robot.settle(0.1)
        }
        say("profile \(name): \(summary(of: file))")
    }

    private func open(_ count: Int) async throws -> MacRobot {
        let robot = try await MacRobot(tracks: MacRobot.songs(count)) { $0.destination = .allTracks }
        robot.state.hasStudioPassEntitlement = true
        await robot.settle(3)
        return robot
    }

    func testZWhatTakesTheTimeInPages() async throws {
        let robot = try await open(9_000)
        let state = robot.state
        await profile("9000 equalizer", robot) { state.destination = .eqAndDSP }
        robot.close()
    }

    func testZWhatTakesTheTimeInLooks() async throws {
        let robot = try await open(9_000)
        let state = robot.state
        await profile("dark look", robot) { state.preferences.studioAppearance = StudioAppearancePreferences(skin: .graphite, scheme: .dark) }
        await profile("palette", robot) { state.isCommandPalettePresented = true }
        state.isCommandPalettePresented = false
        await robot.settle(0.5)
        await profile("customize", robot) { state.studioPresented = true }
        robot.close()
    }

    func testZWhatTakesTheTimeWithManySongs() async throws {
        let robot = try await open(50_000)
        let state = robot.state
        await profile("50000 formats", robot) { state.destination = .hiResAndFormats }
        await profile("50000 classical", robot) { state.destination = .classical }
        state.destination = .allTracks
        await robot.settle(1)
        robot.table?.selectAll(nil)
        await robot.settle(1)
        await profile("50000 inspector", robot) { state.setStudioRightPanel(.artworkInspector) }
        robot.close()
    }
}
