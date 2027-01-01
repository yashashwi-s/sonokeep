import Foundation
import Network
import SonoKeepCore

// MARK: - Protocol Constants & Binary Header (`SKS2`)

public enum SyncWireConstants {
    /// ASCII `"SKS2"` (`0x534B5332`).
    public static let magic: UInt32 = 0x534B_5332
    public static let protocolVersion: UInt8 = 2
    public static let headerSize: Int = 14
    /// Maximum single-frame payload (8 MiB) to guard against malformed frames or OOM.
    public static let maxPayloadLength: UInt32 = 8 * 1024 * 1024
    public static let bonjourServiceType: String = "_sonokeep-sync._tcp"
    /// Dedicated Bonjour service type advertised only while a single-use 6-digit pairing window is open.
    /// Keeps the ephemeral pairing TLS-PSK listener cryptographically isolated from the authenticated sync listener.
    public static let bonjourPairingServiceType: String = "_sonokeep-pair._tcp"
    public static let quicALPN: String = "sonokeep-sync-v2"
    public static let defaultChunkSize: Int = 512 * 1024
}

public struct SyncFrameFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }

    /// Payload uses compact binary envelope instead of pure JSON.
    public static let binaryPayload = SyncFrameFlags(rawValue: 0x0001)
    /// Marks the final frame of a multi-frame stream/file transfer.
    public static let endOfStream = SyncFrameFlags(rawValue: 0x0002)
    /// Reserved for future payload compression.
    public static let compressed = SyncFrameFlags(rawValue: 0x0004)
}

public enum SyncMessageType: UInt8, Codable, Sendable, Hashable, CaseIterable {
    case pairInit = 0x01
    case pairComplete = 0x02

    case hello = 0x10
    case scopeGet = 0x11
    case scopeUpdate = 0x12

    case changeLogReq = 0x20
    case changeLogResp = 0x21
    case mutationPush = 0x22
    case mutationAck = 0x23

    case fileChunkReq = 0x30
    case fileChunkResp = 0x31
    case artworkReq = 0x32
    case artworkResp = 0x33

    case storageFull = 0x40

    case studioLinkControl = 0x50
    case studioLinkMeters = 0x51
    case studioLinkHandoff = 0x52
    case sidecarSync = 0x53

    case error = 0x7F
}

public enum SyncWireError: Error, LocalizedError, Sendable, Equatable {
    case truncatedHeader(available: Int)
    case invalidMagic(UInt32)
    case unsupportedVersion(UInt8)
    case unknownMessageType(UInt8)
    case payloadTooLarge(UInt32)
    case truncatedPayload(expected: Int, available: Int)
    case malformedBinaryPayload(String)
    case encodingFailed(String)
    case decodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .truncatedHeader(let avail):
            return "Truncated SKS2 frame header (received \(avail) bytes, need \(SyncWireConstants.headerSize))."
        case .invalidMagic(let magic):
            return String(format: "Invalid SKS2 magic: 0x%08X", magic)
        case .unsupportedVersion(let ver):
            return "Unsupported SKS2 protocol version: \(ver)"
        case .unknownMessageType(let raw):
            return String(format: "Unknown SKS2 message type: 0x%02X", raw)
        case .payloadTooLarge(let len):
            return "SKS2 frame payload too large: \(len) bytes (max \(SyncWireConstants.maxPayloadLength))."
        case .truncatedPayload(let expected, let avail):
            return "Truncated SKS2 payload (expected \(expected) bytes, got \(avail))."
        case .malformedBinaryPayload(let detail):
            return "Malformed SKS2 binary payload: \(detail)"
        case .encodingFailed(let detail):
            return "SKS2 encoding failed: \(detail)"
        case .decodingFailed(let detail):
            return "SKS2 decoding failed: \(detail)"
        }
    }
}

/// 14-byte big-endian binary frame header:
/// `magic(u32) | version(u8) | msgType(u8) | streamID(u16) | flags(u16) | payloadLen(u32)`.
public struct SyncFrameHeader: Sendable, Hashable {
    public var magic: UInt32
    public var version: UInt8
    public var msgType: SyncMessageType
    public var streamID: UInt16
    public var flags: SyncFrameFlags
    public var payloadLen: UInt32

    public init(
        magic: UInt32 = SyncWireConstants.magic,
        version: UInt8 = SyncWireConstants.protocolVersion,
        msgType: SyncMessageType,
        streamID: UInt16 = 0,
        flags: SyncFrameFlags = [],
        payloadLen: UInt32
    ) {
        self.magic = magic
        self.version = version
        self.msgType = msgType
        self.streamID = streamID
        self.flags = flags
        self.payloadLen = payloadLen
    }

    public func encode() -> Data {
        var data = Data(capacity: SyncWireConstants.headerSize)
        var beMagic = magic.bigEndian
        withUnsafeBytes(of: &beMagic) { data.append(contentsOf: $0) }
        data.append(version)
        data.append(msgType.rawValue)
        var beStream = streamID.bigEndian
        withUnsafeBytes(of: &beStream) { data.append(contentsOf: $0) }
        var beFlags = flags.rawValue.bigEndian
        withUnsafeBytes(of: &beFlags) { data.append(contentsOf: $0) }
        var beLen = payloadLen.bigEndian
        withUnsafeBytes(of: &beLen) { data.append(contentsOf: $0) }
        return data
    }

