import Darwin
import Foundation
import os

/// When a running scan shows its next songs. Every time the lists and all open pages are made anew on the main thread, which
/// takes longer the more songs there are. The pause until the next time grows with it, so that scrolling and typing stay smooth.
final class ScanPace: Sendable {
    static let longestPause: TimeInterval = 4
    /// For each second the main thread worked, this many are left to the person at the Mac.
    static let pausePerSecondOfWork = 8.0

    private struct Showing {
        var isUnderway = false
        var lastWork: TimeInterval = 0
    }
    private let showing = OSAllocatedUnfairLock(initialState: Showing())

    /// Whether songs may be shown `seconds` after the last ones. `shortest` is the pause in a small library, 0 is none at all.
    func isDue(after seconds: TimeInterval, shortest: TimeInterval) -> Bool {
        guard shortest > 0 else { return true }
        let showing = showing.withLock { $0 }
        // The lists of a very large library may need longer. Beginning again before they are there would never show them.
        if showing.isUnderway { return seconds >= Self.longestPause * 3 }
        return seconds >= max(shortest, min(Self.longestPause, showing.lastWork * Self.pausePerSecondOfWork))
    }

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
        showing.withLock { $0 = Showing(isUnderway: false, lastWork: work) }
    }

    private static func workOfThisThread() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000_000
    }
}
