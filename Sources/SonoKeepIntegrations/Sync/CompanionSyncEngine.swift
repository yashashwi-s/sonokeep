#if os(macOS)
import CryptoKit
import Foundation
import Network
import Security
import SonoKeepCore
import SonoKeepMetadata

// MARK: - Versioned Sync Manifest (Schema v1)

/// Identifies where an artwork payload originated prior to normalization and dual-delivery sync.
public enum CompanionArtworkSource: String, Codable, CaseIterable, Sendable, Hashable {
    case embedded
    case sidecar
    case both
}

/// Standalone deduplicated artwork payload stored inside `Artwork/<sha256>.<ext>` in the sync bundle.
/// Explicit standalone payloads + embedded + sidecar hashes prevent Apple macOS Tahoe 26.2 artwork loss.
public struct CompanionArtworkPayload: Codable, Sendable, Hashable, Identifiable {
    public var id: String { sha256 }
    public let sha256: String
    public let mimeType: String
    public let width: Int
    public let height: Int
    public let byteSize: Int
    public let relativePath: String
    public let kind: ArtworkKind
    public let source: CompanionArtworkSource

    public init(
        sha256: String,
        mimeType: String,
        width: Int,
        height: Int,
        byteSize: Int,
        relativePath: String,
        kind: ArtworkKind = .frontCover,
        source: CompanionArtworkSource
    ) {
        self.sha256 = sha256
        self.mimeType = mimeType
        self.width = width
        self.height = height
        self.byteSize = byteSize
        self.relativePath = relativePath
        self.kind = kind
        self.source = source
    }
}

/// Explicit per-track artwork integrity reference tracking embedded hash, sidecar hash, and standalone payload.
public struct CompanionArtworkReference: Codable, Sendable, Hashable {
    public let artworkID: String
    public let embeddedSHA256: String?
    public let sidecarSHA256: String?
    public let sidecarRelativePath: String?
    public let standalonePayloadPath: String
    public let mimeType: String
    public let width: Int
    public let height: Int
    public let verifiedEmbeddedMatch: Bool

    public init(
        artworkID: String,
        embeddedSHA256: String?,
        sidecarSHA256: String?,
        sidecarRelativePath: String?,
        standalonePayloadPath: String,
        mimeType: String,
        width: Int,
        height: Int,
        verifiedEmbeddedMatch: Bool
    ) {
        self.artworkID = artworkID
        self.embeddedSHA256 = embeddedSHA256
        self.sidecarSHA256 = sidecarSHA256
        self.sidecarRelativePath = sidecarRelativePath
        self.standalonePayloadPath = standalonePayloadPath
        self.mimeType = mimeType
        self.width = width
        self.height = height
        self.verifiedEmbeddedMatch = verifiedEmbeddedMatch
    }
}

/// Manifest entry for a synced track, including SHA-256 content hash, metadata, play stats, and artwork hashes.
public struct CompanionSyncTrack: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { trackID }
    public let trackID: UUID
    public let title: String
    public let artists: [String]
    public let album: String
    public let albumArtists: [String]
    public let genres: [String]
    public let trackNumber: Int?
    public let trackTotal: Int?
    public let discNumber: Int?
    public let discTotal: Int?
    public let year: Int?
    public let durationSeconds: Double
    public let format: AudioFormat
    public let transcodedFormat: AudioFormat?
    public let sampleRate: Int
    public let bitDepth: Int
    public let channels: Int
    public let bitrateKbps: Int
    public let isLossless: Bool
    public let isHiRes: Bool
    public let fileSize: Int64
    public let sourceContentSHA256: String
    public let exportedContentSHA256: String
    public let relativeAudioPath: String
    public let playCount: Int
    public let skipCount: Int
    public let rating: Int
    public let isLoved: Bool
    public let lastPlayed: Date?
    public let dateModified: Date
    public let artwork: CompanionArtworkReference?

    public init(
        trackID: UUID,
        title: String,
        artists: [String],
        album: String,
        albumArtists: [String],
        genres: [String],
        trackNumber: Int?,
        trackTotal: Int?,
        discNumber: Int?,
        discTotal: Int?,
        year: Int?,
        durationSeconds: Double,
        format: AudioFormat,
        transcodedFormat: AudioFormat? = nil,
        sampleRate: Int,
        bitDepth: Int,
        channels: Int,
        bitrateKbps: Int,
        isLossless: Bool,
        isHiRes: Bool,
        fileSize: Int64,
        sourceContentSHA256: String,
        exportedContentSHA256: String,
        relativeAudioPath: String,
        playCount: Int,
        skipCount: Int,
        rating: Int,
        isLoved: Bool,
        lastPlayed: Date?,
        dateModified: Date,
        artwork: CompanionArtworkReference?
    ) {
        self.trackID = trackID
        self.title = title
        self.artists = artists
        self.album = album
        self.albumArtists = albumArtists
        self.genres = genres
        self.trackNumber = trackNumber
        self.trackTotal = trackTotal
        self.discNumber = discNumber
        self.discTotal = discTotal
        self.year = year
        self.durationSeconds = durationSeconds
        self.format = format
        self.transcodedFormat = transcodedFormat
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.channels = channels
        self.bitrateKbps = bitrateKbps
        self.isLossless = isLossless
        self.isHiRes = isHiRes
        self.fileSize = fileSize
        self.sourceContentSHA256 = sourceContentSHA256
        self.exportedContentSHA256 = exportedContentSHA256
        self.relativeAudioPath = relativeAudioPath
        self.playCount = playCount
        self.skipCount = skipCount
        self.rating = rating
        self.isLoved = isLoved
        self.lastPlayed = lastPlayed
        self.dateModified = dateModified
        self.artwork = artwork
    }
}

/// Album grouping summary inside a `SyncManifest` with explicit embedded, sidecar, and standalone artwork hashes.
public struct CompanionSyncAlbum: Codable, Sendable, Hashable, Identifiable {
    public var id: String { albumKey }
    public let albumKey: String
    public let album: String
    public let albumArtist: String
    public let year: Int?
    public let trackCount: Int
    public let discCount: Int
    public let trackIDs: [UUID]
    public let primaryArtworkID: String?
    public let embeddedArtworkSHA256: String?
    public let sidecarArtworkSHA256: String?
    public let sidecarArtworkRelativePath: String?
    public let standaloneArtworkPayloadPath: String?

    public init(
        albumKey: String,
        album: String,
        albumArtist: String,
        year: Int?,
        trackCount: Int,
        discCount: Int,
        trackIDs: [UUID],
        primaryArtworkID: String?,
        embeddedArtworkSHA256: String?,
        sidecarArtworkSHA256: String?,
        sidecarArtworkRelativePath: String?,
        standaloneArtworkPayloadPath: String?
    ) {
        self.albumKey = albumKey
        self.album = album
        self.albumArtist = albumArtist
        self.year = year
        self.trackCount = trackCount
        self.discCount = discCount
        self.trackIDs = trackIDs
        self.primaryArtworkID = primaryArtworkID
        self.embeddedArtworkSHA256 = embeddedArtworkSHA256
        self.sidecarArtworkSHA256 = sidecarArtworkSHA256
        self.sidecarArtworkRelativePath = sidecarArtworkRelativePath
        self.standaloneArtworkPayloadPath = standaloneArtworkPayloadPath
    }
}

/// Materialized playlist entry inside a `SyncManifest` (works identically for manual playlists and evaluated smart playlists).
public struct CompanionSyncPlaylist: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public let name: String
    public let description: String
    public let isSmart: Bool
    public let trackIDs: [UUID]
    public let relativeM3U8Path: String?
    public let dateModified: Date

    public init(
        id: UUID,
        name: String,
        description: String = "",
        isSmart: Bool,
        trackIDs: [UUID],
        relativeM3U8Path: String? = nil,
        dateModified: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.isSmart = isSmart
        self.trackIDs = trackIDs
        self.relativeM3U8Path = relativeM3U8Path
        self.dateModified = dateModified
    }
}

/// Two-way play-count / skip-count / rating / loved delta sent back from an iOS companion or sync bundle.
public struct CompanionTrackStatsDelta: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { trackID }
    public let trackID: UUID
    public let basePlayCount: Int
    public let devicePlayCount: Int
    public let baseSkipCount: Int
    public let deviceSkipCount: Int
    public let deviceRating: Int?
    public let deviceRatingModifiedAt: Date?
    public let deviceIsLoved: Bool?
    public let deviceLovedModifiedAt: Date?
    public let deviceLastPlayed: Date?

    public init(
        trackID: UUID,
        basePlayCount: Int,
        devicePlayCount: Int,
        baseSkipCount: Int = 0,
        deviceSkipCount: Int = 0,
        deviceRating: Int? = nil,
        deviceRatingModifiedAt: Date? = nil,
        deviceIsLoved: Bool? = nil,
        deviceLovedModifiedAt: Date? = nil,
        deviceLastPlayed: Date? = nil
    ) {
        self.trackID = trackID
        self.basePlayCount = basePlayCount
        self.devicePlayCount = devicePlayCount
        self.baseSkipCount = baseSkipCount
        self.deviceSkipCount = deviceSkipCount
        self.deviceRating = deviceRating
        self.deviceRatingModifiedAt = deviceRatingModifiedAt
        self.deviceIsLoved = deviceIsLoved
        self.deviceLovedModifiedAt = deviceLovedModifiedAt
        self.deviceLastPlayed = deviceLastPlayed
    }
}

