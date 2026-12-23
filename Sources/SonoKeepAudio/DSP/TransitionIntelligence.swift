import AVFoundation
import Foundation
import SonoKeepCore

/// A detected contiguous silence span inside an audio buffer.
public struct SilenceSpan: Sendable, Equatable {
    public var startSeconds: Double
    public var endSeconds: Double
    public var durationSeconds: Double { max(0, endSeconds - startSeconds) }

    public init(startSeconds: Double, endSeconds: Double) {
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
    }
}

/// Plexamp-inspired Transition Intelligence engine:
/// 1. Analyzes track leading/trailing RMS envelopes to detect dead air, lead-in silence, and natural fade tails.
/// 2. Computes loudness-aware "Sweet Fade" crossfade plans while strictly preserving gapless album boundaries.
/// 3. Detects extended interior silence spans for optional Skip Silence playback.
public enum TransitionIntelligence {
    private static let windowMilliseconds: Double = 50.0
    private static let maxEdgeInspectSeconds: Double = 14.0

    /// Analyzes the leading and trailing envelopes of an audio file off the main/audio threads.
    public static func analyzeEnvelope(
        at url: URL,
        silenceThresholdDb: Double = -48.0
    ) throws -> TrackEnvelopeProfile {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let sampleRate = max(8_000.0, format.sampleRate)
        let totalFrames = Int(file.length)
        guard totalFrames > 0 else {
            return TrackEnvelopeProfile(
                durationSeconds: 0,
                leadingSilenceSeconds: 0,
                trailingSilenceSeconds: 0,
                trailingFadeTailSeconds: 0,
                measuredRMSDb: -96,
                measuredPeakDb: -96
            )
        }

        let duration = Double(totalFrames) / sampleRate
        let edgeFrames = min(totalFrames, Int((maxEdgeInspectSeconds * sampleRate).rounded()))

        let headSamples = try readMonoMix(file: file, startFrame: 0, frameCount: edgeFrames)
        let tailStart = max(0, totalFrames - edgeFrames)
        let tailSamples = (tailStart == 0 && edgeFrames == totalFrames)
            ? headSamples
            : try readMonoMix(file: file, startFrame: AVAudioFramePosition(tailStart), frameCount: totalFrames - tailStart)

        return analyzeEnvelope(
            headSamples: headSamples,
            tailSamples: tailSamples,
            sampleRate: sampleRate,
            totalDurationSeconds: duration,
            silenceThresholdDb: silenceThresholdDb
        )
    }

    /// Pure DSP envelope analysis over mono PCM slices (directly unit-testable without disk I/O).
    public static func analyzeEnvelope(
        headSamples: [Float],
        tailSamples: [Float],
        sampleRate: Double,
        totalDurationSeconds: Double,
        silenceThresholdDb: Double = -48.0
    ) -> TrackEnvelopeProfile {
        let sr = max(8_000.0, sampleRate)
        let winSize = max(64, Int((sr * windowMilliseconds / 1000.0).rounded()))
        let thresholdLinear = powf(10.0, Float(silenceThresholdDb) / 20.0)

        let headWindows = rmsWindows(samples: headSamples, windowSize: winSize)
        let tailWindows = rmsWindows(samples: tailSamples, windowSize: winSize)

        var leadingSilentCount = 0
        for rms in headWindows {
            if rms < thresholdLinear {
                leadingSilentCount += 1
            } else {
                break
            }
        }

        var trailingSilentCount = 0
        for rms in tailWindows.reversed() {
            if rms < thresholdLinear {
                trailingSilentCount += 1
            } else {
                break
            }
        }

        // Compute representative body RMS & peak across non-silent windows
        var sumSq: Double = 0
        var activeCount = 0
        var peak: Float = 0
        for s in headSamples { peak = max(peak, abs(s)) }
        for s in tailSamples { peak = max(peak, abs(s)) }
        for rms in headWindows + tailWindows where rms >= thresholdLinear {
            sumSq += Double(rms * rms)
            activeCount += 1
        }
        let bodyRMS = activeCount > 0 ? sqrt(sumSq / Double(activeCount)) : 0.0
        let bodyRMSDb = bodyRMS > 1e-6 ? 20.0 * log10(bodyRMS) : -96.0
        let peakDb = peak > 1e-6 ? 20.0 * log10(Double(peak)) : -96.0

        // Natural fade tail: how long the end stays below (bodyRMS - 14 dB) before final silence
        let fadeCeilingLinear = Float(bodyRMS * pow(10.0, -14.0 / 20.0))
        var fadeTailWindows = 0
        for rms in tailWindows.reversed().dropFirst(trailingSilentCount) {
            if rms <= max(thresholdLinear, fadeCeilingLinear) {
                fadeTailWindows += 1
            } else {
                break
            }
        }

        let secPerWin = Double(winSize) / sr
        return TrackEnvelopeProfile(
            durationSeconds: totalDurationSeconds,
            leadingSilenceSeconds: min(totalDurationSeconds * 0.4, Double(leadingSilentCount) * secPerWin),
            trailingSilenceSeconds: min(totalDurationSeconds * 0.4, Double(trailingSilentCount) * secPerWin),
            trailingFadeTailSeconds: Double(fadeTailWindows) * secPerWin,
            measuredRMSDb: bodyRMSDb,
            measuredPeakDb: peakDb
        )
    }

