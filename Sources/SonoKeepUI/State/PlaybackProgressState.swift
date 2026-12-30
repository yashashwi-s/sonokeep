import Foundation
import SonoKeepAudio
import SonoKeepCore
import SwiftUI

/// Isolated high-frequency playback timeline state so only seekbars, timestamps,
/// and synced lyrics re-render during playback — never the main library views or track table.
@MainActor
public final class PlaybackProgressState: ObservableObject {
    @Published public var currentTimeSeconds: Double = 0
    @Published public var durationSeconds: Double = 0
    @Published public var currentWaveform: [Float] = []
    @Published public var clippingMetrics: ClippingMetrics = .zero
    @Published public var albumSessionSideRemainingSeconds: Double? = nil
    @Published public var todayHearingDose: HearingDoseDailyRecord? = nil

    @Published public private(set) var spectralWaveformEnvelope: WaveformEnvelope?
    private(set) var spectralTrackID: UUID?
    private(set) var spectralRevision: UInt64 = 0
    private let spectralCache = SpectralWaveformCache()
    private var analysisTask: Task<Void, Never>?
    /// The songs played last show their waveform at once when they start again.
    private var recentPeaks: [UUID: [Float]] = [:]

    private func remember(_ peaks: [Float], for trackID: UUID) {
        if recentPeaks.count >= 50 { recentPeaks.removeAll() }
        recentPeaks[trackID] = peaks
    }

    /// Runs before a song is decoded, so skipping through songs reads none of them. Tests replace it.
    var waitBeforeDecoding: @Sendable () async throws -> Void = { try await Task.sleep(for: .milliseconds(120)) }

    public init() {}

    deinit { analysisTask?.cancel() }

    /// Waits for the currently active analysis worker (if any) to drain cleanly.
    func waitForActiveAnalysisForTesting() async {
        // A song that is set once more gets a new worker, and the one before ends early.
        while let running = analysisTask {
            await running.value
            if analysisTask == nil || analysisTask == running { return }
        }
    }

    /// Single owned, cancellable waveform worker that drains any prior decoder before opening a new one,
    /// hydrates SQLite legacy peaks, and computes both the 1,536-bin spectral envelope and exact 360-bin
    /// legacy peaks in one pass.
    func loadUnifiedWaveform(
        for track: Track?,
        database: LibraryDatabase?,
        onLegacyPeaksResolved: (@MainActor @Sendable (UUID, [Float], Bool) -> Void)? = nil
    ) {
        let predecessor = analysisTask
        predecessor?.cancel()
        spectralRevision &+= 1
        spectralTrackID = track?.id
        spectralWaveformEnvelope = nil

        guard let track else {
            currentWaveform = []
            // Retain the cancelled predecessor until it fully exits so an A -> nil -> B transition
            // still drains decoder A before opening decoder B.
            if let predecessor {
                let rev = spectralRevision
                analysisTask = Task(priority: .utility) { [weak self] in
                    await predecessor.value
                    await MainActor.run { [weak self] in
                        if let self, self.spectralRevision == rev {
                            self.analysisTask = nil
                        }
                    }
                }
            } else {
                analysisTask = nil
            }
            return
        }

        currentWaveform = track.waveformPeaks.isEmpty ? recentPeaks[track.id] ?? [] : track.waveformPeaks

        let revision = spectralRevision
        let cache = spectralCache
        let waitBeforeDecoding = waitBeforeDecoding
        let hasInlineLegacyPeaks = !currentWaveform.isEmpty

        analysisTask = Task(priority: .utility) { [weak self] in
            // Strictly drain predecessor cancellation before opening another decoder.
            await predecessor?.value
            guard !Task.isCancelled else { return }

            var hasPersistedLegacyPeaks = hasInlineLegacyPeaks
            if !hasPersistedLegacyPeaks, let db = database {
                if let cachedLegacy = try? await db.fetchWaveform(trackID: track.id), !cachedLegacy.isEmpty {
                    hasPersistedLegacyPeaks = true
                    guard !Task.isCancelled else { return }
                    await MainActor.run { [weak self] in
                        guard let self, self.spectralTrackID == track.id, self.spectralRevision == revision else { return }
                        self.currentWaveform = cachedLegacy
                        self.remember(cachedLegacy, for: track.id)
                        onLegacyPeaksResolved?(track.id, cachedLegacy, false)
                    }
                }
            }

            guard track.filePath.hasPrefix("/") else { return }

            do {
                try await waitBeforeDecoding()
                guard !Task.isCancelled else { return }

                let unified = try await WaveformAnalyzer().analyzeUnified(
                    for: track,
                    cache: cache,
                    bins: SpectralWaveformLayout.canonicalAnalysisBuckets,
                    legacyPeakBins: 360
                )
                try Task.checkCancellation()

                let shouldPersistLegacy = !hasPersistedLegacyPeaks && !unified.legacyPeaks.isEmpty
                await MainActor.run { [weak self] in
                    guard let self, self.spectralTrackID == track.id, self.spectralRevision == revision else { return }
                    self.spectralWaveformEnvelope = unified.envelope
                    if !unified.legacyPeaks.isEmpty && (self.currentWaveform.isEmpty || shouldPersistLegacy) {
                        self.currentWaveform = unified.legacyPeaks
                        self.remember(unified.legacyPeaks, for: track.id)
                        onLegacyPeaksResolved?(track.id, unified.legacyPeaks, shouldPersistLegacy)
                    }
                }
            } catch {
                // Unavailable media and cancelled analyses leave any hydrated legacy peaks intact.
            }
        }
    }

    /// Backwards-compatible wrapper routing into the single unified analysis worker.
    func loadSpectralWaveform(for track: Track?) {
        loadUnifiedWaveform(for: track, database: nil)
    }
}
