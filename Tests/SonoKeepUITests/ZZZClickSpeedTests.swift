import AppKit
import Darwin
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Asks the main thread for an answer every few milliseconds and remembers the longest wait.
private final class StallWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var longest = 0.0, total = 0.0, running = true
    private var long: [Int] = []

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
                    if waited > 0.05 { long.append(Int(waited * 1_000)) }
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

    /// Every wait above 50 milliseconds since the last call, in order: a page that is built in parts makes one for each.
    func takeLong() -> [Int] {
        lock.withLock {
            defer { long = [] }
            return long
        }
    }

    func stop() { lock.withLock { running = false } }
}

@_silgen_name("swift_demangle")
private func swiftDemangle(_ name: UnsafePointer<CChar>?, _ length: UInt, _ buffer: UnsafeMutablePointer<CChar>?,
                           _ size: UnsafeMutablePointer<UInt>?, _ flags: UInt32) -> UnsafeMutablePointer<CChar>?

/// Looks every 2 milliseconds what the main thread is doing, without stopping it: it follows the chain of stack frames,
/// which always lies in the memory of that thread's stack. A frame can be read while it changes, so single counts mean nothing.
private final class MainThreadSampler: @unchecked Sendable {
    private static let depth = 160
    private let lock = NSLock()
    private var stacks: [[UInt]] = []
    private var running = true
    private let thread: mach_port_t
    private let low: UInt, high: UInt
    private var names: [UInt: (function: String, image: String)] = [:]

    @MainActor init() {
        let main = pthread_self()
        thread = pthread_mach_thread_np(main)
        high = UInt(bitPattern: pthread_get_stackaddr_np(main))
        low = high - UInt(pthread_get_stacksize_np(main))
        #if arch(arm64)
        Thread.detachNewThread { [self] in
            // x0 to x28, then the frame pointer (29), the return address (30), the stack pointer (31) and the program counter (32).
            let state = UnsafeMutablePointer<natural_t>.allocate(capacity: 68)
            defer { state.deallocate() }
            while lock.withLock({ running }) {
                var count = mach_msg_type_number_t(68)
                if thread_get_state(thread, thread_state_flavor_t(6), state, &count) == KERN_SUCCESS {
                    let registers = UnsafeRawPointer(state)
                    let stack = follow(registers.load(fromByteOffset: 29 * 8, as: UInt.self),
                                       from: registers.load(fromByteOffset: 32 * 8, as: UInt.self))
                    lock.withLock { stacks.append(stack) }
                }
                usleep(2_000)
            }
        }
        #endif
    }

    private func follow(_ start: UInt, from counter: UInt) -> [UInt] {
        let addressBits: UInt = 0x0000_7FFF_FFFF_FFFF
        var stack = [counter & addressBits]
        var frame = start & addressBits
        while stack.count < Self.depth, frame >= low, frame + 16 <= high, frame % 8 == 0, let place = UnsafeRawPointer(bitPattern: frame) {
            let next = place.load(as: UInt.self) & addressBits
            let back = place.load(fromByteOffset: 8, as: UInt.self) & addressBits
            if back < 4_096 { break }
            stack.append(back - 1)
            guard next > frame else { break }
            frame = next
        }
        return stack
    }

    private func name(_ address: UInt) -> (function: String, image: String) {
        if let known = names[address] { return known }
        var info = Dl_info()
        var found = (function: "?", image: "?")
        if dladdr(UnsafeRawPointer(bitPattern: address), &info) != 0 {
            if let file = info.dli_fname { found.image = URL(fileURLWithPath: String(cString: file)).lastPathComponent }
            if let symbol = info.dli_sname {
                found.function = String(cString: symbol)
                if let plain = swiftDemangle(symbol, UInt(strlen(symbol)), nil, nil, 0) {
                    found.function = String(cString: plain)
                    free(plain)
                }
            }
        }
        names[address] = found
        return found
    }

    func clear() { lock.withLock { stacks.removeAll() } }

