import Foundation

/// Reads files on threads of its own. Opening a song on a network drive that does not answer, or on a disk that starts up,
/// waits for many seconds. Swift has only one thread per core for everything the app awaits, so three such songs on a small Mac
/// held up the library, the pages and every other song too.
///
/// The work stays part of the task that calls it: `Task.isCancelled` and `Task.checkCancellation()` answer in it as before,
/// and its priority goes with it. Only the thread is another one.
public enum FileReading {
    /// So many reads can wait at once. What comes after them waits for its turn without keeping a thread.
    static let threadCount = 32

    /// - Parameter toPlay: Opens the song that somebody wants to hear now. It does not stand in line behind lyrics, covers and
    ///   waveforms on a drive that does not answer.
    public static func run<T: Sendable>(toPlay: Bool = false, _ work: @Sendable () throws -> T) async rethrows -> T {
        try await Reader(threads: toPlay ? .toPlay : .shared).run(work)
    }

    /// One for each read, so that no read waits for another one.
    private actor Reader {
        private let threads: Threads
        init(threads: Threads) { self.threads = threads }
        nonisolated var unownedExecutor: UnownedSerialExecutor { threads.asUnownedSerialExecutor() }

        func run<T: Sendable>(_ work: @Sendable () throws -> T) rethrows -> T { try work() }
    }

    private final class Threads: SerialExecutor, @unchecked Sendable {
        static let shared = Threads(count: FileReading.threadCount)
        /// One for each click, so there are only many when somebody clicks through songs that do not open.
        static let toPlay = Threads(count: 128)
        private let count: Int
        private let lock = NSLock()
        private var runningCount = 0
        private var waiting: [UnownedJob] = []

        private init(count: Int) { self.count = count }

        func enqueue(_ job: consuming ExecutorJob) {
            let job = UnownedJob(job)
            let startsNow = lock.withLock {
                guard runningCount < count else {
                    waiting.append(job)
                    return false
                }
                runningCount += 1
                return true
            }
            if startsNow { start(job) }
        }

        /// The system gives a new queue a thread at once, however many others wait at a drive.
        private func start(_ job: UnownedJob) {
            let priority = job.priority.rawValue
            let qos: DispatchQoS = priority >= TaskPriority.userInitiated.rawValue ? .userInitiated
                : priority > TaskPriority.utility.rawValue ? .default
                : priority > TaskPriority.background.rawValue ? .utility : .background
            let queue = DispatchQueue(label: "audio.sonokeep.file-reading", qos: qos, autoreleaseFrequency: .workItem)
            queue.async {
                job.runSynchronously(on: self.asUnownedSerialExecutor())
                let next: UnownedJob? = self.lock.withLock {
                    guard self.waiting.isEmpty else { return self.waiting.removeFirst() }
                    self.runningCount -= 1
                    return nil
                }
                if let next { self.start(next) }
            }
        }

        func asUnownedSerialExecutor() -> UnownedSerialExecutor { UnownedSerialExecutor(ordinary: self) }
    }
}