    /// Computes a Plexamp-style Sweet Fade and/or Silence Trimmer plan between two consecutive tracks.
    public static func planTransition(
        fromTrack: Track,
        toTrack: Track,
        fromEnvelope: TrackEnvelopeProfile?,
        toEnvelope: TrackEnvelopeProfile?,
        settings: TransitionIntelligenceSettings
    ) -> SweetFadePlan {
        guard settings.sweetFadesEnabled || settings.skipSilenceEnabled else {
            return SweetFadePlan(shouldCrossfade: false, overlapSeconds: 0, reason: String(localized: "Sweet Fades disabled"))
        }

        // Shared file or CUE sheet boundaries remain strictly gapless and untrimmed.
        if fromTrack.filePath == toTrack.filePath {
            return SweetFadePlan(shouldCrossfade: false, overlapSeconds: 0, reason: String(localized: "Shared-file boundary preserved"))
        }
        if let c1 = fromTrack.cueSheetPath, let c2 = toTrack.cueSheetPath, !c1.isEmpty, c1 == c2 {
            return SweetFadePlan(shouldCrossfade: false, overlapSeconds: 0, reason: String(localized: "CUE sheet boundary preserved"))
        }

        // Strict gapless album preservation: never crossfade or trim consecutive tracks on the same album
        if settings.preserveGaplessAlbums && isConsecutiveSameAlbum(fromTrack, toTrack) {
            return SweetFadePlan(
                shouldCrossfade: false,
                overlapSeconds: 0,
                reason: String(localized: "Preserved gapless album boundary")
            )
        }

        // Short tracks (< 15s, e.g. interludes/skits) should not be swallowed by long fades or trimming
        if fromTrack.durationSeconds > 0 && fromTrack.durationSeconds < 15.0 {
            return SweetFadePlan(shouldCrossfade: false, overlapSeconds: 0, reason: String(localized: "Short interlude preserved"))
        }

        let outSilence = fromEnvelope?.trailingSilenceSeconds ?? 0.0
        let inSilence = toEnvelope?.leadingSilenceSeconds ?? 0.0
        let outTail = fromEnvelope?.trailingFadeTailSeconds ?? 2.5

        let trimIn: Double = (settings.skipSilenceEnabled && inSilence > 0.25) ? max(0, inSilence - 0.15) : 0
        let trimOut: Double = (settings.skipSilenceEnabled && outSilence > 0.25) ? max(0, outSilence - 0.15) : 0

        if !settings.sweetFadesEnabled {
            let reason = (trimIn > 0.05 || trimOut > 0.05)
                ? String(localized: "Silence Trimmer (out \(String(format: "%.1f", trimOut))s, in \(String(format: "%.1f", trimIn))s)")
                : String(localized: "Silence Trimmer (no excess silence)")
            return SweetFadePlan(
                shouldCrossfade: false,
                overlapSeconds: 0,
                trimIncomingLeadingSeconds: trimIn,
                trimOutgoingTrailingSeconds: trimOut,
                reason: reason
            )
        }

        // Adaptive Sweet Fade length: hug the natural fade-out tail, clamped to user min/max bounds
        let rawOverlap = max(outTail, 2.0) + min(1.5, inSilence * 0.5)
        let overlap = min(settings.maxSweetFadeSeconds, max(settings.minSweetFadeSeconds, rawOverlap))

        return SweetFadePlan(
            shouldCrossfade: true,
            overlapSeconds: (overlap * 10.0).rounded() / 10.0,
            trimIncomingLeadingSeconds: trimIn,
            trimOutgoingTrailingSeconds: trimOut,
            reason: String(localized: "Sweet Fade \(String(format: "%.1f", overlap))s (tail \(String(format: "%.1f", outTail))s)")
        )
    }

