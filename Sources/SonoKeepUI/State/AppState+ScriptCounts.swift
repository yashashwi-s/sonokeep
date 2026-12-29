import Foundation
import SonoKeepCore

/// The numbers of songs in the smart playlists of a large library, and the state of the library they were counted in.
struct ScriptCounts: Sendable {
    let library: ObjectIdentifier
    let writes: Int
    let playlists: [SmartPlaylist]
    let at: Date
    let counts: [UUID: Int]
}

private let scriptCountsQueue = DispatchQueue(
    label: "audio.sonokeep.script-counts",
    qos: .userInitiated,
    attributes: .concurrent
)

/// Takes the result of background work to the main thread that waits for it.
private final class ScriptCountsBox: @unchecked Sendable {
    let done = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var storage: ScriptCounts?
    private var cancelled = false
    private var task: Task<Void, Never>?

    func attach(_ work: Task<Void, Never>) {
        lock.lock()
        if cancelled {
            lock.unlock()
            work.cancel()
            return
        }
        task = work
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let running = task
        lock.unlock()
        running?.cancel()
    }

    var isCancelled: Bool {
        lock.lock()
        let flag = cancelled
        lock.unlock()
        return flag
    }

    func store(_ value: ScriptCounts?) {
        lock.lock()
        storage = value
        lock.unlock()
    }

    func load() -> ScriptCounts? {
        lock.lock()
        let result = storage
        lock.unlock()
        return result
    }
}

extension AppState {
    /// The number of songs a script gets for a smart playlist. AppleScript wants the answer at once, so with a large
    /// library, which is not in memory, the script waits here while the songs are read. All smart playlists are counted
    /// together, so a script that goes through them waits once.
    func scriptCount(of playlist: SmartPlaylist, timeout: DispatchTimeInterval = .seconds(5)) -> Int {
        guard allTracks.isEmpty, libraryStats.totalTracks > 0 else { return evaluateSmartPlaylist(playlist).count }
        let db = database, evaluator = smartPlaylistEvaluator, definitions = virtualTags
        let manuals = manualPlaylists, smarts = smartPlaylists, known = scriptCounts
        let sourceNames = Dictionary(sources.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let box = ScriptCountsBox()
        scriptCountsQueue.async {
            guard !box.isCancelled else {
                box.done.signal()
                return
            }
            let work = Task.detached(priority: .userInitiated) {
                guard !box.isCancelled, !Task.isCancelled, let writes = try? await db.writeCount() else {
                    box.done.signal()
                    return
                }
                // Rules like "in the last week" change with the time alone, so an old count is not kept for long.
                if let known, known.library == ObjectIdentifier(db), known.writes == writes, known.playlists == smarts,
                   abs(known.at.timeIntervalSinceNow) < 60 {
                    box.store(known)
                    box.done.signal()
                    return
                }
                guard !box.isCancelled, !Task.isCancelled, let songs = try? await db.fetchAllTracks() else {
                    box.done.signal()
                    return
                }
                scriptCountsQueue.async {
                    defer { box.done.signal() }
                    var counts: [UUID: Int] = [:]
                    for smart in smarts {
                        if box.isCancelled { return }
                        counts[smart.id] = evaluator.evaluate(
                            smart, tracks: songs, virtualTagDefinitions: definitions, sourceNames: sourceNames,
                            manualPlaylists: manuals, smartPlaylists: smarts
                        ).count
                    }
                    box.store(ScriptCounts(library: ObjectIdentifier(db), writes: writes, playlists: smarts, at: Date(), counts: counts))
                }
            }
            box.attach(work)
        }
        if box.done.wait(timeout: .now() + timeout) == .timedOut {
            box.cancel()
            if let known, known.library == ObjectIdentifier(db), known.playlists == smarts {
                return known.counts[playlist.id] ?? 0
            }
            return 0
        }
        let resolved = box.load()
        scriptCounts = resolved
        return resolved?.counts[playlist.id] ?? 0
    }
}