    public static func decode(from data: Data) throws -> SyncFrameHeader {
        guard data.count >= SyncWireConstants.headerSize else {
            throw SyncWireError.truncatedHeader(available: data.count)
        }
        return try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else {
                throw SyncWireError.truncatedHeader(available: 0)
            }
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            let magic = (UInt32(ptr[0]) << 24)
                | (UInt32(ptr[1]) << 16)
                | (UInt32(ptr[2]) << 8)
                | UInt32(ptr[3])
            guard magic == SyncWireConstants.magic else {
                throw SyncWireError.invalidMagic(magic)
            }
            let version = ptr[4]
            guard version == SyncWireConstants.protocolVersion else {
                throw SyncWireError.unsupportedVersion(version)
            }
            let rawType = ptr[5]
            guard let msgType = SyncMessageType(rawValue: rawType) else {
                throw SyncWireError.unknownMessageType(rawType)
            }
            let streamID = (UInt16(ptr[6]) << 8) | UInt16(ptr[7])
            let rawFlags = (UInt16(ptr[8]) << 8) | UInt16(ptr[9])
            let payloadLen = (UInt32(ptr[10]) << 24)
                | (UInt32(ptr[11]) << 16)
                | (UInt32(ptr[12]) << 8)
                | UInt32(ptr[13])
            guard payloadLen <= SyncWireConstants.maxPayloadLength else {
                throw SyncWireError.payloadTooLarge(payloadLen)
            }
            return SyncFrameHeader(
                magic: magic,
                version: version,
                msgType: msgType,
                streamID: streamID,
                flags: SyncFrameFlags(rawValue: rawFlags),
                payloadLen: payloadLen
            )
        }
    }
}

/// Complete framed SKS2 wire message (14-byte header + payload).
public struct SyncFrame: Sendable, Hashable {
    public let header: SyncFrameHeader
    public let payload: Data

    public init(
        msgType: SyncMessageType,
        streamID: UInt16 = 0,
        flags: SyncFrameFlags = [],
        payload: Data = Data()
    ) throws {
        guard payload.count <= Int(SyncWireConstants.maxPayloadLength) else {
            throw SyncWireError.payloadTooLarge(UInt32(min(UInt64(UInt32.max), UInt64(payload.count))))
        }
        self.header = SyncFrameHeader(
            msgType: msgType,
            streamID: streamID,
            flags: flags,
            payloadLen: UInt32(payload.count)
        )
        self.payload = payload
    }

    public init(header: SyncFrameHeader, payload: Data) {
        self.header = header
        self.payload = payload
    }

    public func encode() -> Data {
        var out = Data(capacity: SyncWireConstants.headerSize + payload.count)
        out.append(header.encode())
        out.append(payload)
        return out
    }

    public static func decode(from data: Data) throws -> (frame: SyncFrame, bytesConsumed: Int) {
        let header = try SyncFrameHeader.decode(from: data)
        let total = SyncWireConstants.headerSize + Int(header.payloadLen)
        guard data.count >= total else {
            throw SyncWireError.truncatedPayload(
                expected: Int(header.payloadLen),
                available: data.count - SyncWireConstants.headerSize
            )
        }
        let payloadStart = data.index(data.startIndex, offsetBy: SyncWireConstants.headerSize)
        let payloadEnd = data.index(payloadStart, offsetBy: Int(header.payloadLen))
        let payload = Data(data[payloadStart..<payloadEnd])
        return (SyncFrame(header: header, payload: payload), total)
    }

    public static func makeJSONEncoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .millisecondsSince1970
        return enc
    }

    public static func makeJSONDecoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .millisecondsSince1970
        return dec
    }

    public static func json<T: Encodable>(
        msgType: SyncMessageType,
        streamID: UInt16 = 0,
        flags: SyncFrameFlags = [],
        body: T
    ) throws -> SyncFrame {
        let data: Data
        do {
            data = try makeJSONEncoder().encode(body)
        } catch {
            throw SyncWireError.encodingFailed(error.localizedDescription)
        }
        return try SyncFrame(msgType: msgType, streamID: streamID, flags: flags, payload: data)
    }

    public func decodeJSON<T: Decodable>(_ type: T.Type) throws -> T {
        do {
            // Damaged text can stop the decoder on some systems. Reading a long page of songs twice would slow every sync down,
            // and those come only from a device that is paired already.
            if payload.count <= 65_536 { try PortableSetupBundle.validateJSONTextBytes(payload) }
            return try Self.makeJSONDecoder().decode(type, from: payload)
        } catch {
            throw SyncWireError.decodingFailed(error.localizedDescription)
        }
    }

    /// Encodes a compact binary payload (`metaLen(u32 BE) | metaJSON | rawBytes`) for zero-base64 bulk transfer.
    public static func binary<Meta: Encodable>(
        msgType: SyncMessageType,
        streamID: UInt16 = 0,
        flags: SyncFrameFlags = [],
        meta: Meta,
        rawBytes: Data
    ) throws -> SyncFrame {
        let metaData: Data
        do {
            metaData = try makeJSONEncoder().encode(meta)
        } catch {
            throw SyncWireError.encodingFailed(error.localizedDescription)
        }
        var payload = Data(capacity: 4 + metaData.count + rawBytes.count)
        var beMetaLen = UInt32(metaData.count).bigEndian
        withUnsafeBytes(of: &beMetaLen) { payload.append(contentsOf: $0) }
        payload.append(metaData)
        payload.append(rawBytes)
        return try SyncFrame(
            msgType: msgType,
            streamID: streamID,
            flags: flags.union(.binaryPayload),
            payload: payload
        )
    }

    public func decodeBinary<Meta: Decodable>(_ metaType: Meta.Type) throws -> (meta: Meta, rawBytes: Data) {
        guard payload.count >= 4 else {
            throw SyncWireError.malformedBinaryPayload("Missing 4-byte metadata length prefix")
        }
        let metaLen: Int = payload.withUnsafeBytes { raw in
            let p = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
            let len = (UInt32(p[0]) << 24) | (UInt32(p[1]) << 16) | (UInt32(p[2]) << 8) | UInt32(p[3])
            return Int(len)
        }
        guard metaLen >= 0, 4 + metaLen <= payload.count else {
            throw SyncWireError.malformedBinaryPayload("Declared metadata length \(metaLen) exceeds payload \(payload.count)")
        }
        let metaStart = payload.index(payload.startIndex, offsetBy: 4)
        let metaEnd = payload.index(metaStart, offsetBy: metaLen)
        let metaData = Data(payload[metaStart..<metaEnd])
        let rawBytes = Data(payload[metaEnd..<payload.endIndex])
        let meta: Meta
        do {
            try PortableSetupBundle.validateJSONTextBytes(metaData)
            meta = try Self.makeJSONDecoder().decode(metaType, from: metaData)
        } catch {
            throw SyncWireError.decodingFailed(error.localizedDescription)
        }
        return (meta, rawBytes)
    }
}

