import Foundation

// MARK: - C1: Audio Units Effect Chain Models (All Free)

/// Metadata describing an installed macOS Audio Unit effect component (AUv2 or AUv3).
public struct AudioUnitComponentDescriptor: Codable, Sendable, Hashable, Identifiable {
    public var componentType: UInt32
    public var componentSubType: UInt32
    public var componentManufacturer: UInt32
    public var name: String
    public var manufacturerName: String
    public var versionString: String
    public var isV3: Bool
    public var isOutOfProcessCapable: Bool
    public var isCompatible: Bool
    public var incompatibilityReason: String?
    public var isAvailable: Bool

    public var id: String {
        String(format: "%08x:%08x:%08x", componentType, componentSubType, componentManufacturer)
    }

    public var typeBadge: String {
        isV3 ? "AUv3" : "AUv2"
    }

    public var hostingNote: String {
        if isV3 && isOutOfProcessCapable {
            return String(localized: "Isolated out-of-process AUv3 hosting")
        }
        return String(localized: "In-process legacy AUv2 hosting; failures isolate via automatic bypass")
    }

    public init(
        componentType: UInt32,
        componentSubType: UInt32,
        componentManufacturer: UInt32,
        name: String,
        manufacturerName: String,
        versionString: String = "1.0",
        isV3: Bool = false,
        isOutOfProcessCapable: Bool = false,
        isCompatible: Bool = true,
        incompatibilityReason: String? = nil,
        isAvailable: Bool = true
    ) {
        self.componentType = componentType
        self.componentSubType = componentSubType
        self.componentManufacturer = componentManufacturer
        self.name = name
        self.manufacturerName = manufacturerName
        self.versionString = versionString
        self.isV3 = isV3
        self.isOutOfProcessCapable = isOutOfProcessCapable
        self.isCompatible = isCompatible
        self.incompatibilityReason = incompatibilityReason
        self.isAvailable = isAvailable
    }
}

/// Live operational status for a single slot in the Audio Units effect chain.
public enum AudioUnitPluginStatus: Codable, Sendable, Hashable {
    case active
    case bypassed
    case failed(reason: String)

    public var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    public var failureReason: String? {
        if case .failed(let reason) = self { return reason }
        return nil
    }
}

/// A persisted and live-managed Audio Unit slot inside SonoKeep's ordered effect chain (C1).
public struct AudioUnitChainSlot: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var descriptor: AudioUnitComponentDescriptor
    public var isBypassed: Bool
    public var wetPercent: Double
    public var supportsCompensatedWetDry: Bool
    public var wetDryUnavailableReason: String?
    public var latencySamples: Int
    public var latencySeconds: Double
    public var status: AudioUnitPluginStatus
    public var savedFullStateData: Data?
    public var failureCount: Int

    public init(
        id: UUID = UUID(),
        descriptor: AudioUnitComponentDescriptor,
        isBypassed: Bool = false,
        wetPercent: Double = 100.0,
        supportsCompensatedWetDry: Bool = true,
        wetDryUnavailableReason: String? = nil,
        latencySamples: Int = 0,
        latencySeconds: Double = 0.0,
        status: AudioUnitPluginStatus = .active,
        savedFullStateData: Data? = nil,
        failureCount: Int = 0
    ) {
        self.id = id
        self.descriptor = descriptor
        self.isBypassed = isBypassed
        self.wetPercent = max(0.0, min(100.0, wetPercent))
        self.supportsCompensatedWetDry = supportsCompensatedWetDry
        self.wetDryUnavailableReason = wetDryUnavailableReason
        self.latencySamples = max(0, latencySamples)
        self.latencySeconds = max(0.0, latencySeconds)
        self.status = status
        self.savedFullStateData = savedFullStateData
        self.failureCount = max(0, failureCount)
    }

    /// Restores crashed or repeatedly failing plugins in a safe bypassed state on relaunch (C1 safety contract).
    public func restoredSafelyForLaunch() -> AudioUnitChainSlot {
        var copy = self
        if copy.status.isFailed || copy.failureCount > 0 {
            copy.isBypassed = true
            if !copy.status.isFailed {
                copy.status = .bypassed
            }
        }
        return copy
    }
}

/// Persisted Audio Units effect chain preferences (empty and inactive on first run).
public struct AudioUnitChainPreferences: Codable, Sendable, Hashable {
    public var masterBypass: Bool
    public var slots: [AudioUnitChainSlot]

