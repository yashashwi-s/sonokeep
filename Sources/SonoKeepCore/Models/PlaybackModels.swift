import Foundation

public enum PlaybackStatus: String, Codable, Sendable, Hashable {
    case stopped
    case playing
    case paused
    case loading
}

public enum RepeatMode: String, Codable, CaseIterable, Sendable, Hashable {
    case off
    case all
    case one
}

public enum ShuffleMode: String, Codable, CaseIterable, Sendable, Hashable {
    case off
    case tracks
    case albums
}

public enum ReplayGainMode: String, Codable, CaseIterable, Sendable, Hashable {
    case off
    case track
    case album
    case auto
}

public struct ReplayGainSettings: Codable, Sendable, Hashable {
    public var mode: ReplayGainMode
    public var preampDb: Double
    public var nonReplayGainPreampDb: Double
    public var preventClipping: Bool

    public init(
        mode: ReplayGainMode = .auto,
        preampDb: Double = 0.0,
        nonReplayGainPreampDb: Double = -4.0,
        preventClipping: Bool = true
    ) {
        self.mode = mode
        self.preampDb = preampDb
        self.nonReplayGainPreampDb = nonReplayGainPreampDb
        self.preventClipping = preventClipping
    }
}

public enum EQFilterType: String, Codable, CaseIterable, Sendable, Hashable {
    case peaking
    case lowShelf
    case highShelf
    case lowPass
    case highPass
    case notch
    case bandPass
    case allPass
}

public struct EQBand: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var frequencyHz: Double
    public var gainDb: Double
    public var q: Double
    public var filterType: EQFilterType
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        frequencyHz: Double,
        gainDb: Double = 0.0,
        q: Double = 1.41,
        filterType: EQFilterType = .peaking,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.frequencyHz = frequencyHz
        self.gainDb = gainDb
        self.q = q
        self.filterType = filterType
        self.isEnabled = isEnabled
    }
}

public struct EQPreset: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var preampDb: Double
    public var graphicGainsDb: [Double] // 10 bands: 31, 62, 125, 250, 500, 1k, 2k, 4k, 8k, 16k
    public var parametricBands: [EQBand]
    public var isBuiltIn: Bool

    public static let graphicFrequenciesHz: [Double] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

    /// Unsaved changes are kept as "Custom", in English in every language. Show this name instead.
    public var displayName: String { id == "custom-live" && name == "Custom" ? String(localized: "Custom") : name }

    public init(
        id: String = UUID().uuidString,
        name: String,
        preampDb: Double = 0.0,
        graphicGainsDb: [Double] = Array(repeating: 0.0, count: 10),
        parametricBands: [EQBand] = [],
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.preampDb = preampDb
        self.graphicGainsDb = graphicGainsDb
        self.parametricBands = parametricBands
        self.isBuiltIn = isBuiltIn
    }
}

public struct HeadphoneProfile: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var manufacturer: String
    public var preampDb: Double
    public var bands: [EQBand]
    public var source: String

    public init(
        id: String,
        name: String,
        manufacturer: String,
        preampDb: Double,
        bands: [EQBand],
        source: String = "AutoEQ"
    ) {
        self.id = id
        self.name = name
        self.manufacturer = manufacturer
        self.preampDb = preampDb
        self.bands = bands
        self.source = source
    }
}

public enum CrossfeedPreset: String, Codable, CaseIterable, Sendable, Hashable {
    case off
    case `default` // 700 Hz, 4.5 dB
    case cmoy      // 700 Hz, 6.0 dB
    case jmeier    // 650 Hz, 9.5 dB

    public var cutoffHz: Double {
        switch self {
        case .off: return 0
        case .default, .cmoy: return 700
        case .jmeier: return 650
        }
    }

    public var feedLevelDb: Double {
        switch self {
        case .off: return 0
        case .default: return 4.5
        case .cmoy: return 6.0
        case .jmeier: return 9.5
        }
    }

    public var displayName: String {
        switch self {
        case .off: return String(localized: "Off")
        case .default: return String(localized: "BS2B Default (700Hz / 4.5dB)")
        case .cmoy: return String(localized: "Chu Moy (700Hz / 6.0dB)")
        case .jmeier: return String(localized: "Jan Meier (650Hz / 9.5dB)")
        }
    }
}

public enum AudioTransportType: String, Codable, Sendable, Hashable {
    case builtIn
    case usb
    case bluetooth
    case airPlay
    case hdmiDisplayPort
    case networkRenderer
    case virtual
    case other
}

public struct AudioDeviceInfo: Codable, Sendable, Hashable, Identifiable {
    public var id: String { uid }
    public var deviceID: UInt32
    public var uid: String
    public var name: String
    public var manufacturer: String
    public var transportType: AudioTransportType
    public var nominalSampleRate: Double
    public var supportedSampleRates: [Double]
    public var outputChannels: Int
    public var supportsHogMode: Bool
    public var isDefault: Bool