// MARK: - Protocol Message Envelopes

public struct SyncPairInitMessage: Codable, Sendable, Hashable {
    public let clientPeerID: String
    public let clientDisplayName: String
    public let clientDeviceModel: String
    public let clientEphemeralPublicKey: Data
    public let clientNonce: Data
    public let codeProof: Data

    public init(
        clientPeerID: String,
        clientDisplayName: String,
        clientDeviceModel: String,
        clientEphemeralPublicKey: Data,
        clientNonce: Data,
        codeProof: Data
    ) {
        self.clientPeerID = clientPeerID
        self.clientDisplayName = clientDisplayName
        self.clientDeviceModel = clientDeviceModel
        self.clientEphemeralPublicKey = clientEphemeralPublicKey
        self.clientNonce = clientNonce
        self.codeProof = codeProof
    }
}

public struct SyncPairCompleteMessage: Codable, Sendable, Hashable {
    public let serverPeerID: String
    public let serverDisplayName: String
    public let serverDeviceModel: String
    public let serverEphemeralPublicKey: Data
    public let serverNonce: Data
    public let serverProof: Data
    public let syncPort: UInt16

    public init(
        serverPeerID: String,
        serverDisplayName: String,
        serverDeviceModel: String,
        serverEphemeralPublicKey: Data,
        serverNonce: Data,
        serverProof: Data,
        syncPort: UInt16
    ) {
        self.serverPeerID = serverPeerID
        self.serverDisplayName = serverDisplayName
        self.serverDeviceModel = serverDeviceModel
        self.serverEphemeralPublicKey = serverEphemeralPublicKey
        self.serverNonce = serverNonce
        self.serverProof = serverProof
        self.syncPort = syncPort
    }
}

public struct SyncHelloMessage: Codable, Sendable, Hashable {
    public let peerID: String
    public let displayName: String
    public let deviceModel: String
    public let protocolVersion: UInt8
    public let capabilities: [String]
    public let latestChangeSeq: Int64
    public let availableStorageBytes: Int64?
    public let peerAuthProof: Data?

    public init(
        peerID: String,
        displayName: String,
        deviceModel: String,
        protocolVersion: UInt8 = SyncWireConstants.protocolVersion,
        capabilities: [String] = ["tcp-pool", "quic", "aac256", "studio-sync"],
        latestChangeSeq: Int64 = 0,
        availableStorageBytes: Int64? = nil,
        peerAuthProof: Data? = nil
    ) {
        self.peerID = peerID
        self.displayName = displayName
        self.deviceModel = deviceModel
        self.protocolVersion = protocolVersion
        self.capabilities = capabilities
        self.latestChangeSeq = latestChangeSeq
        self.availableStorageBytes = availableStorageBytes
        self.peerAuthProof = peerAuthProof
    }
}

public struct SyncScopeGetMessage: Codable, Sendable, Hashable {
    public let peerID: String
    public init(peerID: String) { self.peerID = peerID }
}

public struct SyncScopeUpdateMessage: Codable, Sendable, Hashable {
    public let peerID: String
    public let scope: SyncScopeConfiguration

    public init(peerID: String, scope: SyncScopeConfiguration) {
        self.peerID = peerID
        self.scope = scope
    }
}

public struct SyncScopeResponseMessage: Codable, Sendable, Hashable {
    public let scope: SyncScopeConfiguration
    public let matchedTrackCount: Int
    public let estimatedTransferBytes: Int64
    public let skippedUnsupportedCount: Int
    public let skippedUnsupportedSummary: String?
    /// Differs whenever a choice such as "most played", a smart playlist or a space limit selects other songs. `nil` for choices that
    /// change only together with a song or a playlist, and from a Mac that does not send it.
    public let selection: String?

    public init(
        scope: SyncScopeConfiguration,
        matchedTrackCount: Int = 0,
        estimatedTransferBytes: Int64 = 0,
        skippedUnsupportedCount: Int = 0,
        skippedUnsupportedSummary: String? = nil,
        selection: String? = nil
    ) {
        self.scope = scope
        self.matchedTrackCount = matchedTrackCount
        self.estimatedTransferBytes = estimatedTransferBytes
        self.skippedUnsupportedCount = skippedUnsupportedCount
        self.skippedUnsupportedSummary = skippedUnsupportedSummary
        self.selection = selection
    }
}