    public init(masterBypass: Bool = false, slots: [AudioUnitChainSlot] = []) {
        self.masterBypass = masterBypass
        self.slots = slots
    }

    public static let empty = AudioUnitChainPreferences()

    public var activeSlotCount: Int {
        guard !masterBypass else { return 0 }
        return slots.filter { !$0.isBypassed && !$0.status.isFailed }.count
    }

    public var totalLatencySamples: Int {
        guard !masterBypass else { return 0 }
        return slots
            .filter { !$0.isBypassed && !$0.status.isFailed }
            .reduce(0) { $0 + $1.latencySamples }
    }

    public var totalLatencyMilliseconds: Double {
        guard !masterBypass else { return 0 }
        return slots
            .filter { !$0.isBypassed && !$0.status.isFailed }
            .reduce(0.0) { $0 + ($1.latencySeconds * 1000.0) }
    }
}

/// Generic parameter descriptor used when an Audio Unit provides no custom Cocoa/SwiftUI view (C1).
public struct AudioUnitParameterSnapshot: Sendable, Hashable, Identifiable {
    public var address: UInt64
    public var displayName: String
    public var groupName: String
    public var unitLabel: String
    public var minValue: Float
    public var maxValue: Float
    public var currentValue: Float
    public var isWritable: Bool

    public var id: UInt64 { address }

    public init(
        address: UInt64,
        displayName: String,
        groupName: String = "Parameters",
        unitLabel: String = "",
        minValue: Float,
        maxValue: Float,
        currentValue: Float,
        isWritable: Bool = true
    ) {
        self.address = address
        self.displayName = displayName
        self.groupName = groupName
        self.unitLabel = unitLabel
        self.minValue = minValue
        self.maxValue = maxValue
        self.currentValue = currentValue
        self.isWritable = isWritable
    }
}

// MARK: - C2: Per-Device & Per-Genre Auto-EQ Routing Models (All Free)

/// Action taken when an explicit output device matches a Device EQ profile rule (C2).
public enum DeviceEQAction: Codable, Sendable, Hashable {
    case usePreset(String) // EQPreset.id
    case disableEQ
    case deferToGenre

    public var kindTag: String {
        switch self {
        case .usePreset: return "preset"
        case .disableEQ: return "disable"
        case .deferToGenre: return "defer"
        }
    }
}

/// Explicit output-device EQ profile rule (Priority 1 unless set to `deferToGenre`).
public struct DeviceEQProfileRule: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var deviceUID: String
    public var deviceName: String
    public var action: DeviceEQAction

    public init(
        id: UUID = UUID(),
        deviceUID: String,
        deviceName: String,
        action: DeviceEQAction = .deferToGenre
    ) {
        self.id = id
        self.deviceUID = deviceUID
        self.deviceName = deviceName
        self.action = action
    }
}

/// Ordered per-genre EQ rule (Priority 2; for multi-genre tracks, first matching enabled rule in visible order wins).
public struct GenreEQRule: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var genreName: String
    public var presetID: String
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        genreName: String,
        presetID: String,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.genreName = genreName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.presetID = presetID
        self.isEnabled = isEnabled
    }
}

/// Persisted per-device and per-genre Auto-EQ routing rules plus preserved manual fallback preset (C2).
public struct AutoEQRoutingPreferences: Codable, Sendable, Hashable {
    public var deviceRules: [DeviceEQProfileRule]
    public var genreRules: [GenreEQRule]
    public var manualFallbackPresetID: String
    public var manualFallbackEQEnabled: Bool
    /// Master EQ off switch that turns EQ off immediately without deleting rules or overwriting manual preset.
    public var masterRoutingDisabled: Bool

    public init(
        deviceRules: [DeviceEQProfileRule] = [],
        genreRules: [GenreEQRule] = [],
        manualFallbackPresetID: String = "flat",
        manualFallbackEQEnabled: Bool = false,
        masterRoutingDisabled: Bool = false
    ) {
        self.deviceRules = deviceRules
        self.genreRules = genreRules
        self.manualFallbackPresetID = manualFallbackPresetID
        self.manualFallbackEQEnabled = manualFallbackEQEnabled
        self.masterRoutingDisabled = masterRoutingDisabled
    }

