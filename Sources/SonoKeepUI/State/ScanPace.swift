import Darwin
import Foundation
import os

/// When a running scan shows its next songs. Every time the lists and all open pages are made anew on the main thread, which
/// takes longer the more songs there are. The pause until the next time grows with it, so that scrolling and typing stay smooth.
final class ScanPace: Sendable {
    static let longestPause: TimeInterval = 4
    /// For each second the main thread worked, this many are left to the person at the Mac.
    static let pausePerSecondOfWork = 8.0
    /// After a click on a page, an album or a song the window belongs to that click for this long.
    static let restAfterClick: TimeInterval = 1
    /// However often somebody clicks, songs that are due wait no longer than this. Saving them never waits.
    static let longestRest: TimeInterval = 3

    private struct Showing {
        var isUnderway = false
        var lastWork: TimeInterval = 0
        var lastClick: TimeInterval?
        /// Lists a click asked for that are not there yet. New songs would end the work on them, and it would begin again.
        var listsAskedFor = 0

        func belongsToClick(at now: TimeInterval) -> Bool {
            if listsAskedFor > 0 { return true }
            guard let lastClick else { return false }
            return now - lastClick < ScanPace.restAfterClick
        }
    }
    private let showing = OSAllocatedUnfairLock(initialState: Showing())

    /// Whether songs may be shown `seconds` after the last ones. `shortest` is the pause in a small library, 0 is none at all.
    func isDue(after seconds: TimeInterval, shortest: TimeInterval, now: TimeInterval = ScanPace.now()) -> Bool {
        guard shortest > 0 else { return true }
        let last = showing.withLock { $0 }
        // The lists of a very large library may need longer. Beginning again before they are there would never show them.
        if last.isUnderway { return seconds >= Self.longestPause * 3 }
        let pause = max(shortest, min(Self.longestPause, last.lastWork * Self.pausePerSecondOfWork))
        guard seconds >= pause else { return false }
        return seconds >= pause + Self.longestRest || !last.belongsToClick(at: now)
    }

    /// Somebody clicked. `list` is being made for that click. The window rests once more when it is there, because it is drawn then.
    func clicked(waitingFor list: Task<Void, Never>? = nil) {
        guard let list else { return noteClick(at: Self.now()) }
        noteClick(at: Self.now(), asksForList: true)
        Task {
            await list.value
            listIsThere(at: Self.now())
        }
    }

    func noteClick(at now: TimeInterval, asksForList: Bool = false) {
        showing.withLock {
            $0.lastClick = now
            if asksForList { $0.listsAskedFor += 1 }
        }
    }

    func listIsThere(at now: TimeInterval) {
        showing.withLock {
            $0.lastClick = now
            $0.listsAskedFor -= 1
        }
    }

    static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Runs `change`, which shows new songs, and measures the work of the main thread until every window has drawn them.
    @MainActor func show(in state: AppState, _ change: () -> Void) {
        showing.withLock { $0.isUnderway = true }
        let before = Self.workOfThisThread()
        change()
        Task { @MainActor [weak state] in
            await state?.finishMakingLists()
            // The pages are drawn right after the lists are there.
            try? await Task.sleep(for: .milliseconds(50))
            finished(work: Self.workOfThisThread() - before)
        }
    }

    func finished(work: TimeInterval) {
        showing.withLock {
            $0.isUnderway = false
            $0.lastWork = work
        }
    }

    private static func workOfThisThread() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000_000
    }
}