public struct SyncChangeLogRequestMessage: Codable, Sendable, Hashable {
    /// Most change-log entries a server returns for one request.
    public static let maxLimit = 10_000

    public let afterSeq: Int64
    public let limit: Int
    /// Asks for the full scoped snapshot, split into pages: `""` for the first page, then each response's
    /// `nextSnapshotCursor`. `nil` keeps the original unpaged behavior.
    public let snapshotCursor: String?
    /// The device joins a playlist that comes in several parts. Older versions do not send it and get every playlist whole.
    public let acceptsPlaylistParts: Bool?

    public init(afterSeq: Int64, limit: Int = 2000, snapshotCursor: String? = nil, acceptsPlaylistParts: Bool? = nil) {
        self.acceptsPlaylistParts = acceptsPlaylistParts
        self.afterSeq = afterSeq
        self.limit = max(1, min(Self.maxLimit, limit))
        self.snapshotCursor = snapshotCursor
    }

    private enum CodingKeys: String, CodingKey {
        case afterSeq, limit, snapshotCursor, acceptsPlaylistParts
    }

    /// Decodes through the clamping initializer, because the values come from another device.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            afterSeq: try c.decode(Int64.self, forKey: .afterSeq),
            limit: try c.decode(Int.self, forKey: .limit),
            snapshotCursor: try c.decodeIfPresent(String.self, forKey: .snapshotCursor),
            acceptsPlaylistParts: try c.decodeIfPresent(Bool.self, forKey: .acceptsPlaylistParts)
        )
    }
}

/// Timestamped cross-device Studio Appearance & Studio Profiles payload synced over SKS2 Wi-Fi (Mac <-> iPhone/iPad).
/// Free cosmetics apply everywhere; Studio Pass cosmetics stay dormant on unentitled peers and activate
/// automatically on any Mac, iPhone, or iPad sharing the Universal Purchase entitlement.
/// Preview drafts and local accessibility settings (Reduce Motion, Haptics, OLED contrast) are never synced.
public struct SyncedStudioCustomisation: Codable, Sendable, Hashable {
    public let appearance: StudioAppearancePreferences
    public let updatedAt: Date
    public let originDeviceID: String
    public let activeProfileID: UUID?
    public let profiles: [StudioProfileDocument]?
    public let deletedProfileTombstones: [UUID: Date]?
    public let artworkFrame: StudioArtworkFrameStyle?
    public let widgetSkin: StudioWidgetSkinStyle?

    public init(
        appearance: StudioAppearancePreferences,
        updatedAt: Date,
        originDeviceID: String,
        activeProfileID: UUID? = nil,
        profiles: [StudioProfileDocument]? = nil,
        deletedProfileTombstones: [UUID: Date]? = nil,
        artworkFrame: StudioArtworkFrameStyle? = nil,
        widgetSkin: StudioWidgetSkinStyle? = nil
    ) {
        self.appearance = appearance
        self.updatedAt = updatedAt
        self.originDeviceID = originDeviceID
        self.activeProfileID = activeProfileID
        self.profiles = profiles
        self.deletedProfileTombstones = deletedProfileTombstones
        self.artworkFrame = artworkFrame
        self.widgetSkin = widgetSkin
    }

    private enum CodingKeys: String, CodingKey {
        case appearance, updatedAt, originDeviceID, activeProfileID, profiles, deletedProfileTombstones, artworkFrame, widgetSkin
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.appearance = try c.decode(StudioAppearancePreferences.self, forKey: .appearance)
        self.updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        self.originDeviceID = try c.decode(String.self, forKey: .originDeviceID)
        self.activeProfileID = try c.decodeIfPresent(UUID.self, forKey: .activeProfileID)
        self.profiles = try c.decodeIfPresent([StudioProfileDocument].self, forKey: .profiles)
        self.deletedProfileTombstones = try c.decodeIfPresent([UUID: Date].self, forKey: .deletedProfileTombstones)
        self.artworkFrame = try c.decodeIfPresent(StudioArtworkFrameStyle.self, forKey: .artworkFrame)
        self.widgetSkin = try c.decodeIfPresent(StudioWidgetSkinStyle.self, forKey: .widgetSkin)
    }

    /// Deterministic LWW conflict check (millisecond precision, lexical `originDeviceID` tie-break).
    public static func shouldApply(
        incoming: SyncedStudioCustomisation,
        localUpdatedAt: Date?,
        localOriginDeviceID: String
    ) -> Bool {
        let incomingMs = Int64(clamped: (incoming.updatedAt.timeIntervalSince1970 * 1000.0).rounded())
        guard let localUpdatedAt else {
            return incomingMs > 0
        }
        let localMs = Int64(clamped: (localUpdatedAt.timeIntervalSince1970 * 1000.0).rounded())
        if incomingMs != localMs {
            return incomingMs > localMs
        }
        return incoming.originDeviceID > localOriginDeviceID
    }
}

public struct SyncChangeLogResponseMessage: Codable, Sendable, Hashable {
    public let entries: [ChangeLogEntry]
    public let latestSeq: Int64
    public let hasMore: Bool
    public let tracks: [Track]
    public let manualPlaylists: [ManualPlaylist]
    public let smartPlaylists: [SmartPlaylist]
    public let studioCustomisation: SyncedStudioCustomisation?
    /// Entry-level form of `manualPlaylists` (stable entry IDs and tombstones), so removals and moves made on the
    /// server merge correctly. Empty when the server does not send it.
    public let playlistSnapshots: [SyncPlaylistSnapshot]
    /// Set while more pages of a paged snapshot remain. Send it back as `snapshotCursor`.
    public let nextSnapshotCursor: String?
    /// Songs in `tracks` that the space limit leaves out. A device that has them wants their edits, others skip them.
    public let leftOutByLimit: Set<UUID>

