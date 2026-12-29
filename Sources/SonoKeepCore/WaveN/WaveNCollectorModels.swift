import Foundation

// MARK: - Timestamped Track Marginalia

/// Editorial category for timestamped listening notes attached to a track.
public enum MarginaliaCategory: String, Codable, CaseIterable, Sendable, Hashable {
    case listening
    case mastering
    case scoreCue
    case bookletAnchor
}

/// A timestamped listening/mastering/score note anchored to a specific moment in a track (and optional PDF booklet page).
public struct TrackMarginalia: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var trackID: UUID
    public var timestampSeconds: Double
    public var note: String
    public var category: MarginaliaCategory
    public var bookletPageIndex: Int?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        trackID: UUID,
        timestampSeconds: Double,
        note: String,
        category: MarginaliaCategory = .listening,
        bookletPageIndex: Int? = nil,
        createdAt: Date = Date(),
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.trackID = trackID
        self.timestampSeconds = max(0.0, timestampSeconds.isFinite ? timestampSeconds : 0.0)
        self.note = note
        self.category = category
        self.bookletPageIndex = bookletPageIndex.map { max(0, $0) }
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case trackID
        case timestampSeconds
        case note
        case category
        case bookletPageIndex
        case createdAt
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(UUID.self, forKey: .id),
            trackID: try c.decode(UUID.self, forKey: .trackID),
            timestampSeconds: try c.decode(Double.self, forKey: .timestampSeconds),
            note: try c.decode(String.self, forKey: .note),
            category: try c.decodeIfPresent(MarginaliaCategory.self, forKey: .category) ?? .listening,
            bookletPageIndex: try c.decodeIfPresent(Int.self, forKey: .bookletPageIndex),
            createdAt: try c.decode(Date.self, forKey: .createdAt),
            updatedAt: try c.decodeIfPresent(Date.self, forKey: .updatedAt)
        )
    }
}

/// Zero-lock-in Markdown and JSON exporters for track marginalia.
public enum MarginaliaExporter: Sendable {
    private struct ExportDocument: Codable {
        let trackID: UUID
        let title: String
        let artist: String
        let album: String
        let exportedAt: Date
        let items: [TrackMarginalia]
    }

    public static func markdown(track: Track, items: [TrackMarginalia]) -> String {
        let sorted = sortItems(items)
        var lines: [String] = []
        let title = track.displayTitle
        let artist = track.artistDisplay.isEmpty ? "Unknown Artist" : track.artistDisplay
        lines.append("# \(title) — \(artist)")
        if !track.album.isEmpty {
            lines.append("*\(track.album)*")
        }
        lines.append("")

        if sorted.isEmpty {
            lines.append("_No marginalia notes recorded._")
            return lines.joined(separator: "\n")
        }

        for item in sorted {
            let ts = formatTimestamp(item.timestampSeconds)
            let badge = categoryLabel(item.category)
            let pageSuffix: String
            if let page = item.bookletPageIndex {
                pageSuffix = " (Booklet p. \(page + 1))"
            } else {
                pageSuffix = ""
            }
            lines.append("- **[\(ts)]** `\(badge)`\(pageSuffix) — \(item.note)")
        }
        return lines.joined(separator: "\n")
    }