    /// Detects contiguous silence regions longer than `minGapSeconds` (for Skip Silence on podcasts/live/hidden tracks).
    public static func detectInteriorSilenceRanges(
        monoSamples: [Float],
        sampleRate: Double,
        thresholdDb: Double = -48.0,
        minGapSeconds: Double = 1.5
    ) -> [SilenceSpan] {
        guard !monoSamples.isEmpty, sampleRate > 0 else { return [] }
        let winSize = max(64, Int((sampleRate * windowMilliseconds / 1000.0).rounded()))
        let windows = rmsWindows(samples: monoSamples, windowSize: winSize)
        let threshold = powf(10.0, Float(thresholdDb) / 20.0)
        let secPerWin = Double(winSize) / sampleRate

        var spans: [SilenceSpan] = []
        var runStart: Int? = nil
        for (i, rms) in windows.enumerated() {
            if rms < threshold {
                if runStart == nil { runStart = i }
            } else if let start = runStart {
                let dur = Double(i - start) * secPerWin
                if dur >= minGapSeconds {
                    spans.append(SilenceSpan(startSeconds: Double(start) * secPerWin, endSeconds: Double(i) * secPerWin))
                }
                runStart = nil
            }
        }
        if let start = runStart {
            let dur = Double(windows.count - start) * secPerWin
            if dur >= minGapSeconds {
                spans.append(SilenceSpan(startSeconds: Double(start) * secPerWin, endSeconds: Double(windows.count) * secPerWin))
            }
        }
        return spans
    }

    private static func isConsecutiveSameAlbum(_ a: Track, _ b: Track) -> Bool {
        let albumA = a.album.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let albumB = b.album.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !albumA.isEmpty, albumA == albumB else { return false }

        let artistA = a.albumArtistDisplay.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let artistB = b.albumArtistDisplay.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard artistA == artistB else { return false }

        let discA = max(1, a.discNumber ?? 1)
        let discB = max(1, b.discNumber ?? 1)
        let trackA = a.trackNumber ?? 0
        let trackB = b.trackNumber ?? 0
        if discA == discB {
            if trackA > 0 && trackB > 0 {
                return trackB == trackA + 1
            }
            return true
        }
        return discB == discA + 1 && trackB == 1
    }

    private static func rmsWindows(samples: [Float], windowSize: Int) -> [Float] {
        guard !samples.isEmpty, windowSize > 0 else { return [] }
        let count = samples.count / windowSize
        guard count > 0 else { return [] }
        var out = [Float](repeating: 0, count: count)
        for w in 0..<count {
            let base = w * windowSize
            var sum: Float = 0
            for i in 0..<windowSize {
                let s = samples[base + i]
                sum += s * s
            }
            out[w] = sqrt(sum / Float(windowSize))
        }
        return out
    }

    private static func readMonoMix(
        file: AVAudioFile,
        startFrame: AVAudioFramePosition,
        frameCount: Int
    ) throws -> [Float] {
        guard frameCount > 0 else { return [] }
        file.framePosition = startFrame
        let format = file.processingFormat
        guard let pcmFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: format.sampleRate,
            channels: format.channelCount,
            interleaved: false
        ), let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(frameCount)) else {
            return []
        }
        try file.read(into: buffer, frameCount: AVAudioFrameCount(frameCount))
        let n = Int(buffer.frameLength)
        guard n > 0, let channels = buffer.floatChannelData else { return [] }
        let chCount = Int(pcmFormat.channelCount)
        if chCount == 1 {
            return Array(UnsafeBufferPointer(start: channels[0], count: n))
        }
        var mono = [Float](repeating: 0, count: n)
        let inv = 1.0 / Float(chCount)
        for i in 0..<n {
            var sum: Float = 0
            for c in 0..<chCount {
                sum += channels[c][i]
            }
            mono[i] = sum * inv
        }
        return mono
    }
}