    private enum CodingKeys: String, CodingKey {
        case deviceRules
        case genreRules
        case manualFallbackPresetID
        case manualFallbackEQEnabled
        case masterRoutingDisabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.deviceRules = try c.decodeIfPresent([DeviceEQProfileRule].self, forKey: .deviceRules) ?? []
        self.genreRules = try c.decodeIfPresent([GenreEQRule].self, forKey: .genreRules) ?? []
        self.manualFallbackPresetID = try c.decodeIfPresent(String.self, forKey: .manualFallbackPresetID) ?? "flat"
        self.manualFallbackEQEnabled = try c.decodeIfPresent(Bool.self, forKey: .manualFallbackEQEnabled) ?? false
        self.masterRoutingDisabled = try c.decodeIfPresent(Bool.self, forKey: .masterRoutingDisabled) ?? false
    }

    public static let empty = AutoEQRoutingPreferences()
}

/// Resolved Auto-EQ routing decision with pill text and plain-English explanation (C2).
public struct ResolvedAutoEQRoute: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case bypassed(shortReason: String)
        case devicePreset(deviceName: String, presetID: String, presetName: String)
        case deviceDisabled(deviceName: String)
        case genre(genreName: String, presetID: String, presetName: String)
        case manual(presetID: String, presetName: String, eqEnabled: Bool)
    }

    public var source: Source
    public var effectiveEQEnabled: Bool
    public var effectivePresetID: String
    public var pillText: String
    public var explanation: String

    public init(
        source: Source,
        effectiveEQEnabled: Bool,
        effectivePresetID: String,
        pillText: String,
        explanation: String
    ) {
        self.source = source
        self.effectiveEQEnabled = effectiveEQEnabled
        self.effectivePresetID = effectivePresetID
        self.pillText = pillText
        self.explanation = explanation
    }
}