    public static func jsonData(track: Track, items: [TrackMarginalia]) throws -> Data {
        let sorted = sortItems(items)
        let doc = ExportDocument(
            trackID: track.id,
            title: track.displayTitle,
            artist: track.artistDisplay,
            album: track.album,
            exportedAt: Date(),
            items: sorted
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(doc)
    }

    private static func sortItems(_ items: [TrackMarginalia]) -> [TrackMarginalia] {
        items.sorted { lhs, rhs in
            if lhs.timestampSeconds != rhs.timestampSeconds {
                return lhs.timestampSeconds < rhs.timestampSeconds
            }
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt < rhs.createdAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private static func formatTimestamp(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0.0 else {
            return "00:00"
        }
        let floored = seconds.rounded(.down)
        guard floored.isFinite, floored > 0.0 else {
            return "00:00"
        }
        let clamped = min(floored, 1e12)
        let total = max(0, Int(clamped))
        let h = total / 3_600
        let m = (total % 3_600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    private static func categoryLabel(_ category: MarginaliaCategory) -> String {
        switch category {
        case .listening: return String(localized: "Listening")
        case .mastering: return String(localized: "Mastering")
        case .scoreCue: return String(localized: "Score Cue")
        case .bookletAnchor: return String(localized: "Booklet Anchor")
        }
    }
}

// MARK: - Vault Integrity Ledger

/// Outcome recorded for an archival integrity check of a track on disk.
public enum VaultVerificationStatus: String, Codable, CaseIterable, Sendable, Hashable {
    /// The file decodes without errors and its audio matches the last good check, if there was one.
    case verified
    /// The file does not decode cleanly, or its audio is not the audio recorded at the last good check.
    case mismatch
    case missing
    case unverified
}

/// Immutable audit row stored in `vault_integrity_ledger` tracking file SHA-256 and decoded PCM SHA-256.
/// `flacMD5Valid` stays nil in new rows: no check compares the FLAC MD5 yet.
public struct VaultLedgerEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var trackID: UUID
    public var filePath: String
    public var verifiedAt: Date
    public var flacMD5Valid: Bool?
    public var sha256Hex: String?
    public var decodedPCMSHA256: String?
    public var status: VaultVerificationStatus
    public var detail: String?

    public init(
        id: UUID = UUID(),
        trackID: UUID,
        filePath: String,
        verifiedAt: Date = Date(),
        flacMD5Valid: Bool? = nil,
        sha256Hex: String? = nil,
        decodedPCMSHA256: String? = nil,
        status: VaultVerificationStatus = .unverified,
        detail: String? = nil
    ) {
        self.id = id
        self.trackID = trackID
        self.filePath = filePath
        self.verifiedAt = verifiedAt
        self.flacMD5Valid = flacMD5Valid
        self.sha256Hex = sha256Hex
        self.decodedPCMSHA256 = decodedPCMSHA256
        self.status = status
        self.detail = detail
    }
}

// MARK: - Travel Vault Budget Planner

/// Storage budget policy prioritizing pinned lossless favorites first, then fitting remaining library tracks
/// via transcoded tail bitrate within `targetBudgetBytes`.
public struct TravelVaultBudgetPolicy: Codable, Sendable, Hashable {
    public var isEnabled: Bool
    public var targetBudgetBytes: Int64
    public var pinnedTrackIDs: Set<UUID>
    public var pinnedAlbumKeys: Set<String>
    public var tailTranscodeBitrateKbps: Int

    public init(
        isEnabled: Bool = false,
        targetBudgetBytes: Int64 = 32_000_000_000,
        pinnedTrackIDs: Set<UUID> = [],
        pinnedAlbumKeys: Set<String> = [],
        tailTranscodeBitrateKbps: Int = 192
    ) {
        self.isEnabled = isEnabled
        self.targetBudgetBytes = max(0, targetBudgetBytes)
        self.pinnedTrackIDs = pinnedTrackIDs
        self.pinnedAlbumKeys = pinnedAlbumKeys
        self.tailTranscodeBitrateKbps = max(64, min(512, tailTranscodeBitrateKbps))
    }
}

/// Deterministic output of `TravelVaultPlanner.plan(tracks:policy:)`.
public struct TravelVaultPlan: Sendable, Hashable {
    public var pinnedLosslessTrackIDs: [UUID]
    public var tailTranscodeTrackIDs: [UUID]
    public var excludedTrackIDs: [UUID]
    public var pinnedBytes: Int64
    public var estimatedTailBytes: Int64
    public var totalEstimatedBytes: Int64
    public var fitsBudget: Bool
    public var shortfallBytes: Int64

    public init(
        pinnedLosslessTrackIDs: [UUID],
        tailTranscodeTrackIDs: [UUID],
        excludedTrackIDs: [UUID],
        pinnedBytes: Int64,
        estimatedTailBytes: Int64,
        totalEstimatedBytes: Int64,
        fitsBudget: Bool,
        shortfallBytes: Int64
    ) {
        self.pinnedLosslessTrackIDs = pinnedLosslessTrackIDs
        self.tailTranscodeTrackIDs = tailTranscodeTrackIDs
        self.excludedTrackIDs = excludedTrackIDs
        self.pinnedBytes = pinnedBytes
        self.estimatedTailBytes = estimatedTailBytes
        self.totalEstimatedBytes = totalEstimatedBytes
        self.fitsBudget = fitsBudget
        self.shortfallBytes = shortfallBytes
    }
}

/// Pure, deterministic planner allocating storage across pinned lossless tracks and transcoded tail tracks.
public enum TravelVaultPlanner: Sendable {
    /// Canonical album key matching `AlbumGrouper` normalization (`"<artist>|<album>"`).
    public static func canonicalAlbumKey(for track: Track) -> String {
        let baseAlbum = AlbumGrouper.stripDiscSuffix(from: track.album).baseTitle
        let albumNorm = AlbumGrouper.normalizeGroupingToken(baseAlbum.isEmpty ? "Unknown Album" : baseAlbum)
        let artistRaw = track.albumArtistDisplay
        let artistNorm = AlbumGrouper.normalizeGroupingToken(artistRaw.isEmpty ? "Unknown Artist" : artistRaw)
        return "\(artistNorm)|\(albumNorm)"
    }

    public static func plan(tracks: [Track], policy: TravelVaultBudgetPolicy) -> TravelVaultPlan {
        let budget = max(Int64(0), policy.targetBudgetBytes)
        let bitrateBps = Double(max(64, min(512, policy.tailTranscodeBitrateKbps))) * 1_000.0

        let normalizedPinnedAlbums: Set<String> = Set(
            policy.pinnedAlbumKeys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        )

        var pinnedIDs: [UUID] = []
        var unpinnedTracks: [Track] = []
        var pinnedBytes: Int64 = 0

        for track in tracks {
            let isPinnedTrack = policy.pinnedTrackIDs.contains(track.id)
            let isPinnedAlbum: Bool
            if normalizedPinnedAlbums.isEmpty {
                isPinnedAlbum = false
            } else {
                let canonKey = canonicalAlbumKey(for: track).lowercased()
                let rawKey = "\(track.albumArtistDisplay.lowercased())|\(track.album.lowercased())"
                let albumOnly = track.album.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                isPinnedAlbum = normalizedPinnedAlbums.contains(canonKey)
                    || normalizedPinnedAlbums.contains(rawKey)
                    || (!albumOnly.isEmpty && normalizedPinnedAlbums.contains(albumOnly))
            }

            if isPinnedTrack || isPinnedAlbum {
                pinnedIDs.append(track.id)
                pinnedBytes = saturatingAdd(pinnedBytes, max(Int64(0), track.fileSize))
            } else {
                unpinnedTracks.append(track)
            }
        }

        let remainingBudget = pinnedBytes <= budget ? (budget - pinnedBytes) : 0
        var tailIDs: [UUID] = []
        var excludedIDs: [UUID] = []
        var estimatedTailBytes: Int64 = 0

        for track in unpinnedTracks {
            let rawDuration = track.effectiveDurationSeconds
            let duration = (rawDuration.isFinite && rawDuration > 0.0) ? rawDuration : 0.0
            let estimatedBytes: Int64
            if duration > 0.0 {
                let rawBytes = (duration * bitrateBps / 8.0).rounded()
                let maxSafeBytes = Double(Int64.max / 2)
                if !rawBytes.isFinite || rawBytes >= maxSafeBytes {
                    estimatedBytes = Int64.max / 2
                } else {
                    // A song that is already smaller than the chosen bitrate stays as it is.
                    let smaller = max(Int64(0), Int64(rawBytes))
                    estimatedBytes = track.fileSize > 0 ? min(smaller, track.fileSize) : smaller
                }
            } else {
                estimatedBytes = max(Int64(0), track.fileSize)
            }

            if pinnedBytes <= budget && estimatedBytes <= (remainingBudget - estimatedTailBytes) {
                tailIDs.append(track.id)
                estimatedTailBytes = saturatingAdd(estimatedTailBytes, estimatedBytes)
            } else {
                excludedIDs.append(track.id)
            }
        }

        let totalEstimatedBytes = saturatingAdd(pinnedBytes, estimatedTailBytes)
        let fitsBudget = totalEstimatedBytes <= budget
        let shortfallBytes = totalEstimatedBytes > budget ? (totalEstimatedBytes - budget) : 0

        return TravelVaultPlan(
            pinnedLosslessTrackIDs: pinnedIDs,
            tailTranscodeTrackIDs: tailIDs,
            excludedTrackIDs: excludedIDs,
            pinnedBytes: pinnedBytes,
            estimatedTailBytes: estimatedTailBytes,
            totalEstimatedBytes: totalEstimatedBytes,
            fitsBudget: fitsBudget,
            shortfallBytes: shortfallBytes
        )
    }

    private static func saturatingAdd(_ a: Int64, _ b: Int64) -> Int64 {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? Int64.max : sum
    }
}

// MARK: - StudioLink Remote Control, Metering & Handoff

/// Output audio device advertised by the Mac host to StudioLink companions.
public struct StudioLinkOutputDevice: Codable, Sendable, Hashable, Identifiable {
    public var id: String { uid }
    public var uid: String
    public var name: String
    public var isActive: Bool

    public init(uid: String, name: String, isActive: Bool = false) {
        self.uid = uid
        self.name = name
        self.isActive = isActive
    }
}

/// Explicit acknowledgement returned by a StudioLink host for control and handoff requests.
public struct StudioLinkControlAck: Codable, Sendable, Hashable {
    public var accepted: Bool
    public var errorMessage: String?
    public var activeTrackID: UUID?

    public init(accepted: Bool, errorMessage: String? = nil, activeTrackID: UUID? = nil) {
        self.accepted = accepted
        self.errorMessage = errorMessage
        self.activeTrackID = activeTrackID
    }
}

/// Live audio telemetry and now-playing snapshot streamed from Mac host to paired StudioLink companion.
public struct StudioLinkMeterPayload: Codable, Sendable, Hashable {
    public var leftRMSdBFS: Double
    public var rightRMSdBFS: Double
    public var leftPeakdBFS: Double
    public var rightPeakdBFS: Double
    public var momentaryLUFS: Double
    public var shortTermLUFS: Double
    public var integratedLUFS: Double
    public var correlation: Double
    public var clippedSampleCount: Int
    public var sampleRateHz: Double
    public var bitDepth: Int
    public var outputDeviceName: String
    public var isBitPerfect: Bool
    public var trackTitle: String
    public var artistName: String
    public var albumName: String
    public var currentTimeSeconds: Double
    public var durationSeconds: Double
    public var isPlaying: Bool
    public var updatedAt: Date
    public var availableOutputs: [StudioLinkOutputDevice]
    public var currentOutputUID: String?
    public var isEQBypassed: Bool
    public var volumeLinear: Double
    public var controlAck: StudioLinkControlAck?

    public init(
        leftRMSdBFS: Double = -120.0,
        rightRMSdBFS: Double = -120.0,
        leftPeakdBFS: Double = -120.0,
        rightPeakdBFS: Double = -120.0,
        momentaryLUFS: Double = -70.0,
        shortTermLUFS: Double = -70.0,
        integratedLUFS: Double = -70.0,
        correlation: Double = 1.0,
        clippedSampleCount: Int = 0,
        sampleRateHz: Double = 44_100.0,
        bitDepth: Int = 16,
        outputDeviceName: String = "",
        isBitPerfect: Bool = false,
        trackTitle: String = "",
        artistName: String = "",
        albumName: String = "",
        currentTimeSeconds: Double = 0.0,
        durationSeconds: Double = 0.0,
        isPlaying: Bool = false,
        updatedAt: Date = Date(),
        availableOutputs: [StudioLinkOutputDevice] = [],
        currentOutputUID: String? = nil,
        isEQBypassed: Bool = false,
        volumeLinear: Double = 1.0,
        controlAck: StudioLinkControlAck? = nil
    ) {
        self.leftRMSdBFS = leftRMSdBFS.isFinite ? leftRMSdBFS : -120.0
        self.rightRMSdBFS = rightRMSdBFS.isFinite ? rightRMSdBFS : -120.0
        self.leftPeakdBFS = leftPeakdBFS.isFinite ? leftPeakdBFS : -120.0
        self.rightPeakdBFS = rightPeakdBFS.isFinite ? rightPeakdBFS : -120.0
        self.momentaryLUFS = momentaryLUFS.isFinite ? momentaryLUFS : -70.0
        self.shortTermLUFS = shortTermLUFS.isFinite ? shortTermLUFS : -70.0
        self.integratedLUFS = integratedLUFS.isFinite ? integratedLUFS : -70.0
        self.correlation = correlation.isFinite ? max(-1.0, min(1.0, correlation)) : 1.0
        self.clippedSampleCount = max(0, clippedSampleCount)
        self.sampleRateHz = (sampleRateHz.isFinite && sampleRateHz > 0.0) ? sampleRateHz : 44_100.0
        self.bitDepth = max(0, bitDepth)
        self.outputDeviceName = outputDeviceName
        self.isBitPerfect = isBitPerfect
        self.trackTitle = trackTitle
        self.artistName = artistName
        self.albumName = albumName
        self.currentTimeSeconds = (currentTimeSeconds.isFinite && currentTimeSeconds >= 0.0) ? currentTimeSeconds : 0.0
        self.durationSeconds = (durationSeconds.isFinite && durationSeconds >= 0.0) ? durationSeconds : 0.0
        self.isPlaying = isPlaying
        self.updatedAt = updatedAt
        self.availableOutputs = availableOutputs
        self.currentOutputUID = currentOutputUID
        self.isEQBypassed = isEQBypassed
        self.volumeLinear = volumeLinear.isFinite ? max(0.0, min(1.0, volumeLinear)) : 1.0
        self.controlAck = controlAck
    }

    private enum CodingKeys: String, CodingKey {
        case leftRMSdBFS
        case rightRMSdBFS
        case leftPeakdBFS
        case rightPeakdBFS
        case momentaryLUFS
        case shortTermLUFS
        case integratedLUFS
        case correlation
        case clippedSampleCount
        case sampleRateHz
        case bitDepth
        case outputDeviceName
        case isBitPerfect
        case trackTitle
        case artistName
        case albumName
        case currentTimeSeconds
        case durationSeconds
        case isPlaying
        case updatedAt
        case availableOutputs
        case currentOutputUID
        case isEQBypassed
        case volumeLinear
        case controlAck
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            leftRMSdBFS: try c.decodeIfPresent(Double.self, forKey: .leftRMSdBFS) ?? -120.0,
            rightRMSdBFS: try c.decodeIfPresent(Double.self, forKey: .rightRMSdBFS) ?? -120.0,
            leftPeakdBFS: try c.decodeIfPresent(Double.self, forKey: .leftPeakdBFS) ?? -120.0,
            rightPeakdBFS: try c.decodeIfPresent(Double.self, forKey: .rightPeakdBFS) ?? -120.0,
            momentaryLUFS: try c.decodeIfPresent(Double.self, forKey: .momentaryLUFS) ?? -70.0,
            shortTermLUFS: try c.decodeIfPresent(Double.self, forKey: .shortTermLUFS) ?? -70.0,
            integratedLUFS: try c.decodeIfPresent(Double.self, forKey: .integratedLUFS) ?? -70.0,
            correlation: try c.decodeIfPresent(Double.self, forKey: .correlation) ?? 1.0,
            clippedSampleCount: try c.decodeIfPresent(Int.self, forKey: .clippedSampleCount) ?? 0,
            sampleRateHz: try c.decodeIfPresent(Double.self, forKey: .sampleRateHz) ?? 44_100.0,
            bitDepth: try c.decodeIfPresent(Int.self, forKey: .bitDepth) ?? 16,
            outputDeviceName: try c.decodeIfPresent(String.self, forKey: .outputDeviceName) ?? "",
            isBitPerfect: try c.decodeIfPresent(Bool.self, forKey: .isBitPerfect) ?? false,
            trackTitle: try c.decodeIfPresent(String.self, forKey: .trackTitle) ?? "",
            artistName: try c.decodeIfPresent(String.self, forKey: .artistName) ?? "",
            albumName: try c.decodeIfPresent(String.self, forKey: .albumName) ?? "",
            currentTimeSeconds: try c.decodeIfPresent(Double.self, forKey: .currentTimeSeconds) ?? 0.0,
            durationSeconds: try c.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? 0.0,
            isPlaying: try c.decodeIfPresent(Bool.self, forKey: .isPlaying) ?? false,
            updatedAt: try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date(timeIntervalSince1970: 0),
            availableOutputs: try c.decodeIfPresent([StudioLinkOutputDevice].self, forKey: .availableOutputs) ?? [],
            currentOutputUID: try c.decodeIfPresent(String.self, forKey: .currentOutputUID),
            isEQBypassed: try c.decodeIfPresent(Bool.self, forKey: .isEQBypassed) ?? false,
            volumeLinear: try c.decodeIfPresent(Double.self, forKey: .volumeLinear) ?? 1.0,
            controlAck: try c.decodeIfPresent(StudioLinkControlAck.self, forKey: .controlAck)
        )
    }
}

/// Remote transport, volume, output device, EQ bypass, and handoff command sent over StudioLink.
public struct StudioLinkControlCommand: Codable, Sendable, Hashable {
    public enum Action: String, Codable, CaseIterable, Sendable, Hashable {
        case play
        case pause
        case togglePlayPause
        case next
        case previous
        case stop
        case seek
        case setVolume
        case selectOutputDevice
        case toggleEQBypass
        case requestHandoff
    }

    public var action: Action
    public var doubleValue: Double?
    public var stringValue: String?

    public init(
        action: Action,
        doubleValue: Double? = nil,
        stringValue: String? = nil
    ) {
        self.action = action
        self.doubleValue = doubleValue
        self.stringValue = stringValue
    }
}

/// Cross-device playback handoff state (queue order, index, playhead, and optional active album session).
public struct StudioLinkHandoffPayload: Codable, Sendable, Hashable {
    public var originDeviceName: String
    public var queueTrackIDs: [UUID]
    public var currentIndex: Int
    public var positionSeconds: Double
    public var isPlaying: Bool
    public var albumSessionAlbumKey: String?
    public var capturedAt: Date
    public var controlAck: StudioLinkControlAck?

    public init(
        originDeviceName: String = "",
        queueTrackIDs: [UUID] = [],
        currentIndex: Int = 0,
        positionSeconds: Double = 0.0,
        isPlaying: Bool = false,
        albumSessionAlbumKey: String? = nil,
        capturedAt: Date = Date(),
        controlAck: StudioLinkControlAck? = nil
    ) {
        self.originDeviceName = originDeviceName
        self.queueTrackIDs = queueTrackIDs
        self.currentIndex = max(0, currentIndex)
        self.positionSeconds = max(0.0, positionSeconds.isFinite ? positionSeconds : 0.0)
        self.isPlaying = isPlaying
        self.albumSessionAlbumKey = albumSessionAlbumKey
        self.capturedAt = capturedAt
        self.controlAck = controlAck
    }

    private enum CodingKeys: String, CodingKey {
        case originDeviceName
        case queueTrackIDs
        case currentIndex
        case positionSeconds
        case isPlaying
        case albumSessionAlbumKey
        case capturedAt
        case controlAck
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.originDeviceName = try c.decode(String.self, forKey: .originDeviceName)
        self.queueTrackIDs = try c.decode([UUID].self, forKey: .queueTrackIDs)
        self.currentIndex = max(0, try c.decode(Int.self, forKey: .currentIndex))
        let pos = try c.decode(Double.self, forKey: .positionSeconds)
        self.positionSeconds = max(0.0, pos.isFinite ? pos : 0.0)
        self.isPlaying = try c.decode(Bool.self, forKey: .isPlaying)
        self.albumSessionAlbumKey = try c.decodeIfPresent(String.self, forKey: .albumSessionAlbumKey)
        self.capturedAt = try c.decode(Date.self, forKey: .capturedAt)
        self.controlAck = try c.decodeIfPresent(StudioLinkControlAck.self, forKey: .controlAck)
    }
}

// MARK: - SKS3 Collector Sidecar Sync Bundle

/// Deletion tombstone propagated across SKS3 sidecar sync peers so deleted records never resurrect.
public struct SidecarTombstone: Codable, Sendable, Hashable {
    public var entityKind: String
    public var entityID: String
    public var deletedAt: Date
    public var trackID: UUID?
    public var albumKey: String?

    public init(
        entityKind: String,
        entityID: String,
        deletedAt: Date = Date(),
        trackID: UUID? = nil,
        albumKey: String? = nil
    ) {
        self.entityKind = entityKind
        self.entityID = entityID
        self.deletedAt = deletedAt
        self.trackID = trackID
        self.albumKey = albumKey
    }

    private enum CodingKeys: String, CodingKey {
        case entityKind
        case entityID
        case deletedAt
        case trackID
        case albumKey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.entityKind = try c.decode(String.self, forKey: .entityKind)
        self.entityID = try c.decode(String.self, forKey: .entityID)
        self.deletedAt = try c.decode(Date.self, forKey: .deletedAt)
        self.trackID = try c.decodeIfPresent(UUID.self, forKey: .trackID)
        self.albumKey = try c.decodeIfPresent(String.self, forKey: .albumKey)
    }
}

/// Backward-compatible collector sidecar synchronization envelope exchanged via `SyncMessageType.sidecarSync`.
/// Every collection defaults to empty on decode so older or partial peers interoperate seamlessly.
public struct SKS3SidecarBundle: Codable, Sendable, Hashable {
    public var originDeviceID: String
    public var playEvents: [PlayEventRecord]
    public var albumNotes: [AlbumNoteRecord]
    public var physicalEditions: [PhysicalEdition]
    public var physicalEditionLinks: [PhysicalEditionLink]
    public var bookmarks: [TrackBookmark]
    public var practiceLoops: [TrackPracticeLoop]
    public var marginalia: [TrackMarginalia]
    public var savedQueues: [SavedQueue]
    public var hearingDoseRecords: [HearingDoseDailyRecord]
    public var tombstones: [SidecarTombstone]
    public var pageIndex: Int
    public var totalPages: Int
    public var requestedResponsePageIndex: Int?
    /// `LibraryDatabase.sidecarMark` of the sender. In an answer only when the receiver now knows all it has, and empty when
    /// `knownMark` did not fit any more, so the receiver has to send everything again.
    public var mark: String?
    /// The mark the receiver sent last time, empty for none. Then only plays that came later are exchanged. A bundle with
    /// nothing else in it, not even a `mark`, only asks for the present mark. `nil` from versions that do not know marks.
    public var knownMark: String?

    /// Only asks for the present mark.
    public var isQuestion: Bool { knownMark?.isEmpty == false && self == SKS3SidecarBundle(originDeviceID: originDeviceID, knownMark: knownMark) }

    public init(
        originDeviceID: String = "",
        playEvents: [PlayEventRecord] = [],
        albumNotes: [AlbumNoteRecord] = [],
        physicalEditions: [PhysicalEdition] = [],
        physicalEditionLinks: [PhysicalEditionLink] = [],
        bookmarks: [TrackBookmark] = [],
        practiceLoops: [TrackPracticeLoop] = [],
        marginalia: [TrackMarginalia] = [],
        savedQueues: [SavedQueue] = [],
        hearingDoseRecords: [HearingDoseDailyRecord] = [],
        tombstones: [SidecarTombstone] = [],
        pageIndex: Int = 0,
        totalPages: Int = 1,
        requestedResponsePageIndex: Int? = nil,
        mark: String? = nil,
        knownMark: String? = nil
    ) {
        self.mark = mark
        self.knownMark = knownMark
        self.originDeviceID = originDeviceID
        self.playEvents = playEvents
        self.albumNotes = albumNotes
        self.physicalEditions = physicalEditions
        self.physicalEditionLinks = physicalEditionLinks
        self.bookmarks = bookmarks
        self.practiceLoops = practiceLoops
        self.marginalia = marginalia
        self.savedQueues = savedQueues
        self.hearingDoseRecords = hearingDoseRecords
        self.tombstones = tombstones
        self.pageIndex = max(0, pageIndex)
        self.totalPages = max(0, totalPages)
        self.requestedResponsePageIndex = requestedResponsePageIndex.map { max(0, $0) }
    }

    private enum CodingKeys: String, CodingKey {
        case originDeviceID
        case playEvents
        case albumNotes
        case physicalEditions
        case physicalEditionLinks
        case bookmarks
        case practiceLoops
        case marginalia
        case savedQueues
        case hearingDoseRecords
        case tombstones
        case pageIndex
        case totalPages
        case requestedResponsePageIndex
        case mark, knownMark
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.originDeviceID = try c.decodeIfPresent(String.self, forKey: .originDeviceID) ?? ""
        self.playEvents = try c.decodeIfPresent([PlayEventRecord].self, forKey: .playEvents) ?? []
        self.albumNotes = try c.decodeIfPresent([AlbumNoteRecord].self, forKey: .albumNotes) ?? []
        self.physicalEditions = try c.decodeIfPresent([PhysicalEdition].self, forKey: .physicalEditions) ?? []
        self.physicalEditionLinks = try c.decodeIfPresent([PhysicalEditionLink].self, forKey: .physicalEditionLinks) ?? []
        self.bookmarks = try c.decodeIfPresent([TrackBookmark].self, forKey: .bookmarks) ?? []
        self.practiceLoops = try c.decodeIfPresent([TrackPracticeLoop].self, forKey: .practiceLoops) ?? []
        self.marginalia = try c.decodeIfPresent([TrackMarginalia].self, forKey: .marginalia) ?? []
        self.savedQueues = try c.decodeIfPresent([SavedQueue].self, forKey: .savedQueues) ?? []
        self.hearingDoseRecords = try c.decodeIfPresent([HearingDoseDailyRecord].self, forKey: .hearingDoseRecords) ?? []
        self.tombstones = try c.decodeIfPresent([SidecarTombstone].self, forKey: .tombstones) ?? []
        self.pageIndex = max(0, try c.decodeIfPresent(Int.self, forKey: .pageIndex) ?? 0)
        self.totalPages = max(0, try c.decodeIfPresent(Int.self, forKey: .totalPages) ?? 1)
        self.requestedResponsePageIndex = (try c.decodeIfPresent(Int.self, forKey: .requestedResponsePageIndex)).map { max(0, $0) }
        self.mark = try c.decodeIfPresent(String.self, forKey: .mark)
        self.knownMark = try c.decodeIfPresent(String.self, forKey: .knownMark)
    }
}