    public init(
        deviceID: UInt32,
        uid: String,
        name: String,
        manufacturer: String = "",
        transportType: AudioTransportType = .builtIn,
        nominalSampleRate: Double = 44100,
        supportedSampleRates: [Double] = [44100, 48000],
        outputChannels: Int = 2,
        supportsHogMode: Bool = false,
        isDefault: Bool = false
    ) {
        self.deviceID = deviceID
        self.uid = uid
        self.name = name
        self.manufacturer = manufacturer
        self.transportType = transportType
        self.nominalSampleRate = nominalSampleRate
        self.supportedSampleRates = supportedSampleRates
        self.outputChannels = outputChannels
        self.supportsHogMode = supportsHogMode
        self.isDefault = isDefault
    }
}

public struct PerDeviceAudioSettings: Codable, Sendable, Hashable {
    public var deviceUID: String
    public var bitPerfectEnabled: Bool
    public var exclusiveModeEnabled: Bool
    public var autoSampleRateSwitching: Bool
    public var dsdOverPCM: Bool
    public var maxSampleRateHz: Double?
    /// A specific headphone profile for this device. `nil` means "use the global profile",
    /// unless `headphoneOverrideIsNone` is set.
    public var preferredHeadphoneProfileID: String? {
        didSet {
            if preferredHeadphoneProfileID != nil, headphoneOverrideIsNone { headphoneOverrideIsNone = false }
        }
    }
    /// `true` means this device plays without any headphone profile, even when a global one is selected.
    public var headphoneOverrideIsNone: Bool {
        didSet {
            if headphoneOverrideIsNone, preferredHeadphoneProfileID != nil { preferredHeadphoneProfileID = nil }
        }
    }
    /// `nil` uses the global crossfeed setting, `.off` keeps crossfeed off on this device,
    /// any other value is a preset for this device only.
    public var crossfeedOverride: CrossfeedPreset?

    public init(
        deviceUID: String,
        bitPerfectEnabled: Bool = false,
        exclusiveModeEnabled: Bool = false,
        autoSampleRateSwitching: Bool = true,
        dsdOverPCM: Bool = false,
        maxSampleRateHz: Double? = nil,
        preferredHeadphoneProfileID: String? = nil,
        headphoneOverrideIsNone: Bool = false,
        crossfeedOverride: CrossfeedPreset? = nil
    ) {
        self.deviceUID = deviceUID
        self.bitPerfectEnabled = bitPerfectEnabled
        self.exclusiveModeEnabled = exclusiveModeEnabled
        self.autoSampleRateSwitching = autoSampleRateSwitching
        self.dsdOverPCM = dsdOverPCM
        self.maxSampleRateHz = maxSampleRateHz
        self.preferredHeadphoneProfileID = preferredHeadphoneProfileID
        self.headphoneOverrideIsNone = headphoneOverrideIsNone && preferredHeadphoneProfileID == nil
        self.crossfeedOverride = crossfeedOverride
    }

    /// The headphone profile that applies on this device, given the global choice.
    public func resolvedHeadphoneProfileID(global: String?) -> String? {
        if headphoneOverrideIsNone { return nil }
        return preferredHeadphoneProfileID ?? global
    }

    /// The crossfeed preset that applies on this device, given the global choice.
    public func resolvedCrossfeedPreset(global: CrossfeedPreset) -> CrossfeedPreset {
        crossfeedOverride ?? global
    }