    public init(
        entries: [ChangeLogEntry],
        latestSeq: Int64,
        hasMore: Bool = false,
        tracks: [Track] = [],
        manualPlaylists: [ManualPlaylist] = [],
        smartPlaylists: [SmartPlaylist] = [],
        studioCustomisation: SyncedStudioCustomisation? = nil,
        playlistSnapshots: [SyncPlaylistSnapshot] = [],
        nextSnapshotCursor: String? = nil,
        leftOutByLimit: Set<UUID> = []
    ) {
        self.entries = entries
        self.latestSeq = latestSeq
        self.hasMore = hasMore
        self.tracks = tracks
        self.manualPlaylists = manualPlaylists
        self.smartPlaylists = smartPlaylists
        self.studioCustomisation = studioCustomisation
        self.playlistSnapshots = playlistSnapshots
        self.nextSnapshotCursor = nextSnapshotCursor
        self.leftOutByLimit = leftOutByLimit
    }

    private enum CodingKeys: String, CodingKey {
        case entries, latestSeq, hasMore, tracks, manualPlaylists, smartPlaylists, studioCustomisation
        case playlistSnapshots, nextSnapshotCursor, leftOutByLimit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.entries = try c.decode([ChangeLogEntry].self, forKey: .entries)
        self.latestSeq = try c.decode(Int64.self, forKey: .latestSeq)
        self.hasMore = try c.decode(Bool.self, forKey: .hasMore)
        self.tracks = try c.decode([Track].self, forKey: .tracks)
        self.manualPlaylists = try c.decode([ManualPlaylist].self, forKey: .manualPlaylists)
        self.smartPlaylists = try c.decode([SmartPlaylist].self, forKey: .smartPlaylists)
        self.studioCustomisation = try c.decodeIfPresent(SyncedStudioCustomisation.self, forKey: .studioCustomisation)
        self.playlistSnapshots = try c.decodeIfPresent([SyncPlaylistSnapshot].self, forKey: .playlistSnapshots) ?? []
        self.nextSnapshotCursor = try c.decodeIfPresent(String.self, forKey: .nextSnapshotCursor)
        self.leftOutByLimit = try c.decodeIfPresent(Set<UUID>.self, forKey: .leftOutByLimit) ?? []
    }
}

public struct SyncMutationPushMessage: Codable, Sendable, Hashable {
    public let batchID: UUID
    public let originDeviceID: String
    public let playDeltas: [SyncPlayCountDelta]
    public let ratingUpdates: [SyncRatingUpdate]
    public let lovedUpdates: [SyncLovedUpdate]
    public let playlistSnapshots: [SyncPlaylistSnapshot]
    public let tagEdits: [SyncTrackTagEdit]
    public let studioCustomisation: SyncedStudioCustomisation?
    public let deletedManualPlaylistIDs: [UUID]
    public let smartPlaylists: [SmartPlaylist]
    public let deletedSmartPlaylistIDs: [UUID]

    public init(
        batchID: UUID = UUID(),
        originDeviceID: String,
        playDeltas: [SyncPlayCountDelta] = [],
        ratingUpdates: [SyncRatingUpdate] = [],
        lovedUpdates: [SyncLovedUpdate] = [],
        playlistSnapshots: [SyncPlaylistSnapshot] = [],
        tagEdits: [SyncTrackTagEdit] = [],
        studioCustomisation: SyncedStudioCustomisation? = nil,
        deletedManualPlaylistIDs: [UUID] = [],
        smartPlaylists: [SmartPlaylist] = [],
        deletedSmartPlaylistIDs: [UUID] = []
    ) {
        self.batchID = batchID
        self.originDeviceID = originDeviceID
        self.playDeltas = playDeltas
        self.ratingUpdates = ratingUpdates
        self.lovedUpdates = lovedUpdates
        self.playlistSnapshots = playlistSnapshots
        self.tagEdits = tagEdits
        self.studioCustomisation = studioCustomisation
        self.deletedManualPlaylistIDs = deletedManualPlaylistIDs
        self.smartPlaylists = smartPlaylists
        self.deletedSmartPlaylistIDs = deletedSmartPlaylistIDs
    }

    private enum CodingKeys: String, CodingKey {
        case batchID, originDeviceID, playDeltas, ratingUpdates, lovedUpdates, playlistSnapshots, tagEdits, studioCustomisation
        case deletedManualPlaylistIDs, smartPlaylists, deletedSmartPlaylistIDs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.batchID = try c.decode(UUID.self, forKey: .batchID)
        self.originDeviceID = try c.decode(String.self, forKey: .originDeviceID)
        self.playDeltas = try c.decode([SyncPlayCountDelta].self, forKey: .playDeltas)
        self.ratingUpdates = try c.decode([SyncRatingUpdate].self, forKey: .ratingUpdates)
        self.lovedUpdates = try c.decode([SyncLovedUpdate].self, forKey: .lovedUpdates)
        self.playlistSnapshots = try c.decode([SyncPlaylistSnapshot].self, forKey: .playlistSnapshots)
        self.tagEdits = try c.decode([SyncTrackTagEdit].self, forKey: .tagEdits)
        self.studioCustomisation = try c.decodeIfPresent(SyncedStudioCustomisation.self, forKey: .studioCustomisation)
        self.deletedManualPlaylistIDs = try c.decodeIfPresent([UUID].self, forKey: .deletedManualPlaylistIDs) ?? []
        self.smartPlaylists = try c.decodeIfPresent([SmartPlaylist].self, forKey: .smartPlaylists) ?? []
        self.deletedSmartPlaylistIDs = try c.decodeIfPresent([UUID].self, forKey: .deletedSmartPlaylistIDs) ?? []
    }
}