/// Outcome of merging two-way companion play-count/rating deltas into Mac library tracks.
public struct CompanionStatsMergeResult: Sendable, Hashable {
    public let mergedTracks: [Track]
    public let updatedTrackIDs: [UUID]
    public let addedPlayCountTotal: Int
    public let updatedRatingCount: Int

    public init(
        mergedTracks: [Track],
        updatedTrackIDs: [UUID],
        addedPlayCountTotal: Int,
        updatedRatingCount: Int
    ) {
        self.mergedTracks = mergedTracks
        self.updatedTrackIDs = updatedTrackIDs
        self.addedPlayCountTotal = addedPlayCountTotal
        self.updatedRatingCount = updatedRatingCount
    }
}

/// Versioned Mac -> iPhone Companion Sync Manifest (`schemaVersion: 1`).
public struct SyncManifest: Codable, Sendable, Hashable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let manifestID: UUID
    public let generatedAt: Date
    public let libraryDeviceID: String
    public let libraryDeviceName: String
    public let transcodePolicyDescription: String
    public let tracks: [CompanionSyncTrack]
    public let albums: [CompanionSyncAlbum]
    public let playlists: [CompanionSyncPlaylist]
    public let smartPlaylists: [CompanionSyncPlaylist]
    public let artworks: [String: CompanionArtworkPayload]
    public let pendingStatsDeltas: [CompanionTrackStatsDelta]

    public init(
        schemaVersion: Int = currentSchemaVersion,
        manifestID: UUID = UUID(),
        generatedAt: Date = Date(),
        libraryDeviceID: String,
        libraryDeviceName: String,
        transcodePolicyDescription: String = "original",
        tracks: [CompanionSyncTrack],
        albums: [CompanionSyncAlbum],
        playlists: [CompanionSyncPlaylist],
        smartPlaylists: [CompanionSyncPlaylist],
        artworks: [String: CompanionArtworkPayload],
        pendingStatsDeltas: [CompanionTrackStatsDelta] = []
    ) {
        self.schemaVersion = schemaVersion
        self.manifestID = manifestID
        self.generatedAt = generatedAt
        self.libraryDeviceID = libraryDeviceID
        self.libraryDeviceName = libraryDeviceName
        self.transcodePolicyDescription = transcodePolicyDescription
        self.tracks = tracks
        self.albums = albums
        self.playlists = playlists
        self.smartPlaylists = smartPlaylists
        self.artworks = artworks
        self.pendingStatsDeltas = pendingStatsDeltas
    }
}

// MARK: - Transcode Policy & Incremental Sync Plan

/// Optional native CoreAudio transcode target applied when syncing tracks to mobile devices.
public enum CompanionTranscodePolicy: Codable, Sendable, Hashable {
    /// Keep original audio file untouched (zero re-encoding).
    case original
    /// Transcode Hi-Res tracks (> 48kHz or > 16-bit or DSD) natively via CoreAudio to ALAC.
    case hiResToALAC(maxSampleRate: Int = 48_000)
    /// Transcode Hi-Res or lossless tracks natively via CoreAudio to AAC at `bitrateKbps`.
    case hiResToAAC(bitrateKbps: Int = 256)
    /// Transcode all tracks natively via CoreAudio to AAC at `bitrateKbps`.
    case allToAAC(bitrateKbps: Int = 256)
    /// Custom native CoreAudio preset (WAV, AIFF, ALAC, or AAC).
    case customNative(ConversionPreset)

    public var policyIdentifier: String {
        switch self {
        case .original: return "original"
        case .hiResToALAC(let rate): return "hires-to-alac-\(rate)"
        case .hiResToAAC(let kbps): return "hires-to-aac-\(kbps)"
        case .allToAAC(let kbps): return "all-to-aac-\(kbps)"
        case .customNative(let preset): return "custom-\(preset.id)"
        }
    }

    /// Returns the native CoreAudio `ConversionPreset` to apply for `track`, or `nil` when copied losslessly as-is.
    public func conversionPreset(for track: Track) -> ConversionPreset? {
        switch self {
        case .original:
            return nil
        case .hiResToALAC(let maxRate):
            guard track.computedIsHiRes || track.sampleRate > maxRate || track.format == .flac else {
                return nil
            }
            return ConversionPreset(
                id: "companion-alac-\(maxRate)",
                name: "Companion ALAC",
                targetFormat: .alac,
                targetSampleRate: min(track.sampleRate, maxRate),
                preserveTags: true,
                preserveArtwork: true
            )
        case .hiResToAAC(let kbps):
            guard track.computedIsHiRes || track.isLossless else {
                return nil
            }
            return ConversionPreset(
                id: "companion-aac-\(kbps)",
                name: "Companion AAC \(kbps) kbps",
                targetFormat: .aac,
                bitrateKbps: kbps,
                targetSampleRate: min(track.sampleRate, 48_000),
                preserveTags: true,
                preserveArtwork: true
            )
        case .allToAAC(let kbps):
            return ConversionPreset(
                id: "companion-all-aac-\(kbps)",
                name: "Companion AAC \(kbps) kbps",
                targetFormat: .aac,
                bitrateKbps: kbps,
                targetSampleRate: min(track.sampleRate, 48_000),
                preserveTags: true,
                preserveArtwork: true
            )
        case .customNative(let preset):
            guard FormatConverter.supportsNativeCoreAudio(targetFormat: preset.targetFormat) else {
                return nil
            }
            return preset
        }
    }
}

public enum CompanionTransferReason: String, Codable, Sendable, Hashable {
    case newTrack
    case contentHashChanged
    case transcodePolicyChanged
    case artworkEmbeddingRequired
    case fileMissingOnDestination
}

public struct CompanionPlannedTrackTransfer: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { trackID }
    public let trackID: UUID
    public let relativeAudioPath: String
    public let reason: CompanionTransferReason
    public let transcodePreset: ConversionPreset?
    public let estimatedBytes: Int64

    public init(
        trackID: UUID,
        relativeAudioPath: String,
        reason: CompanionTransferReason,
        transcodePreset: ConversionPreset?,
        estimatedBytes: Int64
    ) {
        self.trackID = trackID
        self.relativeAudioPath = relativeAudioPath
        self.reason = reason
        self.transcodePreset = transcodePreset
        self.estimatedBytes = estimatedBytes
    }
}

public enum CompanionArtworkRefreshReason: String, Codable, Sendable, Hashable {
    case newPayload
    case payloadMissingOnDestination
    case embeddedHashChanged
    case sidecarHashChanged
}

public struct CompanionPlannedArtworkRefresh: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(artworkID)-\(reason.rawValue)" }
    public let artworkID: String
    public let relativePayloadPath: String
    public let reason: CompanionArtworkRefreshReason
    public let affectedTrackIDs: [UUID]
    public let byteSize: Int

    public init(
        artworkID: String,
        relativePayloadPath: String,
        reason: CompanionArtworkRefreshReason,
        affectedTrackIDs: [UUID],
        byteSize: Int
    ) {
        self.artworkID = artworkID
        self.relativePayloadPath = relativePayloadPath
        self.reason = reason
        self.affectedTrackIDs = affectedTrackIDs
        self.byteSize = byteSize
    }
}

/// Incremental sync delta calculated between a desired Mac manifest and an existing companion/device manifest.
public struct SyncPlan: Codable, Sendable, Hashable {
    public let tracksToTransfer: [CompanionPlannedTrackTransfer]
    public let artworkToRefresh: [CompanionPlannedArtworkRefresh]
    public let tracksToDelete: [UUID]
    public let orphanedArtworkIDsToDelete: [String]
    public let playlistsToUpdate: [CompanionSyncPlaylist]
    public let playlistsToDelete: [UUID]
    public let unchangedTrackCount: Int
    public let estimatedTransferBytes: Int64

    public var isUpToDate: Bool {
        tracksToTransfer.isEmpty
            && artworkToRefresh.isEmpty
            && tracksToDelete.isEmpty
            && orphanedArtworkIDsToDelete.isEmpty
            && playlistsToUpdate.isEmpty
            && playlistsToDelete.isEmpty
    }

