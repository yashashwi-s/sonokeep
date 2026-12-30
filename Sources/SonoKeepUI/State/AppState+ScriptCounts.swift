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

/// Takes the result of background work to the main thread that waits for it.
private final class ScriptCountsBox: @unchecked Sendable {
    let done = DispatchSemaphore(value: 0)
    var value: ScriptCounts?
}

extension AppState {
    /// The number of songs a script gets for a smart playlist. AppleScript wants the answer at once, so with a large
    /// library, which is not in memory, the script waits here while the songs are read. All smart playlists are counted
    /// together, so a script that goes through them waits once.
    func scriptCount(of playlist: SmartPlaylist) -> Int {
        guard allTracks.isEmpty, libraryStats.totalTracks > 0 else { return evaluateSmartPlaylist(playlist).count }
        let db = database, evaluator = smartPlaylistEvaluator, definitions = virtualTags
        let manuals = manualPlaylists, smarts = smartPlaylists, known = scriptCounts
        let sourceNames = Dictionary(sources.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let box = ScriptCountsBox()
        Task.detached(priority: .userInitiated) {
            defer { box.done.signal() }
            guard let writes = try? await db.writeCount() else { return }
            // Rules like "in the last week" change with the time alone, so an old count is not kept for long.
            if let known, known.library == ObjectIdentifier(db), known.writes == writes, known.playlists == smarts,
               abs(known.at.timeIntervalSinceNow) < 60 {
                box.value = known
                return
            }
            guard let songs = try? await db.fetchAllTracks() else { return }
            var counts: [UUID: Int] = [:]
            for smart in smarts {
                counts[smart.id] = evaluator.evaluate(
                    smart, tracks: songs, virtualTagDefinitions: definitions, sourceNames: sourceNames,
                    randomSeed: Self.randomOrderSeed, manualPlaylists: manuals, smartPlaylists: smarts
                ).count
            }
            box.value = ScriptCounts(library: ObjectIdentifier(db), writes: writes, playlists: smarts, at: Date(), counts: counts)
        }
        box.done.wait()
        scriptCounts = box.value
        return box.value?.counts[playlist.id] ?? 0
    }
}
