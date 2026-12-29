import Foundation
import SonoKeepCore
import SonoKeepMetadata

/// Measuring a whole library takes hours. The scan goes on while other pages are open, and what it has measured waits in the
/// Tag Workbench until it is written into the tags.
@MainActor
final class LoudnessScan: ObservableObject {
    static let shared = LoudnessScan()

    enum Mode: String, CaseIterable, Identifiable {
        case track = "Track Gain"
        case album = "Album + Track Gain"

        var id: String { rawValue }
    }

    struct Row: Identifiable, Hashable, Sendable {
        let id: UUID
        let trackTitle: String
        let album: String
        let drScore: Int
        let peakToLoudnessRatio: Double
        let integratedLUFS: Double
        let trackGainDb: Double
        let trackPeak: Double
        var albumGainDb: Double?
        var albumPeak: Double?
        var albumLUFS: Double?
    }

    @Published private(set) var isRunning = false
    @Published private(set) var completed = 0
    @Published private(set) var total = 0
    @Published private(set) var status = ""
    @Published private var rows: [Row] = []
    private var library = ""
    private var work: WorkCounter?
    private weak var running: RunningWork?

    /// Only for the library they were measured in.
    func rows(for state: AppState) -> [Row] {
        library == state.openLibraryKey ? rows : []
    }

    func start(_ tracks: [Track], mode: Mode, in state: AppState, onError: @escaping @MainActor (String) -> Void) {
        guard !isRunning, !tracks.isEmpty else { return }
        isRunning = true
        rows = []
        completed = 0
        total = tracks.count
        library = state.openLibraryKey
        let running = state.musicRoot.runningWork
        let work = running.begin(String(localized: "Scanning loudness…"), total: tracks.count)
        self.running = running
        self.work = work
        let task = Task {
            let found = await measure(tracks, mode: mode, in: state, work: work, onError: onError)
            running.end(work)
            self.work = nil
            isRunning = false
            status = ""
            guard library == state.openLibraryKey else { return }
            rows = found
            if work.stopRequested {
                state.showToast(String(localized: "Loudness Scan Cancelled"), detail: String(localized: "\(countText(found.count, "track")) scanned before stopping."))
            } else if state.destination != .tagWorkbench {
                state.showToast(String(localized: "Loudness & DR"), detail: countText(found.count, "track"))
            }
        }
        running.whenStopped(work) { task.cancel() }
    }

    func stop() {
        guard let work else { return }
        running?.stop(work.id)
    }

    /// Another library is open now.
    func clear() {
        stop()
        rows = []
        library = ""
    }

    func remove(_ id: UUID) {
        rows.removeAll { $0.id == id }
    }

    private func measure(
        _ tracks: [Track], mode: Mode, in state: AppState, work: WorkCounter, onError: @MainActor (String) -> Void
    ) async -> [Row] {
        let generation = state.activeLibraryGeneration
        func mustEnd() -> Bool { Task.isCancelled || state.activeLibraryGeneration != generation }

        let groups: [[Track]]
        switch mode {
        case .track:
            groups = tracks.map { [$0] }
        case .album:
            groups = Array(Dictionary(grouping: tracks) { track in
                track.album.trimmingCharacters(in: .whitespaces).isEmpty
                    ? "single|\(track.id.uuidString)"
                    : "\(track.albumArtistDisplay.lowercased())|\(track.album.lowercased())"
            }.values)
        }

        var found: [Row] = []
        for songs in groups {
            if mustEnd() { break }
            var measured: [Row] = []
            var loudness: [(lufs: Double, seconds: Double)] = []
            for track in songs {
                if mustEnd() { break }
                status = mode == .track
                    ? String(localized: "Scanning \(track.displayTitle)…")
                    : String(localized: "Scanning \"\(track.album.isEmpty ? String(localized: "Single") : track.album)\" · \(track.displayTitle)…")
                do {
                    let dr = try await DynamicRangeScanner.scanTrack(
                        at: URL(fileURLWithPath: track.filePath), startSeconds: track.cueStartSeconds, endSeconds: track.cueEndSeconds
                    )
                    if mustEnd() { break }
                    measured.append(Row(
                        id: track.id,
                        trackTitle: track.displayTitle,
                        album: track.album,
                        drScore: dr.drScore,
                        peakToLoudnessRatio: dr.peakToLoudnessRatio,
                        integratedLUFS: dr.integratedLUFS,
                        trackGainDb: Self.inHundredths(ReplayGainScanner.gain(forLUFS: dr.integratedLUFS)),
                        trackPeak: dr.peakDb > -120.0 ? pow(10.0, dr.peakDb / 20.0) : 0.0
                    ))
                    loudness.append((lufs: dr.integratedLUFS, seconds: track.effectiveDurationSeconds))
                } catch {
                    if mustEnd() { break }
                    onError(String(localized: "Could not scan \(track.displayTitle): \(UserFacingErrorFormatter.format(error, fallback: "Loudness analysis failed."))"))
                }
                completed += 1
                work.set(done: completed)
            }
            // Stopped in the middle of an album: what was heard of it says nothing about the whole.
            if mode == .album, measured.count < songs.count, mustEnd() { break }
            if mode == .album, !measured.isEmpty {
                let albumLUFS = ReplayGainScanner.albumLUFS(songs: loudness)
                let gain = Self.inHundredths(ReplayGainScanner.gain(forLUFS: albumLUFS))
                let peak = measured.map(\.trackPeak).max() ?? 0.0
                for index in measured.indices {
                    measured[index].albumGainDb = gain
                    measured[index].albumPeak = peak
                    measured[index].albumLUFS = albumLUFS
                }
            }
            found += measured
        }
        return found
    }

    private static func inHundredths(_ gain: Double) -> Double { (gain * 100.0).rounded() / 100.0 }
}