    public init(
        tracksToTransfer: [CompanionPlannedTrackTransfer],
        artworkToRefresh: [CompanionPlannedArtworkRefresh],
        tracksToDelete: [UUID],
        orphanedArtworkIDsToDelete: [String],
        playlistsToUpdate: [CompanionSyncPlaylist],
        playlistsToDelete: [UUID],
        unchangedTrackCount: Int,
        estimatedTransferBytes: Int64
    ) {
        self.tracksToTransfer = tracksToTransfer
        self.artworkToRefresh = artworkToRefresh
        self.tracksToDelete = tracksToDelete
        self.orphanedArtworkIDsToDelete = orphanedArtworkIDsToDelete
        self.playlistsToUpdate = playlistsToUpdate
        self.playlistsToDelete = playlistsToDelete
        self.unchangedTrackCount = unchangedTrackCount
        self.estimatedTransferBytes = estimatedTransferBytes
    }
}

// MARK: - Bonjour Advertisement / Discovery & 6-Digit Pairing PIN

public enum CompanionPairingVerificationResult: Sendable, Hashable {
    case paired(sessionToken: String, deviceID: String, deviceName: String)
    case invalidPIN(remainingAttempts: Int)
    case lockedOut
    case expired
}

/// 6-digit pairing PIN session with constant-time validation, expiry, and brute-force attempt lockout.
public struct CompanionPairingSession: Sendable, Hashable {
    public static let pinLength = 6
    public static let maxAttempts = 5

    public let sessionID: UUID
    public let pin: String
    public let createdAt: Date
    public let expiresAt: Date
    public private(set) var failedAttempts: Int
    public private(set) var isPaired: Bool
    public private(set) var pairedDeviceID: String?
    public private(set) var pairedDeviceName: String?
    public private(set) var sessionToken: String?

    public var remainingAttempts: Int {
        max(0, Self.maxAttempts - failedAttempts)
    }

    public init(
        sessionID: UUID = UUID(),
        pin: String? = nil,
        createdAt: Date = Date(),
        ttlSeconds: TimeInterval = 300
    ) {
        self.sessionID = sessionID
        if let pin, pin.count == Self.pinLength, pin.allSatisfy(\.isNumber) {
            self.pin = pin
        } else {
            self.pin = Self.generateSecureSixDigitPIN()
        }
        self.createdAt = createdAt
        self.expiresAt = createdAt.addingTimeInterval(max(1, ttlSeconds))
        self.failedAttempts = 0
        self.isPaired = false
        self.pairedDeviceID = nil
        self.pairedDeviceName = nil
        self.sessionToken = nil
    }

    /// Generates a cryptographically random 6-digit numeric PIN (`000000`...`999999`).
    public static func generateSecureSixDigitPIN() -> String {
        var bytes = [UInt8](repeating: 0, count: 4)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let value: UInt32
        if status == errSecSuccess {
            value = UInt32(bytes[0])
                | (UInt32(bytes[1]) << 8)
                | (UInt32(bytes[2]) << 16)
                | (UInt32(bytes[3]) << 24)
        } else {
            var rng = SystemRandomNumberGenerator()
            value = UInt32.random(in: 0..<1_000_000, using: &rng)
        }
        return String(format: "%06u", value % 1_000_000)
    }

    /// Verifies a submitted 6-digit PIN in constant time and derives a SHA-256 session token on match.
    public mutating func verify(
        submittedPIN: String,
        deviceID: String,
        deviceName: String,
        now: Date = Date()
    ) -> CompanionPairingVerificationResult {
        if now > expiresAt {
            return .expired
        }
        if failedAttempts >= Self.maxAttempts {
            return .lockedOut
        }

        let normalized = submittedPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.constantTimeEquals(normalized, pin) {
            let tokenMaterial = "\(sessionID.uuidString):\(deviceID):\(pin):\(Int(createdAt.timeIntervalSince1970))"
            let token = SHA256.hash(data: Data(tokenMaterial.utf8))
                .map { String(format: "%02x", $0) }
                .joined()
            self.isPaired = true
            self.pairedDeviceID = deviceID
            self.pairedDeviceName = deviceName
            self.sessionToken = token
            return .paired(sessionToken: token, deviceID: deviceID, deviceName: deviceName)
        }

        failedAttempts += 1
        if failedAttempts >= Self.maxAttempts {
            return .lockedOut
        }
        return .invalidPIN(remainingAttempts: remainingAttempts)
    }

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let lhs = Array(a.utf8)
        let rhs = Array(b.utf8)
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<lhs.count {
            diff |= lhs[i] ^ rhs[i]
        }
        return diff == 0
    }
}

/// Discovered `_sonokeep-sync._tcp` Bonjour peer on the local network.
public struct CompanionDiscoveredPeer: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let serviceType: String
    public let domain: String
    public let txtRecords: [String: String]

    public init(
        id: String,
        name: String,
        serviceType: String = CompanionSyncEngine.bonjourServiceType,
        domain: String = "local.",
        txtRecords: [String: String] = [:]
    ) {
        self.id = id
        self.name = name
        self.serviceType = serviceType
        self.domain = domain
        self.txtRecords = txtRecords
    }
}

/// App Store sandbox-compatible Bonjour (`_sonokeep-sync._tcp`) advertiser and peer browser backed by Apple `Network.framework`.
public final class CompanionBonjourService: @unchecked Sendable {
    public static let serviceType = "_sonokeep-sync._tcp"

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "audio.sonokeep.integrations.companionsync.bonjour", qos: .utility)

    private var listener: NWListener?
    private var browser: NWBrowser?
    private var peersByID: [String: CompanionDiscoveredPeer] = [:]
    private var advertisingActive = false
    private var browsingActive = false
    private var advertisedTXTRecords: [String: String] = [:]

    public var onPeersChanged: (([CompanionDiscoveredPeer]) -> Void)?

    public init() {}

    deinit {
        stopAll()
    }

    public var isAdvertising: Bool {
        lock.withLock { advertisingActive }
    }

    public var isBrowsing: Bool {
        lock.withLock { browsingActive }
    }

    public var discoveredPeers: [CompanionDiscoveredPeer] {
        lock.withLock {
            peersByID.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    public var currentTXTRecords: [String: String] {
        lock.withLock { advertisedTXTRecords }
    }

    /// Builds canonical Bonjour TXT metadata advertised for `_sonokeep-sync._tcp`.
    public static func makeTXTRecords(
        deviceID: String,
        deviceName: String,
        schemaVersion: Int = SyncManifest.currentSchemaVersion,
        pairingRequired: Bool = true
    ) -> [String: String] {
        [
            "ver": String(schemaVersion),
            "id": deviceID,
            "name": String(deviceName.prefix(63)),
            "pair": pairingRequired ? "1" : "0",
            "art": "sha256-dual"
        ]
    }

    /// Starts advertising `_sonokeep-sync._tcp` on an ephemeral local port via `NWListener`.
    public func startAdvertising(
        deviceID: String,
        deviceName: String,
        pairingRequired: Bool = true
    ) throws {
        stopAdvertising()

        let txtMap = Self.makeTXTRecords(
            deviceID: deviceID,
            deviceName: deviceName,
            pairingRequired: pairingRequired
        )
        #if MAC_APP_STORE
        // P0-F: Do not open NWListener incoming sockets in the Mac App Store sandbox (iPhone companion sync is Coming Soon).
        lock.withLock {
            self.advertisedTXTRecords = txtMap
            self.advertisingActive = false
        }
        return
        #else
        var txtRecord = NWTXTRecord()
        for (key, value) in txtMap {
            txtRecord[key] = value
        }

        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let nwListener = try NWListener(using: params)
        nwListener.service = NWListener.Service(
            name: deviceName,
            type: Self.serviceType,
            txtRecord: txtRecord
        )
        nwListener.newConnectionHandler = { connection in
            connection.cancel()
        }
        nwListener.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                self?.lock.withLock { self?.advertisingActive = false }
            }
        }

        lock.withLock {
            self.listener = nwListener
            self.advertisedTXTRecords = txtMap
            self.advertisingActive = true
        }
        nwListener.start(queue: queue)
        #endif
    }

    public func stopAdvertising() {
        let existing: NWListener? = lock.withLock {
            let l = listener
            listener = nil
            advertisingActive = false
            return l
        }
        existing?.cancel()
    }

    /// Starts discovering `_sonokeep-sync._tcp` companion devices on the local LAN via `NWBrowser`.
    public func startBrowsing() {
        stopBrowsing()

        let params = NWParameters()
        params.includePeerToPeer = true
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(type: Self.serviceType, domain: nil)
        let nwBrowser = NWBrowser(for: descriptor, using: params)

        nwBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            var updated: [String: CompanionDiscoveredPeer] = [:]
            for result in results {
                guard case .service(let name, let type, let domain, _) = result.endpoint else { continue }
                var txt: [String: String] = [:]
                if case .bonjour(let record) = result.metadata {
                    for key in ["ver", "id", "name", "pair", "art"] {
                        if let value = record[key] {
                            txt[key] = value
                        }
                    }
                }
                let peerID = txt["id"] ?? "\(name)|\(domain)"
                updated[peerID] = CompanionDiscoveredPeer(
                    id: peerID,
                    name: name,
                    serviceType: type,
                    domain: domain,
                    txtRecords: txt
                )
            }
            let sorted = updated.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            self.lock.withLock {
                self.peersByID = updated
            }
            self.onPeersChanged?(sorted)
        }

        lock.withLock {
            self.browser = nwBrowser
            self.browsingActive = true
            self.peersByID.removeAll()
        }
        nwBrowser.start(queue: queue)
    }

    public func stopBrowsing() {
        let existing: NWBrowser? = lock.withLock {
            let b = browser
            browser = nil
            browsingActive = false
            peersByID.removeAll()
            return b
        }
        existing?.cancel()
    }

    public func stopAll() {
        stopAdvertising()
        stopBrowsing()
    }
}