    private enum CodingKeys: String, CodingKey {
        case deviceUID
        case bitPerfectEnabled
        case exclusiveModeEnabled
        case autoSampleRateSwitching
        case dsdOverPCM
        case maxSampleRateHz
        case preferredHeadphoneProfileID
        case headphoneOverrideIsNone
        case crossfeedOverride
        /// Written by versions that had no "use global" choice. There `.off` meant "use global".
        case legacyCrossfeedPreset = "crossfeedPreset"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let storedCrossfeed: CrossfeedPreset?
        if let stored = try c.decodeIfPresent(CrossfeedPreset.self, forKey: .crossfeedOverride) {
            storedCrossfeed = stored
        } else {
            let legacy = try c.decodeIfPresent(CrossfeedPreset.self, forKey: .legacyCrossfeedPreset) ?? .off
            storedCrossfeed = legacy == .off ? nil : legacy
        }
        self.init(
            deviceUID: try c.decode(String.self, forKey: .deviceUID),
            bitPerfectEnabled: try c.decodeIfPresent(Bool.self, forKey: .bitPerfectEnabled) ?? false,
            exclusiveModeEnabled: try c.decodeIfPresent(Bool.self, forKey: .exclusiveModeEnabled) ?? false,
            autoSampleRateSwitching: try c.decodeIfPresent(Bool.self, forKey: .autoSampleRateSwitching) ?? true,
            dsdOverPCM: try c.decodeIfPresent(Bool.self, forKey: .dsdOverPCM) ?? false,
            maxSampleRateHz: try c.decodeIfPresent(Double.self, forKey: .maxSampleRateHz),
            preferredHeadphoneProfileID: try c.decodeIfPresent(String.self, forKey: .preferredHeadphoneProfileID),
            headphoneOverrideIsNone: try c.decodeIfPresent(Bool.self, forKey: .headphoneOverrideIsNone) ?? false,
            crossfeedOverride: storedCrossfeed
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(deviceUID, forKey: .deviceUID)
        try c.encode(bitPerfectEnabled, forKey: .bitPerfectEnabled)
        try c.encode(exclusiveModeEnabled, forKey: .exclusiveModeEnabled)
        try c.encode(autoSampleRateSwitching, forKey: .autoSampleRateSwitching)
        try c.encode(dsdOverPCM, forKey: .dsdOverPCM)
        try c.encodeIfPresent(maxSampleRateHz, forKey: .maxSampleRateHz)
        try c.encodeIfPresent(preferredHeadphoneProfileID, forKey: .preferredHeadphoneProfileID)
        try c.encode(headphoneOverrideIsNone, forKey: .headphoneOverrideIsNone)
        try c.encodeIfPresent(crossfeedOverride, forKey: .crossfeedOverride)
        // Older versions require this key, so keep writing it.
        try c.encode(crossfeedOverride ?? .off, forKey: .legacyCrossfeedPreset)
    }
}

public enum SignalQualityBadge: String, Codable, Sendable, Hashable {
    case bitPerfect
    case lossless
    /// Something changes the sound on its way: an effect, the volume, a stereo mix or fewer bits.
    case enhanced
    case resampled
    case lossy
    /// Unchanged as far as the app can see, but the rest of the way (AirPlay) is hidden from it.
    case unconfirmed
}

public struct SignalPathNode: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(stage)-\(title)" }
    public var stage: String
    public var title: String
    public var detail: String
    public var isLosslessStep: Bool

    public init(stage: String, title: String, detail: String, isLosslessStep: Bool = true) {
        self.stage = stage
        self.title = title
        self.detail = detail
        self.isLosslessStep = isLosslessStep
    }
}

public struct SignalPathInfo: Codable, Sendable, Hashable {
    public var badge: SignalQualityBadge
    public var sourceSummary: String
    public var outputSummary: String
    public var isResampling: Bool
    public var isExclusiveMode: Bool
    public var isDoPActive: Bool
    public var nodes: [SignalPathNode]
    /// Only the volume slider stands between this output and `.bitPerfect`, or nothing does.
    public var isBitPerfectAtFullVolume: Bool?

    public init(
        badge: SignalQualityBadge = .lossless,
        sourceSummary: String = "",
        outputSummary: String = "",
        isResampling: Bool = false,
        isExclusiveMode: Bool = false,
        isDoPActive: Bool = false,
        nodes: [SignalPathNode] = [],
        isBitPerfectAtFullVolume: Bool? = nil
    ) {
        self.badge = badge
        self.sourceSummary = sourceSummary
        self.outputSummary = outputSummary
        self.isResampling = isResampling
        self.isExclusiveMode = isExclusiveMode
        self.isDoPActive = isDoPActive
        self.nodes = nodes
        self.isBitPerfectAtFullVolume = isBitPerfectAtFullVolume
    }
}

public enum SleepTimerMode: String, Codable, Sendable, Hashable {
    case off
    case countdown
    case endOfTrack
    case endOfAlbum
}

public struct SleepTimerState: Codable, Sendable, Hashable {
    public var mode: SleepTimerMode
    public var targetDate: Date?
    public var fadeOutSeconds: Double

    public init(mode: SleepTimerMode = .off, targetDate: Date? = nil, fadeOutSeconds: Double = 5.0) {
        self.mode = mode
        self.targetDate = targetDate
        self.fadeOutSeconds = fadeOutSeconds
    }

    public var isActive: Bool { mode != .off }
}


public struct ABLoopState: Codable, Sendable, Hashable {
    public var pointASeconds: Double?
    public var pointBSeconds: Double?

    public init(pointASeconds: Double? = nil, pointBSeconds: Double? = nil) {
        self.pointASeconds = pointASeconds
        self.pointBSeconds = pointBSeconds
    }

    public var isActive: Bool {
        guard let a = pointASeconds, let b = pointBSeconds else { return false }
        return b > a + 0.1
    }
}
