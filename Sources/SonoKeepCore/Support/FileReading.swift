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

    public static func run<T: Sendable>(_ work: @Sendable () throws -> T) async rethrows -> T {
        try await Reader().run(work)
    }

    /// One for each read, so that no read waits for another one.
    private actor Reader {
        nonisolated var unownedExecutor: UnownedSerialExecutor { Threads.shared.asUnownedSerialExecutor() }

        func run<T: Sendable>(_ work: @Sendable () throws -> T) rethrows -> T { try work() }
    }

    private final class Threads: SerialExecutor {
        static let shared = Threads()
        private let queue: OperationQueue

        private init() {
            queue = OperationQueue()
            queue.name = "audio.sonokeep.file-reading"
            queue.maxConcurrentOperationCount = FileReading.threadCount
        }

        func enqueue(_ job: consuming ExecutorJob) {
            let job = UnownedJob(job)
            let priority = job.priority.rawValue
            let operation = BlockOperation { job.runSynchronously(on: self.asUnownedSerialExecutor()) }
            operation.qualityOfService = priority >= TaskPriority.userInitiated.rawValue ? .userInitiated
                : priority > TaskPriority.utility.rawValue ? .default
                : priority > TaskPriority.background.rawValue ? .utility : .background
            queue.addOperation(operation)
        }

        func asUnownedSerialExecutor() -> UnownedSerialExecutor { UnownedSerialExecutor(ordinary: self) }
    }
}