// MARK: - USB / Sync Folder Export Options & Verification Reports

public struct CompanionSyncExportOptions: Sendable, Hashable {
    public var libraryDeviceID: String
    public var libraryDeviceName: String
    public var transcodePolicy: CompanionTranscodePolicy
    public var ensureEmbeddedArtwork: Bool
    public var writeAlbumSidecarArtwork: Bool
    public var exportM3U8Playlists: Bool
    public var removeDeletedItems: Bool

    public init(
        libraryDeviceID: String = "mac-sonokeep",
        libraryDeviceName: String = "SonoKeep Mac",
        transcodePolicy: CompanionTranscodePolicy = .original,
        ensureEmbeddedArtwork: Bool = true,
        writeAlbumSidecarArtwork: Bool = true,
        exportM3U8Playlists: Bool = true,
        removeDeletedItems: Bool = true
    ) {
        self.libraryDeviceID = libraryDeviceID
        self.libraryDeviceName = libraryDeviceName
        self.transcodePolicy = transcodePolicy
        self.ensureEmbeddedArtwork = ensureEmbeddedArtwork
        self.writeAlbumSidecarArtwork = writeAlbumSidecarArtwork
        self.exportM3U8Playlists = exportM3U8Playlists
        self.removeDeletedItems = removeDeletedItems
    }
}

public struct CompanionSyncExportReport: Codable, Sendable, Hashable {
    public let destinationURL: URL
    public let manifestURL: URL
    public let manifest: SyncManifest
    public let plan: SyncPlan
    public let tracksTransferredCount: Int
    public let tracksSkippedUnchangedCount: Int
    public let tracksTranscodedCount: Int
    public let tracksDeletedCount: Int
    public let artworkPayloadsWrittenCount: Int
    public let embeddedArtworksInjectedCount: Int
    public let playlistsWrittenCount: Int

    public init(
        destinationURL: URL,
        manifestURL: URL,
        manifest: SyncManifest,
        plan: SyncPlan,
        tracksTransferredCount: Int,
        tracksSkippedUnchangedCount: Int,
        tracksTranscodedCount: Int,
        tracksDeletedCount: Int,
        artworkPayloadsWrittenCount: Int,
        embeddedArtworksInjectedCount: Int,
        playlistsWrittenCount: Int
    ) {
        self.destinationURL = destinationURL
        self.manifestURL = manifestURL
        self.manifest = manifest
        self.plan = plan
        self.tracksTransferredCount = tracksTransferredCount
        self.tracksSkippedUnchangedCount = tracksSkippedUnchangedCount
        self.tracksTranscodedCount = tracksTranscodedCount
        self.tracksDeletedCount = tracksDeletedCount
        self.artworkPayloadsWrittenCount = artworkPayloadsWrittenCount
        self.embeddedArtworksInjectedCount = embeddedArtworksInjectedCount
        self.playlistsWrittenCount = playlistsWrittenCount
    }
}

public struct CompanionBundleVerificationReport: Codable, Sendable, Hashable {
    public let isValid: Bool
    public let verifiedTrackCount: Int
    public let verifiedArtworkPayloadCount: Int
    public let verifiedSidecarCount: Int
    public let issues: [String]

    public init(
        isValid: Bool,
        verifiedTrackCount: Int,
        verifiedArtworkPayloadCount: Int,
        verifiedSidecarCount: Int,
        issues: [String]
    ) {
        self.isValid = isValid
        self.verifiedTrackCount = verifiedTrackCount
        self.verifiedArtworkPayloadCount = verifiedArtworkPayloadCount
        self.verifiedSidecarCount = verifiedSidecarCount
        self.issues = issues
    }
}

// MARK: - Mac-Side iPhone Companion Sync Engine

/// Mac-side iPhone Companion Sync Engine providing:
/// 1. Versioned `SyncManifest` (`schemaVersion: 1`) with explicit embedded + sidecar + standalone artwork hashes.
/// 2. Bonjour (`_sonokeep-sync._tcp`) groundwork + 6-digit pairing PIN verification.
/// 3. Incremental `SyncPlan` delta calculator (tracks, artwork refresh, deletions, native CoreAudio transcode targets).
/// 4. Real working USB / Sync Folder Export executor and bundle integrity verifier.
public final class CompanionSyncEngine: Sendable {
    public static let bonjourServiceType = CompanionBonjourService.serviceType
    public static let manifestFileName = "manifest.json"

    private let smartPlaylistEvaluator: SmartPlaylistEvaluator

    public init(smartPlaylistEvaluator: SmartPlaylistEvaluator = SmartPlaylistEvaluator()) {
        self.smartPlaylistEvaluator = smartPlaylistEvaluator
    }

    // MARK: - Two-Way Play-Count & Rating Merge

    /// Merges companion device play-count, skip-count, rating, loved, and last-played deltas back into Mac library tracks.
    ///
    /// Rules:
    /// - Play counts & skip counts are merged additively via `max(0, deviceCount - baseCount)` so simultaneous plays on Mac and iPhone are never lost.
    /// - Ratings and `isLoved` resolve deterministically by newest modification timestamp (`deviceRatingModifiedAt > track.dateModified`).
    /// - `lastPlayed` keeps the most recent date across Mac and companion.
    public func mergeTwoWayStats(
        tracks: [Track],
        deltas: [CompanionTrackStatsDelta]
    ) -> CompanionStatsMergeResult {
        let deltaByID = Dictionary(deltas.map { ($0.trackID, $0) }, uniquingKeysWith: { first, _ in first })
        var mergedTracks: [Track] = []
        mergedTracks.reserveCapacity(tracks.count)
        var updatedIDs: [UUID] = []
        var totalAddedPlays = 0
        var updatedRatings = 0

        for var track in tracks {
            guard let delta = deltaByID[track.id] else {
                mergedTracks.append(track)
                continue
            }

            var modified = false

            let addedPlays = max(0, delta.devicePlayCount - delta.basePlayCount)
            if addedPlays > 0 {
                track.playCount += addedPlays
                totalAddedPlays += addedPlays
                modified = true
            } else if delta.devicePlayCount > track.playCount {
                let diff = delta.devicePlayCount - track.playCount
                track.playCount = delta.devicePlayCount
                totalAddedPlays += diff
                modified = true
            }

            let addedSkips = max(0, delta.deviceSkipCount - delta.baseSkipCount)
            if addedSkips > 0 {
                track.skipCount += addedSkips
                modified = true
            } else if delta.deviceSkipCount > track.skipCount {
                track.skipCount = delta.deviceSkipCount
                modified = true
            }

            if let deviceRating = delta.deviceRating {
                let clamped = max(0, min(100, deviceRating))
                let deviceIsNewer = (delta.deviceRatingModifiedAt ?? .distantPast) > track.dateModified
                if deviceIsNewer && clamped != track.rating {
                    track.rating = clamped
                    updatedRatings += 1
                    modified = true
                }
            }

            if let deviceLoved = delta.deviceIsLoved {
                let deviceIsNewer = (delta.deviceLovedModifiedAt ?? delta.deviceRatingModifiedAt ?? .distantPast) > track.dateModified
                if deviceIsNewer && deviceLoved != track.isLoved {
                    track.isLoved = deviceLoved
                    modified = true
                }
            }

            if let deviceLastPlayed = delta.deviceLastPlayed {
                if let current = track.lastPlayed {
                    if deviceLastPlayed > current {
                        track.lastPlayed = deviceLastPlayed
                        modified = true
                    }
                } else {
                    track.lastPlayed = deviceLastPlayed
                    modified = true
                }
            }

            if modified {
                updatedIDs.append(track.id)
            }
            mergedTracks.append(track)
        }

        return CompanionStatsMergeResult(
            mergedTracks: mergedTracks,
            updatedTrackIDs: updatedIDs,
            addedPlayCountTotal: totalAddedPlays,
            updatedRatingCount: updatedRatings
        )
    }

    // MARK: - Incremental Sync Plan Calculator

