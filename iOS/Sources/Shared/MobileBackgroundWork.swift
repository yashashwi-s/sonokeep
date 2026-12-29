import SonoKeepCore
import UIKit

/// iOS stops an app that keeps the processor busy in the background, and the music stops with it.
/// Long jobs wait here between two songs until the app is on screen again.
@MainActor
enum MobileBackgroundWork {
    /// Tests replace this.
    static var isInBackground: () -> Bool = { UIApplication.shared.applicationState == .background }

    static func waitUntilForeground() async {
        guard isInBackground() else { return }
        for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification).map({ _ in () }) {
            return
        }
    }
}

/// Asks iOS for the time to finish something that was started on screen. Without it the app is
/// suspended seconds after it is left, in the middle of a file or a database change.
@MainActor
final class MobileBackgroundTime {
    /// The library in use. A change to it that is being written ends before the app sleeps.
    static weak var library: LibraryDatabase?

    private var task = UIBackgroundTaskIdentifier.invalid
    /// iOS took the time back. What is not finished has to wait for the next visit.
    private(set) var isOver = false

    init(_ name: String, whenOver: @escaping @MainActor () -> Void = {}) {
        task = UIApplication.shared.beginBackgroundTask(withName: name) {
            // UIKit calls this on the main thread and stops the app if the task is not ended before it returns.
            MainActor.assumeIsolated {
                self.isOver = true
                whenOver()
                Self.library?.finishRunningChange(within: 2)
                self.end()
            }
        }
    }

    func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}