public struct SyncMutationAckMessage: Codable, Sendable, Hashable {
    public let batchID: UUID
    public let alreadyApplied: Bool
    public let appliedCount: Int
    public let serverLatestSeq: Int64

    public init(
        batchID: UUID,
        alreadyApplied: Bool = false,
        appliedCount: Int,
        serverLatestSeq: Int64
    ) {
        self.batchID = batchID
        self.alreadyApplied = alreadyApplied
        self.appliedCount = appliedCount
        self.serverLatestSeq = serverLatestSeq
    }
}

public struct SyncFileChunkRequestMessage: Codable, Sendable, Hashable {
    public let contentSHA256: String
    public let byteOffset: Int64
    public let maxLength: Int
    public let preferAAC256: Bool
    /// Which device asks. With several paired devices the connection for songs does not tell. Anybody with a key can write
    /// anything here, so it only decides about "Cancel" and what is shown, never about rights.
    public let peerID: String?

    public init(
        contentSHA256: String,
        byteOffset: Int64,
        maxLength: Int = SyncWireConstants.defaultChunkSize,
        preferAAC256: Bool = false,
        peerID: String? = nil
    ) {
        self.peerID = peerID
        self.contentSHA256 = contentSHA256
        self.byteOffset = max(0, byteOffset)
        self.maxLength = max(1, min(maxLength, Int(SyncWireConstants.maxPayloadLength) - 4096))
        self.preferAAC256 = preferAAC256
    }

    private enum CodingKeys: String, CodingKey {
        case contentSHA256, byteOffset, maxLength, preferAAC256, peerID
    }

    /// Decodes through the clamping initializer, because the values come from another device.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            contentSHA256: try c.decode(String.self, forKey: .contentSHA256),
            byteOffset: try c.decode(Int64.self, forKey: .byteOffset),
            maxLength: try c.decode(Int.self, forKey: .maxLength),
            preferAAC256: try c.decode(Bool.self, forKey: .preferAAC256),
            peerID: try c.decodeIfPresent(String.self, forKey: .peerID)
        )
    }
}

public struct SyncFileChunkMeta: Codable, Sendable, Hashable {
    public let contentSHA256: String
    public let byteOffset: Int64
    public let totalBytes: Int64
    public let isEOF: Bool
    public let fileSHA256: String
    public let isTranscodedAAC256: Bool
    public let chunkSHA256: String

    public init(
        contentSHA256: String,
        byteOffset: Int64,
        totalBytes: Int64,
        isEOF: Bool,
        fileSHA256: String,
        isTranscodedAAC256: Bool = false,
        chunkSHA256: String
    ) {
        self.contentSHA256 = contentSHA256
        self.byteOffset = byteOffset
        self.totalBytes = totalBytes
        self.isEOF = isEOF
        self.fileSHA256 = fileSHA256
        self.isTranscodedAAC256 = isTranscodedAAC256
        self.chunkSHA256 = chunkSHA256
    }
}

public struct SyncFileChunkResponseMessage: Sendable, Hashable {
    public let meta: SyncFileChunkMeta
    public let chunkData: Data

    public init(meta: SyncFileChunkMeta, chunkData: Data) {
        self.meta = meta
        self.chunkData = chunkData
    }

    public func toFrame(streamID: UInt16 = 0) throws -> SyncFrame {
        var flags: SyncFrameFlags = [.binaryPayload]
        if meta.isEOF { flags.insert(.endOfStream) }
        return try SyncFrame.binary(
            msgType: .fileChunkResp,
            streamID: streamID,
            flags: flags,
            meta: meta,
            rawBytes: chunkData
        )
    }

    public static func fromFrame(_ frame: SyncFrame) throws -> SyncFileChunkResponseMessage {
        let (meta, raw) = try frame.decodeBinary(SyncFileChunkMeta.self)
        return SyncFileChunkResponseMessage(meta: meta, chunkData: raw)
    }
}

