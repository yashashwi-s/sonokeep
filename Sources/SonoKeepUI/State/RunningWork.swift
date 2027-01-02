import Foundation
import os
import SonoKeepCore

/// How far one long piece of work has come. The work counts from any thread and nothing is sent anywhere:
/// the strip that shows it reads the numbers a few times a second.
final class WorkCounter: Sendable, Identifiable {
    struct Count: Sendable, Equatable {
        var done: Int = 0
        /// Nil while nobody knows yet how much there is.
        var total: Int?
        var stopRequested: Bool = false
    }

    let id = UUID()
    private let state: OSAllocatedUnfairLock<Count>

    init(total: Int? = nil) {
        state = OSAllocatedUnfairLock(initialState: Count(done: 0, total: total))
    }

    var count: Count { state.withLock { $0 } }
    var stopRequested: Bool { state.withLock { $0.stopRequested } }

    func set(done: Int, total: Int? = nil) {
        state.withLock { count in
            count.done = done
            if let total { count.total = total }
        }
    }

    func requestStop() {
        state.withLock { $0.stopRequested = true }
    }

    /// For work that puts everything back when an error ends it.
    func throwIfStopped() throws {
        if stopRequested { throw CancellationError() }
    }

    /// `throwIfStopped` and `set` in one, for the start of each file.
    func startItem(_ index: Int) throws {
        try throwIfStopped()
        set(done: index)
    }

    /// The same for work that only learns on the way how much there is.
    func count(_ done: Int, of total: Int) throws {
        try throwIfStopped()
        set(done: done, total: total)
    }
}

/// Everything long that runs now, for the strip at the bottom of every window. Windows share the one of the first window.
@MainActor
final class RunningWork: ObservableObject {
    struct Item: Identifiable {
        let id: UUID
        let title: String
        let counter: WorkCounter
        let canStop: Bool
        let startedAt: Date
        var isStopping: Bool = false

        init(id: UUID, title: String, counter: WorkCounter, canStop: Bool, startedAt: Date) {
            self.id = id
            self.title = title
            self.counter = counter
            self.canStop = canStop
            self.startedAt = startedAt
        }

        /// For a sheet, which shows its work itself.
        init(_ title: String, counter: WorkCounter = WorkCounter()) {
            self.init(id: counter.id, title: title, counter: counter, canStop: true, startedAt: Date())
        }
    }

    /// Work a page must recognise again when somebody comes back to it.
    enum Kind: Sendable {
        case conversion, cueSplit, portableSync, duplicates
    }

    /// What is ready within this time shows no progress at all.
    nonisolated static let quietTime: TimeInterval = 0.3
    /// What was shown stays readable for a moment instead of flashing by.
    nonisolated static let shortestShow: TimeInterval = 0.6

    /// In the order it was started.
    @Published private(set) var shown: [Item] = []

    /// Tests watch and stop work that is over before it is shown.
    var onBeginForTesting: (@MainActor (WorkCounter) -> Void)?

    private var waiting: [UUID: Item] = [:]
    private var onStop: [UUID: @MainActor () -> Void] = [:]
    private var shownSince: [UUID: Date] = [:]
    private var kinds: [UUID: Kind] = [:]

    /// Announces work. `onStop` is for work that has a task to cancel; other work asks `stopRequested` itself.
    func begin(
        _ title: String,
        total: Int? = nil,
        kind: Kind? = nil,
        canStop: Bool = true,
        onStop: (@MainActor () -> Void)? = nil
    ) -> WorkCounter {
        let counter = WorkCounter(total: total)
        let id = counter.id
        waiting[id] = Item(id: id, title: title, counter: counter, canStop: canStop, startedAt: Date())
        kinds[id] = kind
        if let onStop { self.onStop[id] = onStop }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.quietTime))
            self?.show(id)
        }
        onBeginForTesting?(counter)
        return counter
    }

    /// For a task that can only be made after `begin`.
    func whenStopped(_ counter: WorkCounter, _ action: @escaping @MainActor () -> Void) {
        onStop[counter.id] = action
    }

    func isRunning(_ kind: Kind) -> Bool { kinds.values.contains(kind) }

    /// For a page that opens while its work is still going on.
    func waitUntilDone(_ kind: Kind) async {
        while isRunning(kind), !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    func stop(_ kind: Kind) {
        for (id, own) in kinds where own == kind { stop(id) }
    }

    /// Safe to call more than once.
    func end(_ counter: WorkCounter) {
        let id = counter.id
        kinds[id] = nil
        waiting[id] = nil
        onStop[id] = nil
        guard let since = shownSince[id] else { return }
        let rest = Self.shortestShow - Date().timeIntervalSince(since)
        guard rest > 0 else { return remove(id) }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(rest))
            self?.remove(id)
        }
    }

    func stop(_ id: UUID) {
        if let item = waiting[id], item.canStop {
            waiting[id]?.isStopping = true
            item.counter.requestStop()
            onStop.removeValue(forKey: id)?()
            return
        }
        guard let index = shown.firstIndex(where: { $0.id == id }), shown[index].canStop, !shown[index].isStopping else { return }
        shown[index].isStopping = true
        shown[index].counter.requestStop()
        onStop.removeValue(forKey: id)?()
    }

    /// Also stops what has not been shown yet.
    func stopAll() {
        for id in Array(waiting.keys) + shown.map(\.id) { stop(id) }
    }

    private func show(_ id: UUID) {
        guard let item = waiting.removeValue(forKey: id) else { return }
        shownSince[id] = Date()
        shown.append(item)
        shown.sort { $0.startedAt < $1.startedAt }
    }

    private func remove(_ id: UUID) {
        shownSince[id] = nil
        shown.removeAll { $0.id == id }
    }
}