/// Pure deterministic resolver implementing C2 priority order:
/// 1) Explicit device profile (unless `deferToGenre`), 2) First matching enabled genre rule in visible order, 3) Manual preset.
/// Protected outputs (`DSD` / `Exclusive`) bypass EQ cleanly while retaining all configured rules and manual preset.
public enum AutoEQRoutingResolver {
    public static func resolve(
        deviceUID: String?,
        deviceName: String?,
        trackGenres: [String],
        presets: [EQPreset],
        routing: AutoEQRoutingPreferences,
        isProtectedBypassed: Bool,
        protectedShortReason: String? = nil
    ) -> ResolvedAutoEQRoute {
        let presetsByID = Dictionary(presets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let fallbackPreset = presetsByID[routing.manualFallbackPresetID]
            ?? presets.first(where: { $0.id == "flat" })
            ?? EQPreset(id: "flat", name: String(localized: "Flat"), preampDb: 0, graphicGainsDb: Array(repeating: 0, count: 10), parametricBands: [], isBuiltIn: true)

        if isProtectedBypassed {
            let short = protectedShortReason ?? String(localized: "Protected")
            return ResolvedAutoEQRoute(
                source: .bypassed(shortReason: short),
                effectiveEQEnabled: false,
                effectivePresetID: fallbackPreset.id,
                pillText: String(localized: "Bypassed · \(short)"),
                explanation: String(localized: "Equalizer and Auto-EQ routing are bypassed during \(short) output to preserve bit-exact playback. Your device rules, genre rules, and manual preset (\(fallbackPreset.displayName)) remain saved.")
            )
        }

        if routing.masterRoutingDisabled {
            return ResolvedAutoEQRoute(
                source: .manual(presetID: fallbackPreset.id, presetName: fallbackPreset.displayName, eqEnabled: false),
                effectiveEQEnabled: false,
                effectivePresetID: fallbackPreset.id,
                pillText: String(localized: "Equalizer · Off"),
                explanation: String(localized: "Equalizer is switched off. Your device rules, genre rules, and manual preset (\(fallbackPreset.displayName)) remain saved and resume when you turn Equalizer back on.")
            )
        }

        // Priority 1: Explicit output device profile
        if let deviceUID, !deviceUID.isEmpty,
           let rule = routing.deviceRules.first(where: { $0.deviceUID == deviceUID }) {
            let resolvedDeviceName = (deviceName?.isEmpty == false ? deviceName! : rule.deviceName)
            switch rule.action {
            case .usePreset(let presetID):
                if let preset = presetsByID[presetID] {
                    return ResolvedAutoEQRoute(
                        source: .devicePreset(deviceName: resolvedDeviceName, presetID: preset.id, presetName: preset.displayName),
                        effectiveEQEnabled: true,
                        effectivePresetID: preset.id,
                        pillText: String(localized: "Device · \(resolvedDeviceName) · \(preset.displayName)"),
                        explanation: String(localized: "Priority 1: Output device profile for \"\(resolvedDeviceName)\" selected \"\(preset.displayName)\", overriding genre rules and the manual fallback (\(fallbackPreset.displayName)).")
                    )
                }
            case .disableEQ:
                return ResolvedAutoEQRoute(
                    source: .deviceDisabled(deviceName: resolvedDeviceName),
                    effectiveEQEnabled: false,
                    effectivePresetID: fallbackPreset.id,
                    pillText: String(localized: "Device · \(resolvedDeviceName) · Off"),
                    explanation: String(localized: "Priority 1: Output device profile for \"\(resolvedDeviceName)\" explicitly disables EQ for this device. Your manual preset (\(fallbackPreset.displayName)) is preserved.")
                )
            case .deferToGenre:
                break
            }
        }

        // Priority 2: First matching enabled genre rule in visible rule order
        let normalizedTrackGenres = Set(
            trackGenres
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        if !normalizedTrackGenres.isEmpty {
            for rule in routing.genreRules where rule.isEnabled {
                let normRule = rule.genreName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !normRule.isEmpty else { continue }
                if normalizedTrackGenres.contains(normRule),
                   let preset = presetsByID[rule.presetID] {
                    return ResolvedAutoEQRoute(
                        source: .genre(genreName: rule.genreName, presetID: preset.id, presetName: preset.displayName),
                        effectiveEQEnabled: true,
                        effectivePresetID: preset.id,
                        pillText: String(localized: "Genre · \(rule.genreName) · \(preset.displayName)"),
                        explanation: String(localized: "Priority 2: Matched genre rule \"\(rule.genreName)\" (first matching rule in visible order) and applied \"\(preset.displayName)\". Your manual preset (\(fallbackPreset.displayName)) remains untouched.")
                    )
                }
            }
        }

        // Priority 3: Preserved manual fallback preset
        let manualDetail = routing.manualFallbackEQEnabled
            ? String(localized: "Priority 3: No explicit device or genre rule matched. Using your manual preset \"\(fallbackPreset.displayName)\".")
            : String(localized: "Priority 3: No explicit device or genre rule matched. Manual EQ is currently off with saved preset \"\(fallbackPreset.displayName)\".")
        return ResolvedAutoEQRoute(
            source: .manual(presetID: fallbackPreset.id, presetName: fallbackPreset.displayName, eqEnabled: routing.manualFallbackEQEnabled),
            effectiveEQEnabled: routing.manualFallbackEQEnabled,
            effectivePresetID: fallbackPreset.id,
            pillText: String(localized: "Manual · \(fallbackPreset.displayName)"),
            explanation: manualDetail
        )
    }
}

// MARK: - C3: Raw Tag Inspector Models (All Free)

/// Container format detected by inspecting raw file bytes directly on disk (never reconstructed from `Track`).
public enum RawTagContainerKind: String, Codable, Sendable, Hashable {
    case id3v24
    case id3v23
    case id3v22
    case vorbisFLAC
    case vorbisOgg
    case mp4
    case apev2
    case riffInfo
    case id3v1
    case unsupported

    public var displayName: String {
        switch self {
        case .id3v24: return "ID3v2.4"
        case .id3v23: return "ID3v2.3"
        case .id3v22: return "ID3v2.2"
        case .vorbisFLAC: return String(localized: "FLAC Vorbis Comment")
        case .vorbisOgg: return String(localized: "Ogg Vorbis Comment")
        case .mp4: return "MP4 ilst"
        case .apev2: return "APEv2"
        case .riffInfo: return String(localized: "RIFF INFO")
        case .id3v1: return "ID3v1"
        case .unsupported: return String(localized: "Unsupported")
        }
    }

    /// Formats with verified byte-preserving raw-frame round-trip write support.
    public var supportsSafeRawRoundTrip: Bool {
        switch self {
        case .vorbisFLAC, .vorbisOgg, .id3v24, .id3v23, .mp4, .apev2:
            return true
        case .id3v22, .riffInfo, .id3v1, .unsupported:
            return false
        }
    }
}

/// Single raw metadata frame/atom/comment read verbatim from an audio file container (C3).
public struct RawTagInspectorFrame: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var container: RawTagContainerKind
    public var containerVersionLabel: String
    public var frameIdentifier: String
    public var meaning: String
    public var occurrenceIndex: Int
    public var duplicateCount: Int
    public var rawValue: String
    public var descriptionKey: String?
    public var languageCode: String?
    public var encodingLabel: String
    public var binaryPayloadByteCount: Int
    public var binarySHA256: String?
    public var isBinaryOpaque: Bool
    public var isEditable: Bool
    public var editRestrictionReason: String?

    public init(
        id: UUID = UUID(),
        container: RawTagContainerKind,
        containerVersionLabel: String,
        frameIdentifier: String,
        meaning: String,
        occurrenceIndex: Int = 1,
        duplicateCount: Int = 1,
        rawValue: String,
        descriptionKey: String? = nil,
        languageCode: String? = nil,
        encodingLabel: String,
        binaryPayloadByteCount: Int,
        binarySHA256: String? = nil,
        isBinaryOpaque: Bool = false,
        isEditable: Bool = false,
        editRestrictionReason: String? = nil
    ) {
        self.id = id
        self.container = container
        self.containerVersionLabel = containerVersionLabel
        self.frameIdentifier = frameIdentifier
        self.meaning = meaning
        self.occurrenceIndex = max(1, occurrenceIndex)
        self.duplicateCount = max(1, duplicateCount)
        self.rawValue = rawValue
        self.descriptionKey = descriptionKey
        self.languageCode = languageCode
        self.encodingLabel = encodingLabel
        self.binaryPayloadByteCount = max(0, binaryPayloadByteCount)
        self.binarySHA256 = binarySHA256
        self.isBinaryOpaque = isBinaryOpaque
        self.isEditable = isEditable
        self.editRestrictionReason = editRestrictionReason
    }

    public var displayIdentifierWithOccurrence: String {
        if let desc = descriptionKey, !desc.isEmpty {
            let base = "\(frameIdentifier) [\(desc)]"
            return duplicateCount > 1 ? "\(base) (#\(occurrenceIndex))" : base
        }
        return duplicateCount > 1 ? "\(frameIdentifier) (#\(occurrenceIndex))" : frameIdentifier
    }

    public var formattedPayloadSize: String {
        if binaryPayloadByteCount >= 1_048_576 {
            return String(format: "%.1f MB", Double(binaryPayloadByteCount) / 1_048_576.0)
        }
        if binaryPayloadByteCount >= 1_024 {
            return String(format: "%.1f KB", Double(binaryPayloadByteCount) / 1_024.0)
        }
        return "\(binaryPayloadByteCount) B"
    }
}

/// Explicit staged raw-tag mutation reviewed before writing in Safe Tag Writing mode (C3).
public struct RawTagStagedChange: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable, Hashable {
        case modify
        case add
        case delete
    }