public extension SyncPlaylistSnapshot {
    /// Returns this snapshot updated to match an edited `playlist`. Tracks that stayed keep their entry IDs, new
    /// tracks get entries, removed tracks become tombstones, and an order key changes only when it has to.
    /// `self` must be the state before the edit: each change is stamped later than what it replaces, so the edit
    /// wins the merge even when the other device's clock runs ahead.
    /// `absentTrackIDs` are songs that are not on this device: deleting a song from the device also takes it out of the
    /// playlists stored there, which is no edit of the playlist, so their entries stay.
    func reconciled(
        with playlist: ManualPlaylist, originDeviceID editorID: String, absentTrackIDs: Set<UUID> = []
    ) -> SyncPlaylistSnapshot {
        let absent = absentTrackIDs.subtracting(playlist.trackIDs)
        guard liveTrackIDs.filter({ !absent.contains($0) }) != playlist.trackIDs
                || name != playlist.name
                || description != playlist.description else {
            return self
        }
        let editedAt = playlist.dateModified
        let live = entries.filter { !$0.isDeleted }.sorted { lhs, rhs in
            if lhs.orderKey != rhs.orderKey { return lhs.orderKey < rhs.orderKey }
            if lhs.addedAt != rhs.addedAt { return lhs.addedAt < rhs.addedAt }
            return lhs.entryID.uuidString < rhs.entryID.uuidString
        }
        var unmatched: [UUID: [SyncPlaylistEntry]] = [:]
        for entry in live.reversed() where !absent.contains(entry.trackID) {
            unmatched[entry.trackID, default: []].append(entry)
        }

        var next = entries.filter { $0.isDeleted || absent.contains($0.trackID) }
        var lastOrderKey = 0.0
        for trackID in playlist.trackIDs {
            if var entry = unmatched[trackID]?.popLast() {
                if entry.orderKey <= lastOrderKey {
                    entry.orderKey = lastOrderKey + 1000.0
                    entry.updatedAt = SyncMergeEngine.nextMonotonicTimestamp(after: entry.effectiveTimestamp, now: editedAt)
                    entry.originDeviceID = editorID
                }
                lastOrderKey = entry.orderKey
                next.append(entry)
            } else {
                lastOrderKey += 1000.0
                next.append(SyncPlaylistEntry(
                    trackID: trackID,
                    orderKey: lastOrderKey,
                    addedAt: editedAt,
                    originDeviceID: editorID
                ))
            }
        }
        for var removed in unmatched.values.joined() {
            removed.deletedAt = SyncMergeEngine.nextMonotonicTimestamp(after: removed.effectiveTimestamp, now: editedAt)
            removed.originDeviceID = editorID
            next.append(removed)
        }

        // Only a new name or description gets a new time. Otherwise adding a song here undoes a new name given there.
        let renamed = name != playlist.name || description != playlist.description
        return SyncPlaylistSnapshot(
            playlistID: playlistID,
            name: playlist.name,
            description: playlist.description,
            metadataUpdatedAt: renamed
                ? SyncMergeEngine.nextMonotonicTimestamp(after: metadataUpdatedAt, now: editedAt) : metadataUpdatedAt,
            originDeviceID: renamed ? editorID : originDeviceID,
            entries: next
        )
    }
}

public extension SyncPlaylistSnapshot {
    /// Entries in one message. One takes up to 270 bytes, and a message holds 8 MiB.
    static let maxEntriesInPart = 15_000

    /// A long playlist in pieces that each fit into a message. All entries of a song stay together: merging takes an entry
    /// that only one side has for the same one as an entry of that song on the other side.
    func parts(maxEntries: Int = maxEntriesInPart) -> [SyncPlaylistSnapshot] {
        guard entries.count > maxEntries else { return [self] }
        var order: [UUID] = []
        var entriesBySong: [UUID: [SyncPlaylistEntry]] = [:]
        for entry in entries {
            if entriesBySong[entry.trackID] == nil { order.append(entry.trackID) }
            entriesBySong[entry.trackID, default: []].append(entry)
        }
        var parts: [SyncPlaylistSnapshot] = []
        var part = self
        part.entries = []
        for song in order {
            let more = entriesBySong[song] ?? []
            if !part.entries.isEmpty, part.entries.count + more.count > maxEntries {
                parts.append(part)
                part.entries = []
            }
            part.entries.append(contentsOf: more)
        }
        parts.append(part)
        return parts
    }

    /// The same entries for the songs that take the place of others (old ID → new ID). A new entry instead would leave the old one
    /// in the playlist on the other side, for a song that nobody has.
    func replacingSongs(_ songs: [UUID: UUID], originDeviceID: String, now: Date = Date()) -> SyncPlaylistSnapshot {
        var next = self
        for place in next.entries.indices {
            let entry = next.entries[place]
            guard !entry.isDeleted, let song = songs[entry.trackID] else { continue }
            next.entries[place].trackID = song
            next.entries[place].updatedAt = SyncMergeEngine.nextMonotonicTimestamp(after: entry.effectiveTimestamp, now: now)
            next.entries[place].originDeviceID = originDeviceID
        }
        return next
    }

    /// The playlists of several messages, each whole again.
    static func joined(_ pieces: [SyncPlaylistSnapshot]) -> [SyncPlaylistSnapshot] {
        var whole: [SyncPlaylistSnapshot] = []
        var places: [UUID: Int] = [:]
        var known: [UUID: Set<UUID>] = [:]
        for piece in pieces {
            guard let place = places[piece.playlistID] else {
                places[piece.playlistID] = whole.count
                whole.append(piece)
                continue
            }
            var ids = known[piece.playlistID] ?? Set(whole[place].entries.map(\.entryID))
            for entry in piece.entries where ids.insert(entry.entryID).inserted { whole[place].entries.append(entry) }
            known[piece.playlistID] = ids
        }
        return whole
    }
}

public struct SyncArtworkRequestMessage: Codable, Sendable, Hashable {
    public let artworkSHA256: String
    public init(artworkSHA256: String) { self.artworkSHA256 = artworkSHA256 }
}

public struct SyncArtworkMeta: Codable, Sendable, Hashable {
    public let artworkSHA256: String
    public let mimeType: String
    public let width: Int
    public let height: Int
    public let byteCount: Int

    public init(artworkSHA256: String, mimeType: String, width: Int, height: Int, byteCount: Int) {
        self.artworkSHA256 = artworkSHA256
        self.mimeType = mimeType
        self.width = width
        self.height = height
        self.byteCount = byteCount
    }
}

public struct SyncArtworkResponseMessage: Sendable, Hashable {
    public let meta: SyncArtworkMeta
    public let imageData: Data

    public init(meta: SyncArtworkMeta, imageData: Data) {
        self.meta = meta
        self.imageData = imageData
    }