    /// The app's own functions with the milliseconds spent in them and in what they call, then the libraries that did the work.
    func summary() -> String {
        let taken = lock.withLock {
            defer { stacks.removeAll() }
            return stacks
        }
        var functions: [String: Int] = [:], libraries: [String: Int] = [:]
        for stack in taken {
            let leaf = name(stack[0])
            if leaf.function.hasPrefix("mach_msg") || leaf.function.contains("workq") { continue }
            libraries[leaf.image, default: 0] += 2
            var seen = Set<String>()
            for address in stack {
                let (function, image) = name(address)
                guard image.hasPrefix("SonoKeep"), !Self.isNoise(function) else { continue }
                let short = String(function.replacingOccurrences(of: "SonoKeepUI.", with: "").replacingOccurrences(of: "SonoKeepCore.", with: "").prefix(80))
                if seen.insert(short).inserted { functions[short, default: 0] += 2 }
            }
        }
        let top = functions.filter { $0.value > 8 }.sorted { $0.value > $1.value }.prefix(12).map { "\($0.value) \($0.key)" }
        let where_ = libraries.sorted { $0.value > $1.value }.prefix(5).map { "\($0.key) \($0.value)" }
        return top.joined(separator: " | ") + " || " + where_.joined(separator: ", ")
    }

    private static func isNoise(_ function: String) -> Bool {
        ["MacRobot", "ClickSpeedTests", "MainThreadSampler", "StallWatch", "thunk", "partial apply", "protocol witness", "closure #"].contains { function.contains($0) }
    }

    func stop() { lock.withLock { running = false } }
}

