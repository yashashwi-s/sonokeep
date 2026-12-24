import SonoKeepCore

/// What the waterfall and the loudness chart have shown so far. Not observed on purpose: it grows 30 times a second,
/// and only the instrument that shows the new frame has to be drawn again, not the page around it.
@MainActor
public final class InstrumentHistory {
    public private(set) var spectrogram = SpectrogramHistoryBuffer()
    public private(set) var loudness = LoudnessHistoryBuffer()

    public init() {}

    public func add(_ frame: AudioTelemetryFrame) {
        guard frame.isAvailable else { return }
        if !frame.spectrum48.isEmpty { spectrogram.append(bands: frame.spectrum48) }
        loudness.append(LoudnessTelemetrySample(
            momentaryLUFS: frame.momentaryLUFS,
            shortTermLUFS: frame.shortTermLUFS,
            truePeakDBTP: max(frame.truePeakLeftDBTP, frame.truePeakRightDBTP)
        ))
    }

    public func resetLoudness() { loudness.reset() }

    public func reset() {
        spectrogram.reset()
        loudness.reset()
    }
}
