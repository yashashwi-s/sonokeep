import Foundation

// MARK: - Wave 4: Audiophile DSP Lab Models (Convolution, Stereo Matrix, Transition Intelligence)

/// Settings for real-time partitioned FFT room/headphone impulse-response convolution.
public struct ConvolutionSettings: Codable, Sendable, Hashable {
    public var isEnabled: Bool
    /// Path to the loaded `.wav` / `.aiff` / `.caf` impulse response file (nil if unloaded).
    public var impulseFilePath: String?
    /// Human-readable display name shown in DSP Lab and Signal Path.
    public var impulseDisplayName: String
    /// Wet/dry mix ratio (`0.0` = 100% dry, `1.0` = 100% convolved).
    public var wetDryMix: Double
    /// Manual output trim in dB (`-18.0...+12.0`).
    public var gainDb: Double
    /// Automatically normalize impulse energy so convolution does not clip or collapse level.
    public var autoNormalizeGain: Bool
    /// Metadata recorded when the IR was loaded.
    public var sourceSampleRateHz: Int
    public var sourceChannelCount: Int
    public var sourceFrameCount: Int

    public init(
        isEnabled: Bool = false,
        impulseFilePath: String? = nil,
        impulseDisplayName: String = "",
        wetDryMix: Double = 1.0,
        gainDb: Double = 0.0,
        autoNormalizeGain: Bool = true,
        sourceSampleRateHz: Int = 0,
        sourceChannelCount: Int = 0,
        sourceFrameCount: Int = 0
    ) {
        self.isEnabled = isEnabled
        self.impulseFilePath = impulseFilePath
        self.impulseDisplayName = impulseDisplayName
        self.wetDryMix = min(1.0, max(0.0, wetDryMix))
        self.gainDb = min(12.0, max(-18.0, gainDb))
        self.autoNormalizeGain = autoNormalizeGain
        self.sourceSampleRateHz = max(0, sourceSampleRateHz)
        self.sourceChannelCount = max(0, sourceChannelCount)
        self.sourceFrameCount = max(0, sourceFrameCount)
    }

    public var isEffectivelyActive: Bool {
        isEnabled && impulseFilePath != nil && wetDryMix > 0.001
    }

    public var effectiveDisplayName: String {
        if !impulseDisplayName.isEmpty { return impulseDisplayName }
        if let path = impulseFilePath {
            return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        }
        return String(localized: "None")
    }
}

/// Real-time stereo channel matrix, polarity, width, and Roon-style headroom management.
public struct StereoMatrixSettings: Codable, Sendable, Hashable {
    public var isEnabled: Bool
    /// Stereo balance (`-1.0` = full Left, `0.0` = center, `+1.0` = full Right).
    public var balance: Double
    /// Mono: both sides play the mean of left and right, which never clips.
    public var monoDownmix: Bool
    /// Swaps Left and Right channels.
    public var swapChannels: Bool
    /// Inverts absolute polarity (`180°` phase flip) on Left channel.
    public var invertPolarityLeft: Bool
    /// Inverts absolute polarity (`180°` phase flip) on Right channel.
    public var invertPolarityRight: Bool
    /// Mid/Side stereo width multiplier (`0.0` = mono, `1.0` = neutral, `1.5` = wide).
    public var stereoWidth: Double
    /// Roon-style digital headroom attenuation applied prior to limiting (`-12.0...0.0 dB`).
    public var headroomDb: Double

    public init(
        isEnabled: Bool = false,
        balance: Double = 0.0,
        monoDownmix: Bool = false,
        swapChannels: Bool = false,
        invertPolarityLeft: Bool = false,
        invertPolarityRight: Bool = false,
        stereoWidth: Double = 1.0,
        headroomDb: Double = 0.0
    ) {
        self.isEnabled = isEnabled
        self.balance = min(1.0, max(-1.0, balance))
        self.monoDownmix = monoDownmix
        self.swapChannels = swapChannels
        self.invertPolarityLeft = invertPolarityLeft
        self.invertPolarityRight = invertPolarityRight
        self.stereoWidth = min(1.5, max(0.0, stereoWidth))
        self.headroomDb = min(0.0, max(-12.0, headroomDb))
    }

    /// True only when enabled and at least one parameter alters the bit-exact PCM stream.
    public var isEffectivelyActive: Bool {
        guard isEnabled else { return false }
        return abs(balance) > 0.005
            || monoDownmix
            || swapChannels
            || invertPolarityLeft
            || invertPolarityRight
            || abs(stereoWidth - 1.0) > 0.005
            || headroomDb < -0.05
    }