    public func toFrame(streamID: UInt16 = 0) throws -> SyncFrame {
        try SyncFrame.binary(
            msgType: .artworkResp,
            streamID: streamID,
            flags: [.binaryPayload, .endOfStream],
            meta: meta,
            rawBytes: imageData
        )
    }

    public static func fromFrame(_ frame: SyncFrame) throws -> SyncArtworkResponseMessage {
        let (meta, raw) = try frame.decodeBinary(SyncArtworkMeta.self)
        return SyncArtworkResponseMessage(meta: meta, imageData: raw)
    }
}

public struct SyncStorageFullMessage: Codable, Sendable, Hashable {
    public let requiredBytes: Int64
    public let availableBytes: Int64
    public let shortfallBytes: Int64
    public let pausedContentSHA256: String?

    public init(
        requiredBytes: Int64,
        availableBytes: Int64,
        pausedContentSHA256: String? = nil
    ) {
        self.requiredBytes = max(0, requiredBytes)
        self.availableBytes = max(0, availableBytes)
        self.shortfallBytes = max(0, requiredBytes - availableBytes)
        self.pausedContentSHA256 = pausedContentSHA256
    }
}

public enum SyncErrorCode: String, Codable, Sendable, Hashable {
    case protocolViolation
    case unauthorized
    case pairingExpired
    case pairingInvalidCode
    case pairingLockedOut
    case pairingAlreadyUsed
    case fileNotFound
    case artworkNotFound
    case checksumMismatch
    case storageFull
    case unsupportedFormat
    case internalError
    /// Somebody pressed Cancel on the Mac.
    case stopped
}

public struct SyncErrorMessage: Codable, Sendable, Hashable, Error, LocalizedError {
    public let code: SyncErrorCode
    public let message: String
    public let retryable: Bool

    public var errorDescription: String? { "[\(code.rawValue)] \(message)" }

    public init(code: SyncErrorCode, message: String, retryable: Bool = false) {
        self.code = code
        self.message = message
        self.retryable = retryable
    }
}

// MARK: - Network.framework NWProtocolFramerImplementation (`SyncFramer`)

/// Native `Network.framework` length-prefixed binary framer for SKS2 (`0x534B5332`) messages.
public final class SyncFramer: NWProtocolFramerImplementation {
    public static let label: String = "SonoKeepSyncFramerV2"
    public static let definition = NWProtocolFramer.Definition(implementation: SyncFramer.self)

    public required init(framer: NWProtocolFramer.Instance) {}

    public func start(framer: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult {
        .ready
    }

    public func wakeup(framer: NWProtocolFramer.Instance) {}
    public func stop(framer: NWProtocolFramer.Instance) -> Bool { true }
    public func cleanup(framer: NWProtocolFramer.Instance) {}

    public func handleInput(framer: NWProtocolFramer.Instance) -> Int {
        while true {
            var parsedHeader: SyncFrameHeader?
            var protocolFailed = false

            let parsed = framer.parseInput(
                minimumIncompleteLength: SyncWireConstants.headerSize,
                maximumLength: SyncWireConstants.headerSize
            ) { buffer, _ -> Int in
                guard let buffer, buffer.count >= SyncWireConstants.headerSize else {
                    return 0
                }
                let data = Data(bytes: buffer.baseAddress!, count: SyncWireConstants.headerSize)
                do {
                    parsedHeader = try SyncFrameHeader.decode(from: data)
                    return SyncWireConstants.headerSize
                } catch {
                    protocolFailed = true
                    return 0
                }
            }

            if protocolFailed {
                framer.markFailed(error: .posix(.EBADMSG))
                return 0
            }

            guard parsed, let header = parsedHeader else {
                return SyncWireConstants.headerSize
            }

            let message = NWProtocolFramer.Message(syncHeader: header)
            if !framer.deliverInputNoCopy(length: Int(header.payloadLen), message: message, isComplete: true) {
                return 0
            }
        }
    }

    public func handleOutput(
        framer: NWProtocolFramer.Instance,
        message: NWProtocolFramer.Message,
        messageLength: Int,
        isComplete: Bool
    ) {
        let msgType = message.syncMessageType ?? .error
        let streamID = message.syncStreamID
        let flags = message.syncFlags
        let header = SyncFrameHeader(
            msgType: msgType,
            streamID: streamID,
            flags: flags,
            payloadLen: UInt32(max(0, messageLength))
        )
        framer.writeOutput(data: header.encode())
        do {
            try framer.writeOutputNoCopy(length: messageLength)
        } catch {
            framer.markFailed(error: .posix(.EIO))
        }
    }
}

public extension NWProtocolFramer.Message {
    private static let headerKey = "sks2Header"

    convenience init(syncHeader: SyncFrameHeader) {
        self.init(definition: SyncFramer.definition)
        self[Self.headerKey] = syncHeader
    }

    convenience init(
        syncMessageType: SyncMessageType,
        streamID: UInt16 = 0,
        flags: SyncFrameFlags = [],
        payloadLen: UInt32 = 0
    ) {
        self.init(
            syncHeader: SyncFrameHeader(
                msgType: syncMessageType,
                streamID: streamID,
                flags: flags,
                payloadLen: payloadLen
            )
        )
    }

    var syncHeader: SyncFrameHeader? {
        self[Self.headerKey] as? SyncFrameHeader
    }

    var syncMessageType: SyncMessageType? {
        syncHeader?.msgType
    }

    var syncStreamID: UInt16 {
        syncHeader?.streamID ?? 0
    }

    var syncFlags: SyncFrameFlags {
        syncHeader?.flags ?? []
    }
}
