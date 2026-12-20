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

    @Published public private(set) var spectralWaveformEnvelope: WaveformEnvelope?
    private(set) var spectralTrackID: UUID?
    private(set) var spectralRevision: UInt64 = 0
    private let spectralCache = SpectralWaveformCache()
    private var spectralTask: Task<Void, Never>?

    public init() {}

    deinit { spectralTask?.cancel() }

    func loadSpectralWaveform(for track: Track?) {
        spectralTask?.cancel()
        spectralTask = nil
        spectralRevision += 1
        spectralTrackID = track?.id
        spectralWaveformEnvelope = nil
        guard let track, track.filePath.hasPrefix("/") else { return }
        let revision = spectralRevision
        spectralTask = Task(priority: .utility) { [weak self, spectralCache] in
            do {
                // Avoid starting a decoder for each transient queue selection.
                try await Task.sleep(for: .milliseconds(120))
                let result = try await WaveformAnalyzer().analyzeSpectral(
                    for: track, cache: spectralCache, bins: SpectralWaveformLayout.canonicalAnalysisBuckets
                )
                try Task.checkCancellation()
                guard let self, self.spectralTrackID == track.id, self.spectralRevision == revision else { return }
                self.spectralWaveformEnvelope = result
            } catch {
                // Unavailable media and cancelled analyses leave the legacy envelope in place.
            }
        }
    }
}