    /// Human-readable summary of active transforms for the Signal Path popover.
    public var activeSummary: String {
        var parts: [String] = []
        if headroomDb < -0.05 {
            parts.append(String(localized: "Headroom \(shownNumber("%.1f", headroomDb)) dB"))
        }
        if monoDownmix {
            parts.append(String(localized: "channels.mono", defaultValue: "Mono"))
        } else if abs(stereoWidth - 1.0) > 0.005 {
            parts.append(String(localized: "Width \(Int((stereoWidth * 100).rounded()))%"))
        }
        if swapChannels {
            parts.append(String(localized: "Swap L/R"))
        }
        if invertPolarityLeft && invertPolarityRight {
            parts.append(String(localized: "Invert Polarity"))
        } else if invertPolarityLeft {
            parts.append(String(localized: "Invert L"))
        } else if invertPolarityRight {
            parts.append(String(localized: "Invert R"))
        }
        if abs(balance) > 0.005 {
            let pct = Int((abs(balance) * 100).rounded())
            parts.append(balance < 0 ? String(localized: "Balance L\(pct)%") : String(localized: "Balance R\(pct)%"))
        }
        return parts.isEmpty ? String(localized: "Bypassed") : parts.joined(separator: " · ")
    }
}

/// Plexamp-inspired loudness-aware Sweet Fades and Silence Trimmer configuration.
public struct TransitionIntelligenceSettings: Codable, Sendable, Hashable {
    /// Dynamically calculates crossfade duration from track lead-in/lead-out loudness envelopes.
    public var sweetFadesEnabled: Bool
    /// Guarantees zero crossfade (`0.0 s`) between consecutive tracks of the same album so live/gapless albums stay untouched.
    public var preserveGaplessAlbums: Bool
    /// Minimum / maximum Sweet Fade overlap window in seconds.
    public var minSweetFadeSeconds: Double
    public var maxSweetFadeSeconds: Double
    /// Enables silence detection for skipping extended dead-air pauses and hidden-track gaps.
    public var skipSilenceEnabled: Bool
    /// RMS threshold below which audio is treated as silence (`-60.0...-28.0 dBFS`).
    public var silenceThresholdDb: Double
    /// Minimum contiguous silence duration before triggering a trim/skip (`0.4...10.0 s`).
    public var minSilenceGapSeconds: Double

    public init(
        sweetFadesEnabled: Bool = false,
        preserveGaplessAlbums: Bool = true,
        minSweetFadeSeconds: Double = 1.5,
        maxSweetFadeSeconds: Double = 7.0,
        skipSilenceEnabled: Bool = false,
        silenceThresholdDb: Double = -48.0,
        minSilenceGapSeconds: Double = 1.5
    ) {
        self.sweetFadesEnabled = sweetFadesEnabled
        self.preserveGaplessAlbums = preserveGaplessAlbums
        self.minSweetFadeSeconds = min(6.0, max(0.5, minSweetFadeSeconds))
        self.maxSweetFadeSeconds = min(12.0, max(self.minSweetFadeSeconds, maxSweetFadeSeconds))
        self.skipSilenceEnabled = skipSilenceEnabled
        self.silenceThresholdDb = min(-28.0, max(-60.0, silenceThresholdDb))
        self.minSilenceGapSeconds = min(10.0, max(0.4, minSilenceGapSeconds))
    }
}

/// Measured leading/trailing silence & RMS envelope profile for one track.
public struct TrackEnvelopeProfile: Codable, Sendable, Hashable {
    public var durationSeconds: Double
    public var leadingSilenceSeconds: Double
    public var trailingSilenceSeconds: Double
    /// Distance from end of track where signal decays sustainably below `-18 dB` relative to average loudness.
    public var trailingFadeTailSeconds: Double
    public var measuredRMSDb: Double
    public var measuredPeakDb: Double

    public init(
        durationSeconds: Double,
        leadingSilenceSeconds: Double,
        trailingSilenceSeconds: Double,
        trailingFadeTailSeconds: Double,
        measuredRMSDb: Double,
        measuredPeakDb: Double
    ) {
        self.durationSeconds = durationSeconds
        self.leadingSilenceSeconds = leadingSilenceSeconds
        self.trailingSilenceSeconds = trailingSilenceSeconds
        self.trailingFadeTailSeconds = trailingFadeTailSeconds
        self.measuredRMSDb = measuredRMSDb
        self.measuredPeakDb = measuredPeakDb
    }
}

/// Concrete transition decision produced by `TransitionIntelligence`.
public struct SweetFadePlan: Sendable, Equatable {
    public var shouldCrossfade: Bool
    public var overlapSeconds: Double
    public var trimIncomingLeadingSeconds: Double
    public var trimOutgoingTrailingSeconds: Double
    public var reason: String

    public init(
        shouldCrossfade: Bool,
        overlapSeconds: Double,
        trimIncomingLeadingSeconds: Double = 0,
        trimOutgoingTrailingSeconds: Double = 0,
        reason: String
    ) {
        self.shouldCrossfade = shouldCrossfade
        self.overlapSeconds = overlapSeconds
        self.trimIncomingLeadingSeconds = trimIncomingLeadingSeconds
        self.trimOutgoingTrailingSeconds = trimOutgoingTrailingSeconds
        self.reason = reason
    }
}