    /// Calculates an incremental `SyncPlan` comparing a desired Mac `SyncManifest` against an optional existing
    /// companion/destination `SyncManifest` (plus optional filesystem root to detect missing files or artworks).
    public func calculateSyncPlan(
        desired: SyncManifest,
        existing: SyncManifest?,
        transcodePolicy: CompanionTranscodePolicy = .original,
        destinationRootURL: URL? = nil,
        sourceTracksByID: [UUID: Track] = [:]
    ) -> SyncPlan {
        let fm = FileManager.default
        let existingTracksByID = Dictionary((existing?.tracks ?? []).map { ($0.trackID, $0) }, uniquingKeysWith: { first, _ in first })
        let existingArtworksByID = existing?.artworks ?? [:]
        let desiredTrackIDs = Set(desired.tracks.map(\.trackID))

        var transfers: [CompanionPlannedTrackTransfer] = []
        var unchangedCount = 0
        var estimatedBytes: Int64 = 0

        for desiredTrack in desired.tracks {
            let sourceTrack = sourceTracksByID[desiredTrack.trackID]
            let preset = sourceTrack.flatMap { transcodePolicy.conversionPreset(for: $0) }

            if let prev = existingTracksByID[desiredTrack.trackID] {
                var reason: CompanionTransferReason?

                if prev.sourceContentSHA256 != desiredTrack.sourceContentSHA256 {
                    reason = .contentHashChanged
                } else if prev.transcodedFormat != desiredTrack.transcodedFormat || prev.relativeAudioPath != desiredTrack.relativeAudioPath {
                    reason = .transcodePolicyChanged
                } else if prev.artwork?.embeddedSHA256 != desiredTrack.artwork?.embeddedSHA256 {
                    reason = .artworkEmbeddingRequired
                } else if let root = destinationRootURL {
                    let destFile = root.appendingPathComponent(desiredTrack.relativeAudioPath)
                    if !fm.fileExists(atPath: destFile.path) {
                        reason = .fileMissingOnDestination
                    }
                }

                if let reason {
                    let bytes = desiredTrack.fileSize
                    transfers.append(
                        CompanionPlannedTrackTransfer(
                            trackID: desiredTrack.trackID,
                            relativeAudioPath: desiredTrack.relativeAudioPath,
                            reason: reason,
                            transcodePreset: preset,
                            estimatedBytes: bytes
                        )
                    )
                    estimatedBytes += bytes
                } else {
                    unchangedCount += 1
                }
            } else {
                let bytes = desiredTrack.fileSize
                transfers.append(
                    CompanionPlannedTrackTransfer(
                        trackID: desiredTrack.trackID,
                        relativeAudioPath: desiredTrack.relativeAudioPath,
                        reason: .newTrack,
                        transcodePreset: preset,
                        estimatedBytes: bytes
                    )
                )
                estimatedBytes += bytes
            }
        }

        // Deleted tracks
        let tracksToDelete = (existing?.tracks ?? [])
            .map(\.trackID)
            .filter { !desiredTrackIDs.contains($0) }

        // Artwork refresh calculation (detects new, missing, embedded mismatch, or sidecar mismatch)
        var artworkRefreshes: [CompanionPlannedArtworkRefresh] = []
        var tracksByArtworkID: [String: [UUID]] = [:]
        for track in desired.tracks {
            if let artID = track.artwork?.artworkID {
                tracksByArtworkID[artID, default: []].append(track.trackID)
            }
        }

        for (artID, payload) in desired.artworks.sorted(by: { $0.key < $1.key }) {
            let affectedTracks = tracksByArtworkID[artID] ?? []
            var reason: CompanionArtworkRefreshReason?

            if existingArtworksByID[artID] == nil {
                reason = .newPayload
            } else if let root = destinationRootURL,
                      !fm.fileExists(atPath: root.appendingPathComponent(payload.relativePath).path) {
                reason = .payloadMissingOnDestination
            } else {
                // Check if any track referencing this artwork changed its embedded or sidecar hash
                let embeddedChanged = affectedTracks.contains { tid in
                    guard let cur = desired.tracks.first(where: { $0.trackID == tid })?.artwork else { return false }
                    let prev = existingTracksByID[tid]?.artwork
                    return prev?.embeddedSHA256 != cur.embeddedSHA256
                }
                let sidecarChanged = affectedTracks.contains { tid in
                    guard let cur = desired.tracks.first(where: { $0.trackID == tid })?.artwork else { return false }
                    let prev = existingTracksByID[tid]?.artwork
                    return prev?.sidecarSHA256 != cur.sidecarSHA256
                }
                if embeddedChanged {
                    reason = .embeddedHashChanged
                } else if sidecarChanged {
                    reason = .sidecarHashChanged
                }
            }

            if let reason {
                artworkRefreshes.append(
                    CompanionPlannedArtworkRefresh(
                        artworkID: artID,
                        relativePayloadPath: payload.relativePath,
                        reason: reason,
                        affectedTrackIDs: affectedTracks,
                        byteSize: payload.byteSize
                    )
                )
                estimatedBytes += Int64(payload.byteSize)
            }
        }

        let desiredArtworkIDs = Set(desired.artworks.keys)
        let orphanedArtworkIDs = existingArtworksByID.keys
            .filter { !desiredArtworkIDs.contains($0) }
            .sorted()

        // Playlists diff (manual + smart playlists)
        let existingAllPlaylists = Dictionary(
            ((existing?.playlists ?? []) + (existing?.smartPlaylists ?? [])).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let desiredAllPlaylists = desired.playlists + desired.smartPlaylists
        let desiredPlaylistIDs = Set(desiredAllPlaylists.map(\.id))

        let playlistsToUpdate = desiredAllPlaylists.filter { playlist in
            guard let prev = existingAllPlaylists[playlist.id] else { return true }
            return prev.name != playlist.name || prev.trackIDs != playlist.trackIDs || prev.isSmart != playlist.isSmart
        }
        let playlistsToDelete = existingAllPlaylists.keys
            .filter { !desiredPlaylistIDs.contains($0) }

        return SyncPlan(
            tracksToTransfer: transfers,
            artworkToRefresh: artworkRefreshes,
            tracksToDelete: tracksToDelete,
            orphanedArtworkIDsToDelete: orphanedArtworkIDs,
            playlistsToUpdate: playlistsToUpdate,
            playlistsToDelete: playlistsToDelete,
            unchangedTrackCount: unchangedCount,
            estimatedTransferBytes: estimatedBytes
        )
    }

    // MARK: - USB / Sync Folder Export Executor

    /// Exports a manifest-verified synced bundle into `destinationURL` with guaranteed standalone,
    /// album-sidecar, and embedded artwork integrity, plus `.m3u8` playlists and incremental re-sync support.
    public func exportSyncBundle(
        tracks: [Track],
        manualPlaylists: [ManualPlaylist] = [],
        smartPlaylists: [SmartPlaylist] = [],
        destinationURL: URL,
        options: CompanionSyncExportOptions = CompanionSyncExportOptions()
    ) async throws -> CompanionSyncExportReport {
        let fm = FileManager.default
        let rootURL = destinationURL.standardizedFileURL
        try fm.createDirectory(at: rootURL, withIntermediateDirectories: true)

        let manifestURL = rootURL.appendingPathComponent(Self.manifestFileName)
        let existingManifest = try? readManifest(at: manifestURL)

        // Materialize smart playlists deterministically
        let trackByID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let syncedTrackIDSet = Set(tracks.map(\.id))

        let materializedManual: [CompanionSyncPlaylist] = manualPlaylists.map { pl in
            let validIDs = pl.trackIDs.filter { syncedTrackIDSet.contains($0) }
            let m3uName = "Playlists/\(sanitizePathComponent(pl.name)).m3u8"
            return CompanionSyncPlaylist(
                id: pl.id,
                name: pl.name,
                description: pl.description,
                isSmart: false,
                trackIDs: validIDs,
                relativeM3U8Path: options.exportM3U8Playlists ? m3uName : nil,
                dateModified: pl.dateModified
            )
        }

        let materializedSmart: [CompanionSyncPlaylist] = smartPlaylists.map { spl in
            let evaluated = smartPlaylistEvaluator.evaluate(
                spl,
                tracks: tracks,
                manualPlaylists: manualPlaylists,
                smartPlaylists: smartPlaylists
            )
            let m3uName = "Playlists/Smart - \(sanitizePathComponent(spl.name)).m3u8"
            return CompanionSyncPlaylist(
                id: spl.id,
                name: spl.name,
                description: "Smart Playlist",
                isSmart: true,
                trackIDs: evaluated.map(\.id),
                relativeM3U8Path: options.exportM3U8Playlists ? m3uName : nil,
                dateModified: spl.dateModified
            )
        }

        // Phase 1: Inspect source tracks, compute SHA-256 content hashes and resolve embedded + sidecar artwork
        struct ResolvedTrackAsset {
            let track: Track
            let sourceURL: URL
            let sourceSHA256: String
            let relativeAudioPath: String
            let albumRelativeDir: String
            let preset: ConversionPreset?
            let artworkBytes: Data?
            let artworkMime: String
            let artworkWidth: Int
            let artworkHeight: Int
            let artworkSHA256: String?
            let sourceEmbeddedSHA256: String?
            let sourceSidecarSHA256: String?
            let artworkSource: CompanionArtworkSource?
        }

        var resolvedAssets: [ResolvedTrackAsset] = []
        var artworksBySHA: [String: (payload: CompanionArtworkPayload, data: Data)] = [:]
        var usedRelativePaths: Set<String> = []

        for track in tracks {
            let sourceURL = URL(fileURLWithPath: track.filePath).standardizedFileURL
            guard fm.fileExists(atPath: sourceURL.path) else {
                throw SonoKeepError.fileNotFound(sourceURL.path)
            }

            let sourceSHA = try MetadataIO.computeFileSHA256(at: sourceURL)
            let preset = options.transcodePolicy.conversionPreset(for: track)
            let outExt = preset?.targetFormat.defaultFileExtension
                ?? (sourceURL.pathExtension.isEmpty ? track.format.defaultFileExtension : sourceURL.pathExtension)

            let artistFolder = sanitizePathComponent(track.albumArtistDisplay.isEmpty ? "Unknown Artist" : track.albumArtistDisplay)
            let albumFolder = sanitizePathComponent(track.album.isEmpty ? "Unknown Album" : track.album)
            let albumRelDir = "Audio/\(artistFolder)/\(albumFolder)"
            let trackNumPrefix = track.trackNumber.map { String(format: "%02d - ", $0) } ?? ""
            let baseName = "\(trackNumPrefix)\(sanitizePathComponent(track.displayTitle))"
            let fileName = deduplicatedPathComponent(dir: albumRelDir, base: baseName, ext: outExt, used: &usedRelativePaths)
            let relAudioPath = "\(albumRelDir)/\(fileName)"

            // Inspect embedded & sidecar artwork on Mac source
            let embeddedArt = (try? MetadataIO.extractArtworks(from: sourceURL))?
                .first(where: { $0.kind == .frontCover })
                ?? (try? MetadataIO.extractArtworks(from: sourceURL))?.first
            let embeddedSHA = embeddedArt.map { sha256Hex($0.data) }

            let sidecarArt = findSourceFolderSidecarArtwork(near: sourceURL)
            let sidecarSHA = sidecarArt.map { sha256Hex($0.data) }

            let chosenBytes: Data?
            let chosenMime: String
            let chosenSource: CompanionArtworkSource?
            if let emb = embeddedArt, !emb.data.isEmpty {
                chosenBytes = emb.data
                chosenMime = emb.mimeType
                chosenSource = (sidecarArt != nil) ? .both : .embedded
            } else if let side = sidecarArt, !side.data.isEmpty {
                chosenBytes = side.data
                chosenMime = side.mimeType
                chosenSource = .sidecar
            } else {
                chosenBytes = nil
                chosenMime = "image/jpeg"
                chosenSource = nil
            }

            var artSHA: String?
            var artW = 0
            var artH = 0
            if let bytes = chosenBytes, let chosenSource {
                let inspected = ArtworkManager.inspectImage(bytes)
                let sha = inspected?.sha256 ?? sha256Hex(bytes)
                let mime = inspected?.mimeType ?? chosenMime
                artW = inspected?.width ?? embeddedArt?.width ?? 0
                artH = inspected?.height ?? embeddedArt?.height ?? 0
                artSHA = sha
                let ext = fileExtension(forMimeType: mime)
                let payloadRelPath = "Artwork/\(sha).\(ext)"
                if artworksBySHA[sha] == nil {
                    let payload = CompanionArtworkPayload(
                        sha256: sha,
                        mimeType: mime,
                        width: artW,
                        height: artH,
                        byteSize: bytes.count,
                        relativePath: payloadRelPath,
                        kind: .frontCover,
                        source: chosenSource
                    )
                    artworksBySHA[sha] = (payload, bytes)
                }
            }

            resolvedAssets.append(
                ResolvedTrackAsset(
                    track: track,
                    sourceURL: sourceURL,
                    sourceSHA256: sourceSHA,
                    relativeAudioPath: relAudioPath,
                    albumRelativeDir: albumRelDir,
                    preset: preset,
                    artworkBytes: chosenBytes,
                    artworkMime: chosenMime,
                    artworkWidth: artW,
                    artworkHeight: artH,
                    artworkSHA256: artSHA,
                    sourceEmbeddedSHA256: embeddedSHA,
                    sourceSidecarSHA256: sidecarSHA,
                    artworkSource: chosenSource
                )
            )
        }

        // Build provisional desired manifest to calculate incremental plan
        let provisionalTracks: [CompanionSyncTrack] = resolvedAssets.map { asset in
            let artRef: CompanionArtworkReference? = asset.artworkSHA256.flatMap { sha in
                guard let payload = artworksBySHA[sha]?.payload else { return nil }
                let sidecarRelPath = options.writeAlbumSidecarArtwork
                    ? "\(asset.albumRelativeDir)/cover.\(fileExtension(forMimeType: payload.mimeType))"
                    : nil
                let expectedEmbedded = (options.ensureEmbeddedArtwork && supportsTagEmbedding(asset.preset?.targetFormat ?? asset.track.format))
                    ? sha
                    : asset.sourceEmbeddedSHA256
                return CompanionArtworkReference(
                    artworkID: sha,
                    embeddedSHA256: expectedEmbedded,
                    sidecarSHA256: options.writeAlbumSidecarArtwork ? sha : asset.sourceSidecarSHA256,
                    sidecarRelativePath: sidecarRelPath,
                    standalonePayloadPath: payload.relativePath,
                    mimeType: payload.mimeType,
                    width: payload.width,
                    height: payload.height,
                    verifiedEmbeddedMatch: expectedEmbedded == sha
                )
            }

            return CompanionSyncTrack(
                trackID: asset.track.id,
                title: asset.track.displayTitle,
                artists: asset.track.artists,
                album: asset.track.album,
                albumArtists: asset.track.albumArtists,
                genres: asset.track.genres,
                trackNumber: asset.track.trackNumber,
                trackTotal: asset.track.trackTotal,
                discNumber: asset.track.discNumber,
                discTotal: asset.track.discTotal,
                year: asset.track.year,
                durationSeconds: asset.track.effectiveDurationSeconds,
                format: asset.track.format,
                transcodedFormat: asset.preset?.targetFormat,
                sampleRate: asset.preset?.targetSampleRate ?? asset.track.sampleRate,
                bitDepth: asset.track.bitDepth,
                channels: asset.track.channels,
                bitrateKbps: asset.preset?.bitrateKbps ?? asset.track.bitrateKbps,
                isLossless: asset.preset.map { $0.targetFormat.isLossless } ?? asset.track.isLossless,
                isHiRes: asset.preset != nil ? false : asset.track.computedIsHiRes,
                fileSize: asset.track.fileSize,
                sourceContentSHA256: asset.sourceSHA256,
                exportedContentSHA256: asset.sourceSHA256,
                relativeAudioPath: asset.relativeAudioPath,
                playCount: asset.track.playCount,
                skipCount: asset.track.skipCount,
                rating: asset.track.rating,
                isLoved: asset.track.isLoved,
                lastPlayed: asset.track.lastPlayed,
                dateModified: asset.track.dateModified,
                artwork: artRef
            )
        }

        let artworkCatalog = artworksBySHA.mapValues(\.payload)
        let provisionalManifest = SyncManifest(
            libraryDeviceID: options.libraryDeviceID,
            libraryDeviceName: options.libraryDeviceName,
            transcodePolicyDescription: options.transcodePolicy.policyIdentifier,
            tracks: provisionalTracks,
            albums: buildAlbumSummaries(from: provisionalTracks),
            playlists: materializedManual,
            smartPlaylists: materializedSmart,
            artworks: artworkCatalog
        )

        let plan = calculateSyncPlan(
            desired: provisionalManifest,
            existing: existingManifest,
            transcodePolicy: options.transcodePolicy,
            destinationRootURL: rootURL,
            sourceTracksByID: trackByID
        )

        let transferTrackIDs = Set(plan.tracksToTransfer.map(\.trackID))
        let existingTracksByID = Dictionary((existingManifest?.tracks ?? []).map { ($0.trackID, $0) }, uniquingKeysWith: { first, _ in first })

        // Phase 2: Write standalone artwork payloads
        var artworkPayloadsWritten = 0
        for (sha, entry) in artworksBySHA {
            let destArtURL = rootURL.appendingPathComponent(entry.payload.relativePath)
            if !fm.fileExists(atPath: destArtURL.path)
                || plan.artworkToRefresh.contains(where: { $0.artworkID == sha }) {
                try fm.createDirectory(at: destArtURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try entry.data.write(to: destArtURL, options: [.atomic])
                artworkPayloadsWritten += 1
            }
        }

        // Phase 3: Copy or natively transcode planned audio tracks + guarantee embedded & sidecar artwork
        var finalManifestTracks: [CompanionSyncTrack] = []
        var exportedTracksForM3UByID: [UUID: Track] = [:]
        var tracksTransferred = 0
        var tracksSkipped = 0
        var tracksTranscoded = 0
        var embeddedInjected = 0
        var writtenSidecarDirs: Set<String> = []

        for asset in resolvedAssets {
            let destAudioURL = rootURL.appendingPathComponent(asset.relativeAudioPath)
            try fm.createDirectory(at: destAudioURL.deletingLastPathComponent(), withIntermediateDirectories: true)

            // Guarantee album folder sidecar artwork when requested
            var sidecarRelPath: String?
            var sidecarSHA: String?
            if options.writeAlbumSidecarArtwork,
               let sha = asset.artworkSHA256,
               let entry = artworksBySHA[sha] {
                let ext = fileExtension(forMimeType: entry.payload.mimeType)
                let relPath = "\(asset.albumRelativeDir)/cover.\(ext)"
                let sidecarURL = rootURL.appendingPathComponent(relPath)
                if !writtenSidecarDirs.contains(relPath) {
                    if !fm.fileExists(atPath: sidecarURL.path)
                        || ((try? MetadataIO.computeFileSHA256(at: sidecarURL)) != sha) {
                        try entry.data.write(to: sidecarURL, options: [.atomic])
                    }
                    writtenSidecarDirs.insert(relPath)
                }
                sidecarRelPath = relPath
                sidecarSHA = sha
            }

            let needsTransfer = transferTrackIDs.contains(asset.track.id) || !fm.fileExists(atPath: destAudioURL.path)
            var exportedSHA: String
            var exportedFileSize: Int64
            var actualEmbeddedSHA: String?

            if needsTransfer {
                if let preset = asset.preset {
                    let artworkOverride: [EmbeddedArtwork]? = asset.artworkBytes.map { bytes in
                        [EmbeddedArtwork(
                            kind: .frontCover,
                            mimeType: asset.artworkMime,
                            width: asset.artworkWidth,
                            height: asset.artworkHeight,
                            data: bytes
                        )]
                    }
                    _ = try await FormatConverter.convert(
                        track: asset.track,
                        outputURL: destAudioURL,
                        preset: preset,
                        artworksOverride: artworkOverride
                    )
                    tracksTranscoded += 1
                    tracksTransferred += 1
                } else {
                    if fm.fileExists(atPath: destAudioURL.path) {
                        try fm.removeItem(at: destAudioURL)
                    }
                    try fm.copyItem(at: asset.sourceURL, to: destAudioURL)
                    tracksTransferred += 1

                    // If source lacked embedded artwork (e.g. only had folder cover) and target format supports
                    // tag embedding, embed into the EXPORTED copy only — never touching the user's Mac original!
                    if options.ensureEmbeddedArtwork,
                       asset.sourceEmbeddedSHA256 == nil,
                       let artBytes = asset.artworkBytes,
                       supportsTagEmbedding(asset.track.format) {
                        let embedded = EmbeddedArtwork(
                            kind: .frontCover,
                            mimeType: asset.artworkMime,
                            width: asset.artworkWidth,
                            height: asset.artworkHeight,
                            data: artBytes
                        )
                        var copyTrack = asset.track
                        copyTrack.filePath = destAudioURL.path
                        if (try? ArtworkManager.embedArtwork(
                            embedded,
                            into: destAudioURL,
                            track: copyTrack,
                            policy: .canWriteTags,
                            replaceSameKind: true
                        )) != nil {
                            embeddedInjected += 1
                        }
                    }
                }

                exportedSHA = try MetadataIO.computeFileSHA256(at: destAudioURL)
                let attrs = try fm.attributesOfItem(atPath: destAudioURL.path)
                exportedFileSize = (attrs[.size] as? NSNumber)?.int64Value ?? asset.track.fileSize
                if let extracted = (try? MetadataIO.extractArtworks(from: destAudioURL))?.first(where: { $0.kind == .frontCover })
                    ?? (try? MetadataIO.extractArtworks(from: destAudioURL))?.first {
                    actualEmbeddedSHA = sha256Hex(extracted.data)
                } else {
                    actualEmbeddedSHA = nil
                }
            } else {
                tracksSkipped += 1
                let prev = existingTracksByID[asset.track.id]
                if let prevSHA = prev?.exportedContentSHA256 {
                    exportedSHA = prevSHA
                } else {
                    exportedSHA = try MetadataIO.computeFileSHA256(at: destAudioURL)
                }
                let attrs = try fm.attributesOfItem(atPath: destAudioURL.path)
                exportedFileSize = (attrs[.size] as? NSNumber)?.int64Value ?? prev?.fileSize ?? asset.track.fileSize
                actualEmbeddedSHA = prev?.artwork?.embeddedSHA256 ?? asset.sourceEmbeddedSHA256
            }

            let finalArtRef: CompanionArtworkReference? = asset.artworkSHA256.flatMap { sha in
                guard let payload = artworksBySHA[sha]?.payload else { return nil }
                return CompanionArtworkReference(
                    artworkID: sha,
                    embeddedSHA256: actualEmbeddedSHA,
                    sidecarSHA256: sidecarSHA,
                    sidecarRelativePath: sidecarRelPath,
                    standalonePayloadPath: payload.relativePath,
                    mimeType: payload.mimeType,
                    width: payload.width,
                    height: payload.height,
                    verifiedEmbeddedMatch: actualEmbeddedSHA == sha
                )
            }

            finalManifestTracks.append(
                CompanionSyncTrack(
                    trackID: asset.track.id,
                    title: asset.track.displayTitle,
                    artists: asset.track.artists,
                    album: asset.track.album,
                    albumArtists: asset.track.albumArtists,
                    genres: asset.track.genres,
                    trackNumber: asset.track.trackNumber,
                    trackTotal: asset.track.trackTotal,
                    discNumber: asset.track.discNumber,
                    discTotal: asset.track.discTotal,
                    year: asset.track.year,
                    durationSeconds: asset.track.effectiveDurationSeconds,
                    format: asset.track.format,
                    transcodedFormat: asset.preset?.targetFormat,
                    sampleRate: asset.preset?.targetSampleRate ?? asset.track.sampleRate,
                    bitDepth: asset.track.bitDepth,
                    channels: asset.track.channels,
                    bitrateKbps: asset.preset?.bitrateKbps ?? asset.track.bitrateKbps,
                    isLossless: asset.preset.map { $0.targetFormat.isLossless } ?? asset.track.isLossless,
                    isHiRes: asset.preset != nil ? false : asset.track.computedIsHiRes,
                    fileSize: exportedFileSize,
                    sourceContentSHA256: asset.sourceSHA256,
                    exportedContentSHA256: exportedSHA,
                    relativeAudioPath: asset.relativeAudioPath,
                    playCount: asset.track.playCount,
                    skipCount: asset.track.skipCount,
                    rating: asset.track.rating,
                    isLoved: asset.track.isLoved,
                    lastPlayed: asset.track.lastPlayed,
                    dateModified: asset.track.dateModified,
                    artwork: finalArtRef
                )
            )

            var exportedTrack = asset.track
            exportedTrack.filePath = destAudioURL.path
            exportedTracksForM3UByID[asset.track.id] = exportedTrack
        }

        // Phase 4: Remove deleted tracks & orphaned artwork when configured
        var tracksDeleted = 0
        if options.removeDeletedItems, let existingManifest {
            let deleteIDSet = Set(plan.tracksToDelete)
            for oldTrack in existingManifest.tracks where deleteIDSet.contains(oldTrack.trackID) {
                let oldURL = rootURL.appendingPathComponent(oldTrack.relativeAudioPath)
                if fm.fileExists(atPath: oldURL.path) {
                    try? fm.removeItem(at: oldURL)
                    tracksDeleted += 1
                }
            }
            for orphanArtID in plan.orphanedArtworkIDsToDelete {
                if let oldPayload = existingManifest.artworks[orphanArtID] {
                    let oldArtURL = rootURL.appendingPathComponent(oldPayload.relativePath)
                    if fm.fileExists(atPath: oldArtURL.path) {
                        try? fm.removeItem(at: oldArtURL)
                    }
                }
            }
        }

        // Phase 5: Export relative .m3u8 playlists
        var playlistsWritten = 0
        if options.exportM3U8Playlists {
            for pl in materializedManual + materializedSmart {
                guard let relM3U = pl.relativeM3U8Path else { continue }
                let m3uURL = rootURL.appendingPathComponent(relM3U)
                let plTracks = pl.trackIDs.compactMap { exportedTracksForM3UByID[$0] }
                try PlaylistFileIO.exportPlaylist(
                    name: pl.name,
                    tracks: plTracks,
                    to: m3uURL,
                    format: .m3u8,
                    useRelativePaths: true
                )
                playlistsWritten += 1
            }
        }

        // Phase 6: Atomically write final SyncManifest (schemaVersion: 1)
        let finalManifest = SyncManifest(
            schemaVersion: SyncManifest.currentSchemaVersion,
            libraryDeviceID: options.libraryDeviceID,
            libraryDeviceName: options.libraryDeviceName,
            transcodePolicyDescription: options.transcodePolicy.policyIdentifier,
            tracks: finalManifestTracks,
            albums: buildAlbumSummaries(from: finalManifestTracks),
            playlists: materializedManual,
            smartPlaylists: materializedSmart,
            artworks: artworkCatalog
        )

        try writeManifest(finalManifest, to: manifestURL)

        return CompanionSyncExportReport(
            destinationURL: rootURL,
            manifestURL: manifestURL,
            manifest: finalManifest,
            plan: plan,
            tracksTransferredCount: tracksTransferred,
            tracksSkippedUnchangedCount: tracksSkipped,
            tracksTranscodedCount: tracksTranscoded,
            tracksDeletedCount: tracksDeleted,
            artworkPayloadsWrittenCount: artworkPayloadsWritten,
            embeddedArtworksInjectedCount: embeddedInjected,
            playlistsWrittenCount: playlistsWritten
        )
    }

    /// Reads and decodes a `SyncManifest` from disk.
    public func readManifest(at url: URL) throws -> SyncManifest {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SyncManifest.self, from: data)
    }

    /// Atomically encodes and writes a `SyncManifest` to disk.
    public func writeManifest(_ manifest: SyncManifest, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(manifest)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic])
    }

    /// Verifies an exported USB / Sync Folder bundle: checks schema version, every track SHA-256,
    /// every standalone artwork payload SHA-256, and every album sidecar artwork SHA-256.
    public func verifyExportedBundle(at bundleRootURL: URL) throws -> CompanionBundleVerificationReport {
        let fm = FileManager.default
        let rootURL = bundleRootURL.standardizedFileURL
        let manifestURL = rootURL.appendingPathComponent(Self.manifestFileName)
        guard fm.fileExists(atPath: manifestURL.path) else {
            throw SonoKeepError.fileNotFound(manifestURL.path)
        }

        let manifest = try readManifest(at: manifestURL)
        var issues: [String] = []
        var verifiedTracks = 0
        var verifiedPayloads = 0
        var verifiedSidecars = 0

        if manifest.schemaVersion != SyncManifest.currentSchemaVersion {
            issues.append("Unexpected manifest schemaVersion \(manifest.schemaVersion) (expected \(SyncManifest.currentSchemaVersion))")
        }

        // Verify standalone artwork payloads
        for (artID, payload) in manifest.artworks {
            let artURL = rootURL.appendingPathComponent(payload.relativePath)
            guard fm.fileExists(atPath: artURL.path) else {
                issues.append("Missing standalone artwork payload: \(payload.relativePath)")
                continue
            }
            let actualSHA = try MetadataIO.computeFileSHA256(at: artURL)
            if actualSHA != artID || actualSHA != payload.sha256 {
                issues.append("Artwork payload SHA-256 mismatch for \(payload.relativePath)")
            } else {
                verifiedPayloads += 1
            }
        }

        // Verify tracks & sidecars
        var checkedSidecars: Set<String> = []
        for track in manifest.tracks {
            let audioURL = rootURL.appendingPathComponent(track.relativeAudioPath)
            guard fm.fileExists(atPath: audioURL.path) else {
                issues.append("Missing exported audio file: \(track.relativeAudioPath)")
                continue
            }
            let actualSHA = try MetadataIO.computeFileSHA256(at: audioURL)
            if actualSHA != track.exportedContentSHA256 {
                issues.append("Audio file SHA-256 mismatch for \(track.relativeAudioPath)")
            } else {
                verifiedTracks += 1
            }

            if let artRef = track.artwork {
                if manifest.artworks[artRef.artworkID] == nil {
                    issues.append("Track \(track.title) references missing artworkID \(artRef.artworkID)")
                }
                if let sidecarPath = artRef.sidecarRelativePath,
                   let expectedSidecarSHA = artRef.sidecarSHA256,
                   checkedSidecars.insert(sidecarPath).inserted {
                    let sidecarURL = rootURL.appendingPathComponent(sidecarPath)
                    if !fm.fileExists(atPath: sidecarURL.path) {
                        issues.append("Missing album sidecar artwork: \(sidecarPath)")
                    } else {
                        let actualSidecarSHA = try MetadataIO.computeFileSHA256(at: sidecarURL)
                        if actualSidecarSHA != expectedSidecarSHA {
                            issues.append("Album sidecar artwork SHA-256 mismatch: \(sidecarPath)")
                        } else {
                            verifiedSidecars += 1
                        }
                    }
                }
            }
        }

        return CompanionBundleVerificationReport(
            isValid: issues.isEmpty,
            verifiedTrackCount: verifiedTracks,
            verifiedArtworkPayloadCount: verifiedPayloads,
            verifiedSidecarCount: verifiedSidecars,
            issues: issues
        )
    }

    // MARK: - Private Helpers

    private func buildAlbumSummaries(from tracks: [CompanionSyncTrack]) -> [CompanionSyncAlbum] {
        let grouped = Dictionary(grouping: tracks) { track -> String in
            let aa = (track.albumArtists.first ?? track.artists.first ?? "Unknown Artist").lowercased()
            let alb = (track.album.isEmpty ? "Unknown Album" : track.album).lowercased()
            return "\(aa)|\(alb)"
        }

        return grouped.keys.sorted().compactMap { key -> CompanionSyncAlbum? in
            guard let group = grouped[key], let first = group.first else { return nil }
            let sortedGroup = group.sorted { lhs, rhs in
                let d1 = lhs.discNumber ?? 1
                let d2 = rhs.discNumber ?? 1
                if d1 != d2 { return d1 < d2 }
                return (lhs.trackNumber ?? Int.max) < (rhs.trackNumber ?? Int.max)
            }
            let artRef = sortedGroup.compactMap(\.artwork).first
            let discCount = max(1, sortedGroup.compactMap(\.discNumber).max() ?? 1)
            return CompanionSyncAlbum(
                albumKey: key,
                album: first.album.isEmpty ? "Unknown Album" : first.album,
                albumArtist: first.albumArtists.first ?? first.artists.first ?? "Unknown Artist",
                year: first.year,
                trackCount: sortedGroup.count,
                discCount: discCount,
                trackIDs: sortedGroup.map(\.trackID),
                primaryArtworkID: artRef?.artworkID,
                embeddedArtworkSHA256: artRef?.embeddedSHA256,
                sidecarArtworkSHA256: artRef?.sidecarSHA256,
                sidecarArtworkRelativePath: artRef?.sidecarRelativePath,
                standaloneArtworkPayloadPath: artRef?.standalonePayloadPath
            )
        }
    }

    private func findSourceFolderSidecarArtwork(near audioURL: URL) -> (data: Data, mimeType: String)? {
        let dirURL = audioURL.deletingLastPathComponent()
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let stems = ["cover", "folder", "front", "album", "artwork"]
        let exts = ["jpg", "jpeg", "png", "webp"]
        for stem in stems {
            if let match = items.first(where: { item in
                item.deletingPathExtension().lastPathComponent.lowercased() == stem
                    && exts.contains(item.pathExtension.lowercased())
            }), let data = try? Data(contentsOf: match), !data.isEmpty {
                let mime = mimeType(forExtension: match.pathExtension)
                return (data, mime)
            }
        }
        return nil
    }

    private func supportsTagEmbedding(_ format: AudioFormat) -> Bool {
        switch format {
        case .mp3, .flac, .alac, .aac, .ogg, .opus, .aiff:
            return true
        case .wav, .wavpack, .ape, .wma, .dsf, .dff, .unknown:
            return false
        }
    }

    private func fileExtension(forMimeType mime: String) -> String {
        let lower = mime.lowercased()
        if lower.contains("png") { return "png" }
        if lower.contains("webp") { return "webp" }
        if lower.contains("gif") { return "gif" }
        return "jpg"
    }

    private func mimeType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "png": return "image/png"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        default: return "image/jpeg"
        }
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func sanitizePathComponent(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = raw
            .components(separatedBy: forbidden)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Unknown" : String(cleaned.prefix(100))
    }

    private func deduplicatedPathComponent(dir: String, base: String, ext: String, used: inout Set<String>) -> String {
        let cleanExt = ext.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        var candidate = cleanExt.isEmpty ? base : "\(base).\(cleanExt)"
        var counter = 2
        while used.contains("\(dir)/\(candidate)".lowercased()) {
            candidate = cleanExt.isEmpty ? "\(base) (\(counter))" : "\(base) (\(counter)).\(cleanExt)"
            counter += 1
        }
        used.insert("\(dir)/\(candidate)".lowercased())
        return candidate
    }
}
#endif