    public var id: UUID
    public var kind: Kind
    public var targetFrameID: UUID?
    public var frameIdentifier: String
    public var occurrenceIndex: Int
    public var descriptionKey: String?
    public var beforeValue: String?
    public var afterValue: String?

    public init(
        id: UUID = UUID(),
        kind: Kind,
        targetFrameID: UUID? = nil,
        frameIdentifier: String,
        occurrenceIndex: Int = 1,
        descriptionKey: String? = nil,
        beforeValue: String? = nil,
        afterValue: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.targetFrameID = targetFrameID
        self.frameIdentifier = frameIdentifier
        self.occurrenceIndex = max(1, occurrenceIndex)
        self.descriptionKey = descriptionKey
        self.beforeValue = beforeValue
        self.afterValue = afterValue
    }
}

/// Complete binary raw-frame inspection result for one file on disk (C3).
public struct RawTagInspectionReport: Codable, Sendable, Hashable {
    public var filePath: String
    public var containerKind: RawTagContainerKind
    public var containerSummary: String
    public var frames: [RawTagInspectorFrame]
    public var canEditInSafeMode: Bool
    public var readOnlyReason: String?
    /// Exact frame-array insertion index for appended FLAC Vorbis comments (handles empty VORBIS_COMMENT blocks after PICTURE).
    public var flacVorbisCommentInsertionFrameIndex: Int?