/// How long the window stands still after a click, with 50,000 songs.
@MainActor
final class ZZZClickSpeedTests: XCTestCase {
    /// An unoptimised build on a shared machine: the finished app needs a fraction of this. In 57 checks on GitHub's
    /// Macs every click stayed below its number, except on pages repaired since. A page took a third of it most of the time.
    /// The inspector shows what all 50,000 selected songs have in common.
    private func limit(_ click: String) -> Double {
        switch click {
        case "select one", "select all", "select none", "panel off", "palette off", "scroll", "next song": timeLimit(175)
        case "sort artist", "sort title", "search", "search off", "palette", "customize off", "new tab", "love": timeLimit(200)
        case "inspector": timeLimit(500)
        default: timeLimit(300)
        }
    }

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
            let sampler = MainThreadSampler()
            defer { sampler.stop() }
            _ = watch.take()
            await robot.settle(0.6)
            var lines: [String] = ["idle \(watch.take())"]
            var slow: [(name: String, longest: Int, work: String)] = []
            func measure(_ name: String, _ seconds: Double = 1, _ action: () -> Void) async {
                _ = watch.take()
                _ = watch.takeLong()
                sampler.clear()
                action()
                await robot.settle(seconds)
                let (longest, total) = watch.take()
                lines.append("\(name) \(longest)/\(total)")
                let waits = watch.takeLong().map(String.init).joined(separator: "+")
                slow.append((name, longest, longest >= 100 ? "[\(waits)] " + sampler.summary() : ""))
            }
            let pages: [(String, SidebarDestination)] = [
                ("albums", .albums), ("artists", .artists), ("genres", .genres), ("folders", .folders), ("classical", .classical),
                ("years", .yearsAndDecades), ("formats", .hiResAndFormats), ("home", .home), ("recent", .recentlyAdded), ("queue", .playQueue),
                ("eq", .eqAndDSP), ("insights", .insights(.overview)), ("radio", .radio), ("devices", .devices), ("health", .libraryHealth),
                ("duplicates", .duplicateFinder), ("workbench", .tagWorkbench), ("genre cleanup", .genreCleanup), ("inbox", .inbox), ("songs", .allTracks),
            ]
            // The first visit in a process also pays for what the system looks up once for every new kind of view, most of all in
            // a debug build. The second visit is what the page itself costs.
            for (name, page) in pages { await measure("first \(name)", 0.8) { state.destination = page } }
            for (name, page) in pages { await measure(name) { state.destination = page } }
            // Other work on the shared machine can hold up one page by chance. A page that is really slow is slow again.
            for (name, page) in pages {
                guard let place = slow.firstIndex(where: { $0.name == name }), Double(slow[place].longest) >= limit(name) else { continue }
                state.destination = page == .home ? .albums : .home
                await robot.settle(1)
                await measure("\(name) again") { state.destination = page }
                guard let again = slow.popLast() else { continue }
                if again.longest < slow[place].longest { slow[place] = (name, again.longest, again.work) }
            }
            // The same second look as for the pages. `back` puts the window into the state before the click.
            func measureTwice(_ name: String, back: () -> Void, _ action: () -> Void) async {
                await measure(name, 1, action)
                guard let first = slow.last, Double(first.longest) >= limit(name) else { return }
                back()
                await robot.settle(1)
                await measure("\(name) again", 1, action)
                guard let again = slow.popLast() else { return }
                if again.longest < first.longest { slow[slow.count - 1] = (name, again.longest, again.work) }
            }
            // The second look at a page may have ended somewhere else. What follows is about the song list.
            state.destination = .allTracks
            await robot.settle(1)
            await measure("sort artist") { state.sortSpec = TrackSortSpec(field: "artist", ascending: true) }
            await measure("sort title") { state.sortSpec = TrackSortSpec(field: "title", ascending: true) }
            await measure("search") { state.searchQuery = "track 0012" }
            await measure("search off") { state.searchQuery = "" }
            await measure("select one") { robot.table?.selectRowIndexes([5], byExtendingSelection: false) }
            await measureTwice("select all", back: { robot.table?.selectRowIndexes([5], byExtendingSelection: false) }) { robot.table?.selectAll(nil) }
            await measureTwice("inspector", back: { state.setStudioRightPanel(.none) }) { state.setStudioRightPanel(.artworkInspector) }
            await measureTwice("queue panel", back: { state.setStudioRightPanel(.artworkInspector) }) { state.setStudioRightPanel(.queue) }
            await measure("select none") { robot.table?.deselectAll(nil) }
            await measure("panel off") { state.setStudioRightPanel(.none) }
            await measureTwice("column browser", back: { state.toggleStudioColumnBrowser() }) { state.toggleStudioColumnBrowser() }
            await measureTwice("column browser off", back: { state.toggleStudioColumnBrowser() }) { state.toggleStudioColumnBrowser() }
            let lookBefore = state.preferences.studioAppearance
            await measureTwice("dark look", back: { state.preferences.studioAppearance = lookBefore }) {
                state.preferences.studioAppearance = StudioAppearancePreferences(skin: .graphite, scheme: .dark)
            }
            await measure("large text") { state.setTextSize(.large) }
            await measureTwice("palette", back: { state.isCommandPalettePresented = false }) { state.isCommandPalettePresented = true }
            await measure("palette off") { state.isCommandPalettePresented = false }
            await measureTwice("customize", back: { state.studioPresented = false }) { state.studioPresented = true }
            await measure("customize off") { state.studioPresented = false }
            await measure("new tab") { state.openNewTab() }
            await measure("scroll") { robot.table?.scrollRowToVisible(count / 2) }
            // Above 10,000 songs they are read into memory only when needed; on a slow machine that is not done yet.
            await state.ensureAllTracksHydratedIfNeeded()
            let isRead = await eventually(within: 30) { state.allTracks.count == count }
            guard isRead else { return XCTFail("only \(state.allTracks.count) of \(count) songs in memory") }
            let rated = state.allTracks[30].id
            await measure("rate") { Task { await state.setTrackRating(trackID: rated, rating: 80) } }
            await measure("love") { Task { await state.setTracksLoved(trackIDs: [rated], isLoved: true) } }
            state.queueManager.replaceQueue(state.allTracks.map(\.id), startAt: 20, tracksByID: state.tracksByID)
            await measure("whole library queued") { state.syncQueueSnapshot() }
            await measureTwice("queue page, full", back: { state.destination = .allTracks }) { state.destination = .playQueue }
            await measureTwice("songs after it", back: { state.destination = .playQueue }) { state.destination = .allTracks }
            await measure("next song") { state.currentTrack = state.allTracks[21] }
            // The eight longest, with what the main thread did in the second after the click.
            for entry in slow.sorted(by: { $0.longest > $1.longest }).filter { !$0.name.hasPrefix("first") }.prefix(8) where !entry.work.isEmpty {
                say("work \(entry.name) \(entry.longest): \(entry.work)")
            }
            for start in stride(from: 0, to: lines.count, by: 10) {
                say("speed \(count) \(start): " + lines[start..<min(start + 10, lines.count)].joined(separator: ", "))
            }
            for entry in slow where !entry.name.hasPrefix("first") {
                XCTAssertLessThan(Double(entry.longest), limit(entry.name), "\(entry.name) makes the window stand still: \(entry.work)")
            }
        }
    }
}
