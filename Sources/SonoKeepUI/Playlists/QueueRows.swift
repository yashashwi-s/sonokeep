import Foundation
import SonoKeepCore

/// One row of the queue page. A song can be in the queue several times, so a row has an identity of its own.
struct QueueRow: Identifiable, Equatable, Sendable {
    /// A plain number: the list reads and compares all of them when it opens, and a full queue has 50,000.
    let id: UInt64
    let trackID: UUID
    var index: Int

    /// The rows for `trackIDs`. Rows whose song is still there keep their identity, so the selection stays on them and
    /// the list redraws only what changed. It works with IDs alone and never touches a song.
    static func rows(for trackIDs: [UUID], keeping old: [QueueRow]) -> [QueueRow] {
        // Most changes touch a few rows. What is the same before and after them needs no search.
        let shorter = min(old.count, trackIDs.count)
        var top = 0
        while top < shorter, old[top].trackID == trackIDs[top] { top += 1 }
        var bottom = 0
        while bottom < shorter - top, old[old.count - 1 - bottom].trackID == trackIDs[trackIDs.count - 1 - bottom] { bottom += 1 }

        var free: [UUID: [UInt64]] = [:]
        for row in old[top..<(old.count - bottom)].reversed() { free[row.trackID, default: []].append(row.id) }
        var rows: [QueueRow] = []
        rows.reserveCapacity(trackIDs.count)
        rows.append(contentsOf: old[..<top])
        // New rows count on from a random start, so a number that was in the list before does not come back.
        var nextID = UInt64.random(in: .min ... .max)
        for place in top..<(trackIDs.count - bottom) {
            let trackID = trackIDs[place]
            let known = free.isEmpty ? nil : free[trackID]?.popLast()
            rows.append(QueueRow(id: known ?? nextID, trackID: trackID, index: place))
            if known == nil { nextID &+= 1 }
        }
        rows.append(contentsOf: old[(old.count - bottom)...])
        for place in rows.indices where rows[place].index != place { rows[place].index = place }
        return rows
    }

    /// The queue can get shorter while the menu of a row is open, for example when a phone plays another song on this Mac.
    /// Moving a row that is gone would end the app.
    static func canMove(_ source: IndexSet, to destination: Int, in count: Int) -> Bool {
        guard let last = source.last else { return false }
        return last < count && destination >= 0 && destination <= count
    }

    /// Where in the queue a song goes that is moved in front of `row` of a shorter list. `places` are the places of its rows.
    /// With Repeat All the list goes on at the top of the queue, so its last row is not always near the end of the queue.
    static func place(forRow row: Int, among places: [Int]) -> Int {
        places.indices.contains(row) ? places[row] : (places.last ?? -1) + 1
    }
}

/// How long the whole queue is. A long queue is added up away from the main thread. Until then the length is nil: a number
/// that leaves songs out is not shown.
@MainActor
final class QueueLength: ObservableObject {
    @Published private(set) var seconds: Double?
    /// The queue `seconds` stands for, or the one being added up.
    private var trackIDs: [UUID] = []
    /// Lengths of songs that only the library file knows. In very large libraries the queue holds many of those.
    private var lengthsRead: [UUID: Double] = [:]
    private var work: Task<Void, Never>?
    /// For tests.
    private(set) var songsReadOnMainThread = 0

    func stop() {
        work?.cancel()
        work = nil
        trackIDs = []
        seconds = nil
    }

    /// `loaded` are the songs in memory, the first place that has a song counts. `songsChanged` says that songs were edited
    /// or read again, not only the queue.
    func count(_ newIDs: [UUID], loaded: [[UUID: Track]], database: LibraryDatabase, songsChanged: Bool = false) {
        let isSameQueue = newIDs == trackIDs
        if newIDs.count <= LongLists.isLong {
            songsReadOnMainThread += newIDs.count
            var sum = 0.0
            let isComplete = newIDs.allSatisfy { id in
                guard let length = Self.length(of: id, in: loaded) else { return false }
                sum += length
                return true
            }
            if isComplete {
                work?.cancel()
                work = nil
                trackIDs = newIDs
                show(sum)
                return
            }
        }
        // More songs were read while scrolling. That changes no length.
        if isSameQueue, !songsChanged, seconds != nil || work != nil { return }
        if !isSameQueue, let known = seconds { show(adjusted(known, to: newIDs, loaded: loaded)) }
        if songsChanged { lengthsRead = [:] }
        trackIDs = newIDs
        work?.cancel()
        let read = lengthsRead
        work = Task { [weak self] in
            let counting = Task.detached(priority: .userInitiated) { await Self.add(newIDs, loaded: loaded, read: read, database: database) }
            let result = await withTaskCancellationHandler { await counting.value } onCancel: { counting.cancel() }
            guard !Task.isCancelled, let self else { return }
            self.work = nil
            guard let result else { return }
            self.lengthsRead = result.read
            self.show(result.sum)
        }
    }

    private func show(_ sum: Double?) {
        if seconds != sum { seconds = sum }
    }

    /// The length after a small change, or nil when it has to be added up again.
    private func adjusted(_ known: Double, to newIDs: [UUID], loaded: [[UUID: Track]]) -> Double? {
        let old = trackIDs, shorter = min(old.count, newIDs.count)
        var top = 0
        while top < shorter, old[top] == newIDs[top] { top += 1 }
        var bottom = 0
        while bottom < shorter - top, old[old.count - 1 - bottom] == newIDs[newIDs.count - 1 - bottom] { bottom += 1 }
        let gone = old[top..<(old.count - bottom)], new = newIDs[top..<(newIDs.count - bottom)]
        if gone.count == new.count, Self.mark(gone) == Self.mark(new) { return known }
        guard gone.count + new.count <= 500 else { return nil }
        songsReadOnMainThread += gone.count + new.count
        var sum = known
        for (ids, sign) in [(gone, -1.0), (new, 1.0)] {
            for id in ids {
                guard let length = lengthsRead[id] ?? Self.length(of: id, in: loaded) else { return nil }
                sum += sign * length
            }
        }
        return max(0, sum)
    }

    /// The same for the same songs in any order.
    private static func mark(_ ids: ArraySlice<UUID>) -> Int { ids.reduce(0) { $0 &+ $1.hashValue } }

    private nonisolated static func length(of id: UUID, in loaded: [[UUID: Track]]) -> Double? {
        for songs in loaded {
            if let song = songs[id] { return song.effectiveDurationSeconds }
        }
        return nil
    }

    /// Nil when it was cancelled. Songs that are no longer in the library count nothing.
    private nonisolated static func add(
        _ ids: [UUID], loaded: [[UUID: Track]], read: [UUID: Double], database: LibraryDatabase
    ) async -> (sum: Double, read: [UUID: Double])? {
        var sum = 0.0, read = read
        var missing: [UUID] = []
        for (place, id) in ids.enumerated() {
            if place & 0x3FF == 0, Task.isCancelled { return nil }
            if let length = length(of: id, in: loaded) ?? read[id] { sum += length } else { missing.append(id) }
        }
        if !missing.isEmpty {
            guard let lengths = try? await database.trackLengths(of: Set(missing)) else { return nil }
            read.merge(lengths) { _, new in new }
            for id in missing { sum += lengths[id] ?? 0 }
        }
        return Task.isCancelled ? nil : (sum, read)
    }
}