    public init(
        filePath: String,
        containerKind: RawTagContainerKind,
        containerSummary: String,
        frames: [RawTagInspectorFrame],
        canEditInSafeMode: Bool,
        readOnlyReason: String? = nil,
        flacVorbisCommentInsertionFrameIndex: Int? = nil
    ) {
        self.filePath = filePath
        self.containerKind = containerKind
        self.containerSummary = containerSummary
        self.frames = frames
        self.canEditInSafeMode = canEditInSafeMode
        self.readOnlyReason = readOnlyReason
        self.flacVorbisCommentInsertionFrameIndex = flacVorbisCommentInsertionFrameIndex
    }

    /// Exports a clean plain-text / TSV inspection report safe in Read-Only mode.
    public func exportTextReport() -> String {
        var lines: [String] = [
            "File: \(filePath)",
            "Container: \(containerSummary)",
            "Frames: \(frames.count)",
            "Mode: \(canEditInSafeMode ? "Safe Raw Round-Trip Supported" : (readOnlyReason ?? "Read-Only"))",
            "",
            "Frame\tOccurrence\tMeaning\tEncoding\tBytes\tRaw Value"
        ]
        for frame in frames {
            let escapedVal = frame.rawValue
                .replacingOccurrences(of: "\t", with: " ")
                .replacingOccurrences(of: "\n", with: "\\n")
            lines.append("\(frame.frameIdentifier)\t\(frame.occurrenceIndex)/\(frame.duplicateCount)\t\(frame.meaning)\t\(frame.encodingLabel)\t\(frame.binaryPayloadByteCount)\t\(escapedVal)")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - C4: Multi-Library Switcher Models (All Free)

/// Entry in SonoKeep's app-wide library catalog (`libraries.json`) for C4 Multi-Library Switching.
public struct LibraryCatalogEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var directoryPath: String
    public var trackCount: Int
    public var lastOpenedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        directoryPath: String,
        trackCount: Int = 0,
        lastOpenedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.directoryPath = directoryPath
        self.trackCount = max(0, trackCount)
        self.lastOpenedAt = lastOpenedAt
    }

    /// Compact tilde-abbreviated path suitable for the 560 pt Library Manager sheet.
    public var abbreviatedPath: String {
        (directoryPath as NSString).abbreviatingWithTildeInPath
    }

    public var databaseFileURL: URL {
        URL(fileURLWithPath: directoryPath, isDirectory: true).appendingPathComponent("library.sqlite")
    }
}

/// App-wide catalog persisted outside individual library directories so libraries remain isolated (C4).
public struct LibraryCatalogDocument: Codable, Sendable, Hashable {
    public var version: Int
    public var activeLibraryID: UUID
    public var entries: [LibraryCatalogEntry]

    public init(version: Int = 1, activeLibraryID: UUID, entries: [LibraryCatalogEntry]) {
        self.version = version
        self.activeLibraryID = activeLibraryID
        self.entries = entries
    }
}

/// Result of pre-switch validation checks (steps 1-4 of C4 switching sequence).
public struct LibrarySwitchPrecheck: Equatable, Sendable {
    public var destination: LibraryCatalogEntry
    public var validationError: String?
    public var hasUnsavedEdits: Bool
    public var activeOperations: [String]
    public var isPlaybackActive: Bool

    public init(
        destination: LibraryCatalogEntry,
        validationError: String? = nil,
        hasUnsavedEdits: Bool = false,
        activeOperations: [String] = [],
        isPlaybackActive: Bool = false
    ) {
        self.destination = destination
        self.validationError = validationError
        self.hasUnsavedEdits = hasUnsavedEdits
        self.activeOperations = activeOperations
        self.isPlaybackActive = isPlaybackActive
    }

    public var canSwitchImmediately: Bool {
        validationError == nil && !hasUnsavedEdits && activeOperations.isEmpty && !isPlaybackActive
    }
}

/// Outcome of a library switch attempt, including rollback confirmation if opening failed (C4).
public struct LibrarySwitchOutcome: Equatable, Sendable {
    public var succeeded: Bool
    public var activeLibrary: LibraryCatalogEntry
    public var rolledBackToPrevious: Bool
    public var errorMessage: String?

    public init(
        succeeded: Bool,
        activeLibrary: LibraryCatalogEntry,
        rolledBackToPrevious: Bool = false,
        errorMessage: String? = nil
    ) {
        self.succeeded = succeeded
        self.activeLibrary = activeLibrary
        self.rolledBackToPrevious = rolledBackToPrevious
        self.errorMessage = errorMessage
    }
}
