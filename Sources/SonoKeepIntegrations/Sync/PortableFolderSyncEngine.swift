#if os(macOS)
import AppKit
import AudioToolbox
import AVFoundation
import Darwin
import Foundation
import ImageIO
import SonoKeepAudio
import SonoKeepCore
import SonoKeepMetadata
import UniformTypeIdentifiers

// MARK: - Portable & Folder Sync Models

public enum PortableDeviceKind: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case portablePlayer
    case sonyWalkman
    case fiioHibyDAP
    case astellKern
    case sdCard
    case usbDrive
    case carDrive
    case rockboxIPod

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .portablePlayer: return String(localized: "Portable Player / DAP")
        case .sonyWalkman: return String(localized: "Sony Walkman (NW-A / WM / ZX)")
        case .fiioHibyDAP: return String(localized: "FiiO / HiBy / Shanling DAP")
        case .astellKern: return String(localized: "Astell&Kern DAP")
        case .sdCard: return String(localized: "SD Card")
        case .usbDrive: return String(localized: "USB Drive")
        case .carDrive: return String(localized: "Car Drive")
        case .rockboxIPod: return String(localized: "Rockbox iPod")
        }
    }

    public var systemImage: String {
        switch self {
        case .portablePlayer, .sonyWalkman, .fiioHibyDAP, .astellKern: return "hifispeaker"
        case .sdCard: return "sdcard"
        case .usbDrive: return "externaldrive"
        case .carDrive: return "car"
        case .rockboxIPod: return "ipodclassic"
        }
    }

    public var shortSubtitle: String {
        switch self {
        case .portablePlayer: return String(localized: "DAP folder sync with playlists and cover art")
        case .sonyWalkman: return String(localized: "MUSIC/ root, baseline 600px JPEG art & Walkman-safe relative M3U8 playlists")
        case .fiioHibyDAP: return String(localized: "Bit-exact hi-res FLAC/DSD folder sync with 1000px art & Playlists/*.m3u8")
        case .astellKern: return String(localized: "Hi-res FLAC/DSD sync with 800px baseline JPEG art & relative playlists")
        case .sdCard: return String(localized: "FAT32-safe incremental SD card sync")
        case .usbDrive: return String(localized: "Incremental USB drive folder sync")
        case .carDrive: return String(localized: "Car head unit compatible filenames, AAC/MP3, root playlists")
        case .rockboxIPod: return String(localized: "Folder sync with /Playlists/*.m3u8 and cover.jpg for Rockbox")
        }
    }
}

public enum PortableTranscodeRule: Codable, Sendable, Hashable {
    case keepOriginal
    case transcodeLosslessToAAC(bitrateKbps: Int)
    case transcodeHiResToALAC16_44
    case transcodeIncompatibleToALAC

    public var ruleKey: String {
        switch self {
        case .keepOriginal: return "keep_original"
        case .transcodeLosslessToAAC(let kbps): return "lossless_to_aac_\(kbps)"
        case .transcodeHiResToALAC16_44: return "hires_to_alac_16_44"
        case .transcodeIncompatibleToALAC: return "incompatible_to_alac"
        }
    }

    public var displayName: String {
        switch self {
        case .keepOriginal: return String(localized: "Keep original files")
        case .transcodeLosslessToAAC(let kbps): return String(localized: "Transcode lossless to AAC \(kbps) kbps")
        case .transcodeHiResToALAC16_44: return String(localized: "Downsample hi-res to 16/44.1 ALAC")
        case .transcodeIncompatibleToALAC: return String(localized: "Keep FLAC/ALAC/MP3/AAC, convert others to ALAC")
        }
    }

    public static let allPresets: [PortableTranscodeRule] = [
        .keepOriginal,
        .transcodeHiResToALAC16_44,
        .transcodeLosslessToAAC(bitrateKbps: 256),
        .transcodeLosslessToAAC(bitrateKbps: 320),
        .transcodeIncompatibleToALAC
    ]
}

public struct PortableArtworkPolicy: Codable, Sendable, Hashable {
    public var embedBaselineJPEG: Bool
    public var maxDimensionPx: Int // 0 = original
    public var writeFolderCoverJPG: Bool

    public init(
        embedBaselineJPEG: Bool = true,
        maxDimensionPx: Int = 600,
        writeFolderCoverJPG: Bool = true
    ) {
        self.embedBaselineJPEG = embedBaselineJPEG
        self.maxDimensionPx = maxDimensionPx
        self.writeFolderCoverJPG = writeFolderCoverJPG
    }
}

public struct PortableSyncProfile: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var deviceKind: PortableDeviceKind
    public var destinationPath: String
    public var folderTemplate: String
    public var playlistDirectory: String
    public var fat32SafeFilenames: Bool
    public var transcodeRule: PortableTranscodeRule
    public var artworkPolicy: PortableArtworkPolicy
    public var pruneRemovedSonoKeepFiles: Bool
    public var selectedPlaylistIDs: Set<UUID>
    public var syncEntireLibrary: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        deviceKind: PortableDeviceKind,
        destinationPath: String,
        folderTemplate: String = "{albumartist}/{album}/{track:02} {title}",
        playlistDirectory: String = "Playlists",
        fat32SafeFilenames: Bool = true,
        transcodeRule: PortableTranscodeRule = .keepOriginal,
        artworkPolicy: PortableArtworkPolicy = PortableArtworkPolicy(),
        pruneRemovedSonoKeepFiles: Bool = false,
        selectedPlaylistIDs: Set<UUID> = [],
        syncEntireLibrary: Bool = false
    ) {
        self.id = id
        self.name = name
        self.deviceKind = deviceKind
        self.destinationPath = destinationPath
        self.folderTemplate = folderTemplate
        self.playlistDirectory = playlistDirectory
        self.fat32SafeFilenames = fat32SafeFilenames
        self.transcodeRule = transcodeRule
        self.artworkPolicy = artworkPolicy
        self.pruneRemovedSonoKeepFiles = pruneRemovedSonoKeepFiles
        self.selectedPlaylistIDs = selectedPlaylistIDs
        self.syncEntireLibrary = syncEntireLibrary
    }

    public static func defaultProfile(
        for kind: PortableDeviceKind,
        name: String? = nil,
        destinationURL: URL
    ) -> PortableSyncProfile {
        switch kind {
        case .portablePlayer:
            return PortableSyncProfile(
                name: name ?? destinationURL.lastPathComponent,
                deviceKind: .portablePlayer,
                destinationPath: destinationURL.path,
                folderTemplate: "Music/{albumartist}/{album}/{track:02} {title}",
                playlistDirectory: "Playlists",
                fat32SafeFilenames: true,
                transcodeRule: .keepOriginal,
                artworkPolicy: PortableArtworkPolicy(embedBaselineJPEG: true, maxDimensionPx: 1000, writeFolderCoverJPG: true),
                pruneRemovedSonoKeepFiles: false
            )
        case .sonyWalkman:
            return PortableSyncProfile(
                name: name ?? destinationURL.lastPathComponent,
                deviceKind: .sonyWalkman,
                destinationPath: destinationURL.path,
                folderTemplate: "MUSIC/{albumartist}/{album}/{track:02} {title}",
                playlistDirectory: "MUSIC",
                fat32SafeFilenames: true,
                transcodeRule: .keepOriginal,
                artworkPolicy: PortableArtworkPolicy(embedBaselineJPEG: true, maxDimensionPx: 600, writeFolderCoverJPG: true),
                pruneRemovedSonoKeepFiles: false
            )
        case .fiioHibyDAP:
            return PortableSyncProfile(
                name: name ?? destinationURL.lastPathComponent,
                deviceKind: .fiioHibyDAP,
                destinationPath: destinationURL.path,
                folderTemplate: "Music/{albumartist}/{album}/{track:02} {title}",
                playlistDirectory: "Playlists",
                fat32SafeFilenames: true,
                transcodeRule: .keepOriginal,
                artworkPolicy: PortableArtworkPolicy(embedBaselineJPEG: true, maxDimensionPx: 1000, writeFolderCoverJPG: true),
                pruneRemovedSonoKeepFiles: false
            )
        case .astellKern:
            return PortableSyncProfile(
                name: name ?? destinationURL.lastPathComponent,
                deviceKind: .astellKern,
                destinationPath: destinationURL.path,
                folderTemplate: "Music/{albumartist}/{album}/{track:02} {title}",
                playlistDirectory: "Playlists",
                fat32SafeFilenames: true,
                transcodeRule: .keepOriginal,
                artworkPolicy: PortableArtworkPolicy(embedBaselineJPEG: true, maxDimensionPx: 800, writeFolderCoverJPG: true),
                pruneRemovedSonoKeepFiles: false
            )
        case .sdCard:
            return PortableSyncProfile(
                name: name ?? destinationURL.lastPathComponent,
                deviceKind: .sdCard,
                destinationPath: destinationURL.path,
                folderTemplate: "Music/{albumartist}/{album}/{track:02} {title}",
                playlistDirectory: "Playlists",
                fat32SafeFilenames: true,
                transcodeRule: .keepOriginal,
                artworkPolicy: PortableArtworkPolicy(embedBaselineJPEG: true, maxDimensionPx: 600, writeFolderCoverJPG: true),
                pruneRemovedSonoKeepFiles: false
            )
        case .usbDrive:
            return PortableSyncProfile(
                name: name ?? destinationURL.lastPathComponent,
                deviceKind: .usbDrive,
                destinationPath: destinationURL.path,
                folderTemplate: "Music/{albumartist}/{album}/{track:02} {title}",
                playlistDirectory: "Playlists",
                fat32SafeFilenames: true,
                transcodeRule: .keepOriginal,
                artworkPolicy: PortableArtworkPolicy(embedBaselineJPEG: true, maxDimensionPx: 600, writeFolderCoverJPG: true),
                pruneRemovedSonoKeepFiles: false
            )
        case .carDrive:
            return PortableSyncProfile(
                name: name ?? destinationURL.lastPathComponent,
                deviceKind: .carDrive,
                destinationPath: destinationURL.path,
                folderTemplate: "{albumartist}/{album}/{track:02} {title}",
                playlistDirectory: "",
                fat32SafeFilenames: true,
                transcodeRule: .transcodeLosslessToAAC(bitrateKbps: 256),
                artworkPolicy: PortableArtworkPolicy(embedBaselineJPEG: true, maxDimensionPx: 600, writeFolderCoverJPG: false),
                pruneRemovedSonoKeepFiles: false
            )
        case .rockboxIPod:
            return PortableSyncProfile(
                name: name ?? destinationURL.lastPathComponent,
                deviceKind: .rockboxIPod,
                destinationPath: destinationURL.path,
                folderTemplate: "Music/{albumartist}/{album}/{track:02} {title}",
                playlistDirectory: "Playlists",
                fat32SafeFilenames: true,
                transcodeRule: .transcodeHiResToALAC16_44,
                artworkPolicy: PortableArtworkPolicy(embedBaselineJPEG: true, maxDimensionPx: 600, writeFolderCoverJPG: true),
                pruneRemovedSonoKeepFiles: false
            )
        }
    }
}

public struct SyncedTrackRecord: Codable, Sendable, Hashable {
    public var trackID: UUID
    public var relativePath: String
    public var sourceFileSize: Int64
    public var sourceModifiedEpoch: Double
    public var transcodeRuleKey: String
    public var artworkHash: String?
    public var syncedByteSize: Int64

    public init(
        trackID: UUID,
        relativePath: String,
        sourceFileSize: Int64,
        sourceModifiedEpoch: Double,
        transcodeRuleKey: String,
        artworkHash: String?,
        syncedByteSize: Int64
    ) {
        self.trackID = trackID
        self.relativePath = relativePath
        self.sourceFileSize = sourceFileSize
        self.sourceModifiedEpoch = sourceModifiedEpoch
        self.transcodeRuleKey = transcodeRuleKey
        self.artworkHash = artworkHash
        self.syncedByteSize = syncedByteSize
    }
}

public struct PortableSyncProfileState: Codable, Sendable, Hashable {
    public var profileID: UUID
    public var deviceKind: PortableDeviceKind
    public var lastSyncedAt: Date
    public var entries: [String: SyncedTrackRecord]
    public var playlistPaths: [String]
    public var coverPaths: [String]
    public var coverSizes: [String: Int64]?

    public init(
        profileID: UUID,
        deviceKind: PortableDeviceKind,
        lastSyncedAt: Date = Date(),
        entries: [String: SyncedTrackRecord] = [:],
        playlistPaths: [String] = [],
        coverPaths: [String] = [],
        coverSizes: [String: Int64]? = nil
    ) {
        self.profileID = profileID
        self.deviceKind = deviceKind
        self.lastSyncedAt = lastSyncedAt
        self.entries = entries
        self.playlistPaths = playlistPaths
        self.coverPaths = coverPaths
        self.coverSizes = coverSizes
    }

    enum CodingKeys: String, CodingKey {
        case profileID, deviceKind, lastSyncedAt, entries, playlistPaths, coverPaths, coverSizes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.profileID = try c.decode(UUID.self, forKey: .profileID)
        self.deviceKind = try c.decode(PortableDeviceKind.self, forKey: .deviceKind)
        self.lastSyncedAt = try c.decode(Date.self, forKey: .lastSyncedAt)
        self.entries = try c.decodeIfPresent([String: SyncedTrackRecord].self, forKey: .entries) ?? [:]
        self.playlistPaths = try c.decodeIfPresent([String].self, forKey: .playlistPaths) ?? []
        self.coverPaths = try c.decodeIfPresent([String].self, forKey: .coverPaths) ?? []
        self.coverSizes = try c.decodeIfPresent([String: Int64].self, forKey: .coverSizes)
    }
}

public struct PortableSyncManifest: Codable, Sendable, Hashable {
    public static let filename = ".sonokeep-sync-manifest.json"
    /// A second copy of the list, read when the first is damaged because the drive was pulled out.
    public static let copyFilename = ".sonokeep-sync-manifest-copy.json"
    public static let journalFilename = ".sonokeep-sync-journal.jsonl"
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var profileID: UUID
    public var deviceKind: PortableDeviceKind
    public var lastSyncedAt: Date
    public var entries: [String: SyncedTrackRecord]
    public var playlistPaths: [String]
    /// P1-2: Relative paths of `cover.jpg` files explicitly written by SonoKeep (never prune user-owned cover art).
    public var coverPaths: [String]
    /// How large each of them was when it was written. One of another size is the user's own. Version 1.0 leaves this out.
    public var coverSizes: [String: Int64]?
    /// Lists belonging to other sync targets (or other Macs) that share this drive folder.
    /// Optional so older versions still decode this file and older files decode with `nil`.
    public var otherProfiles: [String: PortableSyncProfileState]?

    public init(
        schemaVersion: Int = PortableSyncManifest.currentSchemaVersion,
        profileID: UUID,
        deviceKind: PortableDeviceKind,
        lastSyncedAt: Date = Date(),
        entries: [String: SyncedTrackRecord] = [:],
        playlistPaths: [String] = [],
        coverPaths: [String] = [],
        coverSizes: [String: Int64]? = nil,
        otherProfiles: [String: PortableSyncProfileState]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.profileID = profileID
        self.deviceKind = deviceKind
        self.lastSyncedAt = lastSyncedAt
        self.entries = entries
        self.playlistPaths = playlistPaths
        self.coverPaths = coverPaths
        self.coverSizes = coverSizes
        self.otherProfiles = otherProfiles
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, profileID, deviceKind, lastSyncedAt, entries, playlistPaths, coverPaths, coverSizes, otherProfiles
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        self.profileID = try c.decode(UUID.self, forKey: .profileID)
        self.deviceKind = try c.decode(PortableDeviceKind.self, forKey: .deviceKind)
        self.lastSyncedAt = try c.decode(Date.self, forKey: .lastSyncedAt)
        self.entries = try c.decodeIfPresent([String: SyncedTrackRecord].self, forKey: .entries) ?? [:]
        self.playlistPaths = try c.decodeIfPresent([String].self, forKey: .playlistPaths) ?? []
        self.coverPaths = try c.decodeIfPresent([String].self, forKey: .coverPaths) ?? []
        self.coverSizes = try c.decodeIfPresent([String: Int64].self, forKey: .coverSizes)
        self.otherProfiles = try c.decodeIfPresent([String: PortableSyncProfileState].self, forKey: .otherProfiles)
    }

    /// Keeps syntactically valid relative paths, also those whose folder later became a link; whether they lead out of the
    /// drive is asked before every write or delete.
    fileprivate func withSafePathsOnly() -> PortableSyncManifest {
        let isSafe = PortableFolderSyncEngine.isSyntacticallySafeRelativePath
        var safe = self
        safe.entries = entries.filter { isSafe($0.value.relativePath) }
        safe.playlistPaths = playlistPaths.filter(isSafe)
        safe.coverPaths = coverPaths.filter(isSafe)
        var others: [String: PortableSyncProfileState] = [:]
        for var state in (otherProfiles ?? [:]).values where state.profileID != profileID {
            state.entries = state.entries.filter { isSafe($0.value.relativePath) }
            state.playlistPaths = state.playlistPaths.filter(isSafe)
            state.coverPaths = state.coverPaths.filter(isSafe)
            others[state.profileID.uuidString] = state
        }
        safe.otherProfiles = others.isEmpty ? nil : others
        return safe
    }

    public func state(for targetProfileID: UUID) -> PortableSyncProfileState? {
        if self.profileID == targetProfileID {
            return PortableSyncProfileState(
                profileID: self.profileID,
                deviceKind: self.deviceKind,
                lastSyncedAt: self.lastSyncedAt,
                entries: self.entries,
                playlistPaths: self.playlistPaths,
                coverPaths: self.coverPaths,
                coverSizes: self.coverSizes
            )
        }
        return otherProfiles?[targetProfileID.uuidString]
    }

    public func otherProfileStates(excluding targetProfileID: UUID) -> [String: PortableSyncProfileState] {
        var others = otherProfiles ?? [:]
        others.removeValue(forKey: targetProfileID.uuidString)
        if self.profileID != targetProfileID {
            others[self.profileID.uuidString] = PortableSyncProfileState(
                profileID: self.profileID,
                deviceKind: self.deviceKind,
                lastSyncedAt: self.lastSyncedAt,
                entries: self.entries,
                playlistPaths: self.playlistPaths,
                coverPaths: self.coverPaths,
                coverSizes: self.coverSizes
            )
        }
        return others
    }

    internal mutating func activateProfile(id: UUID, deviceKind: PortableDeviceKind, timestamp: Date) {
        guard self.profileID != id else { return }
        var others = otherProfiles ?? [:]
        others[self.profileID.uuidString] = PortableSyncProfileState(
            profileID: self.profileID,
            deviceKind: self.deviceKind,
            lastSyncedAt: self.lastSyncedAt,
            entries: self.entries,
            playlistPaths: self.playlistPaths,
            coverPaths: self.coverPaths,
            coverSizes: self.coverSizes
        )
        if let existing = others.removeValue(forKey: id.uuidString) {
            self.profileID = existing.profileID
            self.deviceKind = existing.deviceKind
            self.lastSyncedAt = max(existing.lastSyncedAt, timestamp)
            self.entries = existing.entries
            self.playlistPaths = existing.playlistPaths
            self.coverPaths = existing.coverPaths
            self.coverSizes = existing.coverSizes
        } else {
            self.profileID = id
            self.deviceKind = deviceKind
            self.lastSyncedAt = timestamp
            self.entries = [:]
            self.playlistPaths = []
            self.coverPaths = []
            self.coverSizes = nil
        }
        self.otherProfiles = others.isEmpty ? nil : others
    }
}

public struct PortablePlaylistExportSpec: Sendable, Hashable {
    public let name: String
    public let trackIDs: [UUID]

    public init(name: String, trackIDs: [UUID]) {
        self.name = name
        self.trackIDs = trackIDs
    }
}

public enum PortableSyncActionKind: String, Sendable, Hashable {
    case copyOriginal
    case transcode
    case skipUnchanged
    case removeOrphan
}

public struct PortableSyncItem: Sendable, Hashable, Identifiable {
    public var id: String { "\(action.rawValue):\(trackID?.uuidString ?? relativePath)" }
    public let trackID: UUID?
    public let track: Track?
    public let action: PortableSyncActionKind
    public let relativePath: String
    public let estimatedBytes: Int64

    public init(
        trackID: UUID?,
        track: Track?,
        action: PortableSyncActionKind,
        relativePath: String,
        estimatedBytes: Int64
    ) {
        self.trackID = trackID
        self.track = track
        self.action = action
        self.relativePath = relativePath
        self.estimatedBytes = estimatedBytes
    }
}

public struct PortableSyncPlan: Sendable {
    public let items: [PortableSyncItem]
    public let playlists: [PortablePlaylistExportSpec]
    public let trackRelativePathsByID: [UUID: String]
    public let existingManifest: PortableSyncManifest?
    public let estimatedBytesToWrite: Int64
    public let estimatedBytesToFree: Int64
    public let availableVolumeBytes: Int64?
    /// When this target was synced last, not another one on the same drive.
    public var lastOwnSync: Date? = nil

    public var copyCount: Int { items.filter { $0.action == .copyOriginal }.count }
    public var transcodeCount: Int { items.filter { $0.action == .transcode }.count }
    public var skipCount: Int { items.filter { $0.action == .skipUnchanged }.count }
    public var removeCount: Int { items.filter { $0.action == .removeOrphan }.count }

    /// What the songs synced so far take on the drive, those of other targets too. A file two targets share counts once.
    public var syncedBytesOnDrive: Int64 {
        guard let existingManifest else { return 0 }
        var sizes: [String: Int64] = [:]
        for entries in [existingManifest.entries] + (existingManifest.otherProfiles ?? [:]).values.map(\.entries) {
            for record in entries.values {
                sizes[record.relativePath.precomposedStringWithCanonicalMapping.lowercased()] = max(0, record.syncedByteSize)
            }
        }
        return sizes.values.reduce(0) { $0.addingReportingOverflow($1).overflow ? .max : $0 + $1 }
    }

    public var exceedsCapacity: Bool {
        guard let avail = availableVolumeBytes else { return false }
        return (estimatedBytesToWrite - estimatedBytesToFree) > avail
    }
}

public struct PortableSyncReport: Sendable {
    public let copiedCount: Int
    public let transcodedCount: Int
    public let skippedCount: Int
    public let removedCount: Int
    public let playlistsWritten: Int
    public let bytesWritten: Int64
    /// Everything worth telling the user, including files that were kept under another name.
    public let warnings: [String]
    /// How many tracks or playlists did not reach the destination.
    public let failedCount: Int
    public let wasCancelled: Bool
    public let completedAt: Date
}

public struct RemovableVolumeInfo: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public let name: String
    public let url: URL
    public let suggestedKind: PortableDeviceKind
    public let totalBytes: Int64
    public let availableBytes: Int64
    public let hasExistingManifest: Bool

    public var usedBytes: Int64 { max(0, totalBytes - availableBytes) }
}

// MARK: - Portable & Folder Sync Engine (100% Sandbox-Safe, Zero FFmpeg)

public final class PortableFolderSyncEngine: Sendable {
    public init() {}

    // MARK: - Volume Detection & Safe Eject

    public static func detectSuggestedDeviceKind(at url: URL) -> PortableDeviceKind {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.appendingPathComponent(".rockbox").path) {
            return .rockboxIPod
        }
        let lower = url.lastPathComponent.lowercased()
        // Whole words only: "SSD" is not an SD card and "Oscar" is not a car.
        let words = Set(lower.split { !$0.isLetter }.map(String.init))
        if lower.contains("rockbox") || lower.contains("ipod") {
            return .rockboxIPod
        }
        if !words.isDisjoint(with: ["sd", "card", "sdcard", "microsd", "sdhc", "sdxc"]) {
            return .sdCard
        }
        if !words.isDisjoint(with: ["car", "auto", "tesla"]) {
            return .carDrive
        }
        if lower.contains("walkman") || lower.contains("nw-a") || lower.contains("nw-wm") || lower.contains("nw-zx") {
            return .sonyWalkman
        }
        if lower.contains("fiio") || lower.contains("hiby") || lower.contains("shanling") {
            return .fiioHibyDAP
        }
        if lower.contains("astell") || lower.contains("a&k") || lower.hasPrefix("ak-") || lower.hasPrefix("ak ") {
            return .astellKern
        }
        if lower.contains("dap") {
            return .portablePlayer
        }
        return .usbDrive
    }

    public func detectMountedRemovableVolumes() -> [RemovableVolumeInfo] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeIsRemovableKey,
            .volumeIsEjectableKey,
            .volumeIsInternalKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey
        ]
        guard let urls = fm.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) else {
            return []
        }

        var results: [RemovableVolumeInfo] = []
        for url in urls {
            guard url.path != "/" else { continue }
            guard let vals = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            let isRemovable = (vals.volumeIsRemovable ?? false) || (vals.volumeIsEjectable ?? false)
            let isExternal = (vals.volumeIsInternal == false)
            guard isRemovable || isExternal else { continue }

            let name = vals.volumeName ?? url.lastPathComponent
            let total = Int64(vals.volumeTotalCapacity ?? 0)
            let avail = Int64(vals.volumeAvailableCapacity ?? 0)
            let hasManifest = fm.fileExists(atPath: url.appendingPathComponent(PortableSyncManifest.filename).path)
                || fm.fileExists(atPath: url.appendingPathComponent(PortableSyncManifest.journalFilename).path)
            let kind = Self.detectSuggestedDeviceKind(at: url)

            results.append(RemovableVolumeInfo(
                name: name,
                url: url,
                suggestedKind: kind,
                totalBytes: total,
                availableBytes: avail,
                hasExistingManifest: hasManifest
            ))
        }
        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    @MainActor
    public func ejectVolume(at url: URL) throws {
        try NSWorkspace.shared.unmountAndEjectDevice(at: url)
    }

    // MARK: - Manifest & Recovery Journal I/O

    private struct PortableSyncJournalEvent: Codable {
        enum Kind: String, Codable {
            case upsert
            case remove
            /// A new playlist. Version 1.0 leaves out lines it does not know.
            case playlist
        }
        var kind: Kind
        var profileID: UUID
        var deviceKind: PortableDeviceKind
        var trackID: UUID
        var record: SyncedTrackRecord?
        var coverPath: String?
        var coverSize: Int64? = nil
        var playlistPath: String? = nil
        var timestamp: Date
    }

    private static let staleTempPrefixes = [".sksync.tmp.", ".skmanifest.tmp.", ".skpl.tmp."]

    private static func rawDirectoryEntryNames(atPath path: String) -> [String] {
        guard let dir = opendir(path) else { return [] }
        defer { closedir(dir) }
        var names: [String] = []
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            names.append(name)
        }
        return names
    }

    /// Sweeps leftover SonoKeep temporary files (`.sksync.tmp.*`, `.skmanifest.tmp.*`, `.skpl.tmp.*`)
    /// and their macOS `._` AppleDouble twins inside `destinationURL` from an interrupted sync without
    /// touching any unrelated user files or following symlinks.
    @discardableResult
    public func sweepStaleTempFiles(in destinationURL: URL) -> Int {
        let fm = FileManager.default
        let resolvedRoot = Self.resolvedRealURL(for: destinationURL, fileManager: fm) ?? destinationURL.standardizedFileURL
        let rootStd = resolvedRoot.path
        let rootPrefix = rootStd.hasSuffix("/") ? rootStd : rootStd + "/"
        var rootStat = stat()
        guard lstat(rootStd, &rootStat) == 0, (rootStat.st_mode & S_IFMT) == S_IFDIR else { return 0 }

        var removedCount = 0
        var dirStack: [String] = [rootStd]
        while let currentDir = dirStack.popLast() {
            for name in Self.rawDirectoryEntryNames(atPath: currentDir) {
                let childPath = currentDir.hasSuffix("/") ? currentDir + name : currentDir + "/" + name
                var st = stat()
                guard lstat(childPath, &st) == 0 else { continue }
                let fileType = st.st_mode & S_IFMT
                if fileType == S_IFLNK {
                    continue
                }
                if fileType == S_IFDIR {
                    let childURL = URL(fileURLWithPath: childPath, isDirectory: true)
                    if (try? childURL.resourceValues(forKeys: [.isPackageKey]).isPackage) == true {
                        continue
                    }
                    dirStack.append(childPath)
                    continue
                }
                guard fileType == S_IFREG else { continue }
                // macOS keeps a "._" twin of each file on FAT32 and exFAT; FileManager.enumerator
                // skips "._" entries on Darwin, so raw readdir ensures orphaned temp twins are swept.
                let ownName = name.hasPrefix("._") ? String(name.dropFirst(2)) : name
                guard Self.staleTempPrefixes.contains(where: { ownName.hasPrefix($0) }) else {
                    continue
                }
                guard childPath.hasPrefix(rootPrefix) else { continue }
                if unlink(childPath) == 0 {
                    removedCount += 1
                }
            }
        }
        return removedCount
    }

    /// Resolves symlinks along `url` by walking up to the deepest existing node (including broken links).
    /// Returns `nil` if symlink resolution exceeds `maxSymlinkHops`.
    private static func resolvedRealURL(
        for url: URL,
        fileManager fm: FileManager = .default,
        maxSymlinkHops: Int = 16
    ) -> URL? {
        var current = url.standardizedFileURL
        for _ in 0...maxSymlinkHops {
            var existing = current
            var trailing: [String] = []
            while !fm.fileExists(atPath: existing.path)
                && (try? fm.destinationOfSymbolicLink(atPath: existing.path)) == nil {
                let parent = existing.deletingLastPathComponent()
                if parent.path == existing.path { break }
                trailing.append(existing.lastPathComponent)
                existing = parent
            }
            if let linkTarget = try? fm.destinationOfSymbolicLink(atPath: existing.path) {
                let expanded: URL
                if linkTarget.hasPrefix("/") {
                    expanded = URL(fileURLWithPath: linkTarget)
                } else {
                    expanded = existing.deletingLastPathComponent().appendingPathComponent(linkTarget)
                }
                var next = expanded.standardizedFileURL
                for segment in trailing.reversed() {
                    next = next.appendingPathComponent(segment)
                }
                current = next.standardizedFileURL
                continue
            }
            var resolved = existing.resolvingSymlinksInPath().standardizedFileURL
            for segment in trailing.reversed() {
                resolved = resolved.appendingPathComponent(segment)
            }
            return resolved.standardizedFileURL
        }
        return nil
    }

    /// Scoped path containment checker that caches resolved parent directories across a manifest or sync pass.
    internal struct PathContainmentCache {
        private let fm = FileManager.default
        private let rootPath: String
        private let rootPrefix: String
        private let rootValid: Bool
        private var dirCache: [String: String?] = [:]

        init(destinationURL: URL) {
            if let resolved = PortableFolderSyncEngine.resolvedRealURL(for: destinationURL, fileManager: FileManager.default) {
                self.rootPath = resolved.path
                self.rootPrefix = resolved.path.hasSuffix("/") ? resolved.path : resolved.path + "/"
                self.rootValid = true
            } else {
                self.rootPath = ""
                self.rootPrefix = ""
                self.rootValid = false
            }
        }

        private func resolveSingleStep(parentRealPath: String, segment: Substring) -> String? {
            let candidate = parentRealPath.hasSuffix("/")
                ? "\(parentRealPath)\(segment)"
                : "\(parentRealPath)/\(segment)"
            var probe: CChar = 0
            let rc = candidate.withCString { cPath in
                readlink(cPath, &probe, 1)
            }
            if rc < 0 {
                let err = errno
                if err == EINVAL || err == ENOENT || err == ENOTDIR {
                    return candidate.hasPrefix(rootPrefix) ? candidate : nil
                }
            }
            guard let resolved = PortableFolderSyncEngine.resolvedRealURL(
                for: URL(fileURLWithPath: candidate),
                fileManager: fm
            ),
                  resolved.path.hasPrefix(rootPrefix) else {
                return nil
            }
            return resolved.path
        }

        @inline(__always)
        private static func trimWhitespace(_ s: String) -> Substring {
            var start = s.startIndex
            var end = s.endIndex
            while start < end && s[start].isWhitespace {
                start = s.index(after: start)
            }
            while end > start {
                let prev = s.index(before: end)
                if s[prev].isWhitespace { end = prev } else { break }
            }
            return s[start..<end]
        }

        mutating func isSafeRelativePath(_ relPath: String, checkLeafSymlink: Bool = true) -> Bool {
            guard rootValid else { return false }
            let trimmed = Self.trimWhitespace(relPath)
            guard !trimmed.isEmpty else { return false }
            let utf8 = trimmed.utf8
            let first = utf8[utf8.startIndex]
            if first == UInt8(ascii: "/") { return false }
            for b in utf8 {
                if b == 0 { return false }
            }

            var lastSlash: String.Index? = nil
            var segStart = trimmed.startIndex
            var idx = trimmed.startIndex
            while idx < trimmed.endIndex {
                if trimmed[idx] == "/" {
                    let seg = trimmed[segStart..<idx]
                    if seg == "." || seg == ".." { return false }
                    lastSlash = idx
                    segStart = trimmed.index(after: idx)
                }
                idx = trimmed.index(after: idx)
            }
            let leaf = trimmed[segStart..<trimmed.endIndex]
            if leaf == "." || leaf == ".." { return false }
            if leaf.isEmpty && lastSlash == nil { return false }

            var parentRealPath = rootPath
            if let slashIdx = lastSlash {
                let dirSub = trimmed[trimmed.startIndex..<slashIdx]
                if !dirSub.isEmpty {
                    let fullDirKey = String(dirSub)
                    if let cached = dirCache[fullDirKey] {
                        guard let validParent = cached else { return false }
                        parentRealPath = validParent
                    } else {
                        var curStart = dirSub.startIndex
                        var scan = dirSub.startIndex
                        var cursor = rootPath
                        while scan <= dirSub.endIndex {
                            if scan == dirSub.endIndex || dirSub[scan] == "/" {
                                let seg = dirSub[curStart..<scan]
                                if !seg.isEmpty {
                                    let prefixKey = String(dirSub[dirSub.startIndex..<scan])
                                    if let cached = dirCache[prefixKey] {
                                        guard let validStep = cached else {
                                            dirCache[fullDirKey] = .some(nil)
                                            return false
                                        }
                                        cursor = validStep
                                    } else {
                                        guard let resolvedStep = resolveSingleStep(parentRealPath: cursor, segment: seg) else {
                                            dirCache[prefixKey] = .some(nil)
                                            dirCache[fullDirKey] = .some(nil)
                                            return false
                                        }
                                        dirCache[prefixKey] = resolvedStep
                                        cursor = resolvedStep
                                    }
                                }
                                if scan == dirSub.endIndex { break }
                                curStart = dirSub.index(after: scan)
                            }
                            scan = dirSub.index(after: scan)
                        }
                        parentRealPath = cursor
                    }
                }
            }

            if leaf.isEmpty {
                return parentRealPath.hasPrefix(rootPrefix)
            }
            if !checkLeafSymlink {
                return parentRealPath == rootPath || parentRealPath.hasPrefix(rootPrefix)
            }
            return resolveSingleStep(parentRealPath: parentRealPath, segment: leaf) != nil
        }
    }

    /// Pure syntactic relative-path check without touching the filesystem.
    /// Rejects empty paths, leading `/`, NUL bytes, and `.` / `..` segments,
    /// while permitting harmless filenames starting with `~` or containing `\`.
    internal static func isSyntacticallySafeRelativePath(_ relPath: String) -> Bool {
        var start = relPath.startIndex
        var end = relPath.endIndex
        while start < end && relPath[start].isWhitespace {
            start = relPath.index(after: start)
        }
        while end > start {
            let prev = relPath.index(before: end)
            if relPath[prev].isWhitespace { end = prev } else { break }
        }
        guard start < end else { return false }
        let utf8 = relPath[start..<end].utf8
        if utf8[utf8.startIndex] == UInt8(ascii: "/") { return false }

        var sawSlash = false
        var segLen = 0
        var segAllDots = true
        for b in utf8 {
            if b == 0 { return false }
            if b == UInt8(ascii: "/") {
                if segAllDots && (segLen == 1 || segLen == 2) { return false }
                sawSlash = true
                segLen = 0
                segAllDots = true
            } else {
                segLen += 1
                if b != UInt8(ascii: ".") { segAllDots = false }
            }
        }
        if segAllDots && (segLen == 1 || segLen == 2) { return false }
        if segLen == 0 && !sawSlash { return false }
        return true
    }

    /// Validates that a relative path stays inside `destinationURL`, including across symbolic links.
    public static func isSafeRelativePath(_ relPath: String, inside destinationURL: URL) -> Bool {
        var checker = PathContainmentCache(destinationURL: destinationURL)
        return checker.isSafeRelativePath(relPath, checkLeafSymlink: true)
    }

    /// Resolves `raw` as a playlist folder inside `destinationURL`.
    /// Empty input maps to `destinationURL`; invalid paths fall back to `destinationURL`.
    static func resolvedPlaylistDirectory(
        _ raw: String,
        inside destinationURL: URL
    ) -> (relativeDirectory: String, directoryURL: URL, fellBack: Bool) {
        let trimmedWhitespace = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedWhitespace.isEmpty {
            return ("", destinationURL, false)
        }
        var candidate = trimmedWhitespace
        while candidate.hasSuffix("/") && candidate.count > 1 {
            candidate.removeLast()
        }
        guard isSafeRelativePath(candidate, inside: destinationURL) else {
            return ("", destinationURL, true)
        }
        return (candidate, destinationURL.appendingPathComponent(candidate, isDirectory: true), false)
    }

    public func readManifest(at destinationURL: URL) -> PortableSyncManifest? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var manifest: PortableSyncManifest?
        for name in [PortableSyncManifest.filename, PortableSyncManifest.copyFilename] where manifest == nil {
            guard let data = try? Data(contentsOf: destinationURL.appendingPathComponent(name)),
                  var decoded = try? decoder.decodeStored(PortableSyncManifest.self, from: data) else { continue }
            // Version 1.0 keeps only the list of the last target when it writes, and it does not know the second copy.
            // The lists of the others are still in there.
            if decoded.otherProfiles == nil, name == PortableSyncManifest.filename,
               let data = try? Data(contentsOf: destinationURL.appendingPathComponent(PortableSyncManifest.copyFilename)),
               let copy = try? decoder.decodeStored(PortableSyncManifest.self, from: data) {
                decoded.otherProfiles = copy.otherProfileStates(excluding: decoded.profileID)
            }
            manifest = decoded.withSafePathsOnly()
        }

        // M1: Replay append-only recovery journal so files committed before a mid-sync crash
        // (even before the first manifest checkpoint) are never unrecorded or duplicated as " (2)".
        let journalURL = destinationURL.appendingPathComponent(PortableSyncManifest.journalFilename)
        if let journalData = try? Data(contentsOf: journalURL), !journalData.isEmpty {
            let lines = journalData.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
            var coverSet = Set(manifest?.coverPaths ?? [])
            for rawLine in lines {
                guard let event = try? decoder.decodeStored(PortableSyncJournalEvent.self, from: Data(rawLine)) else {
                    // Ignore a truncated trailing line from a mid-write power loss / SIGKILL.
                    continue
                }
                if manifest == nil {
                    manifest = PortableSyncManifest(
                        profileID: event.profileID,
                        deviceKind: event.deviceKind,
                        lastSyncedAt: event.timestamp
                    )
                    coverSet = []
                } else if manifest?.profileID != event.profileID {
                    manifest?.coverPaths = Array(coverSet).sorted()
                    manifest?.activateProfile(id: event.profileID, deviceKind: event.deviceKind, timestamp: event.timestamp)
                    coverSet = Set(manifest?.coverPaths ?? [])
                }
                switch event.kind {
                case .upsert:
                    if let rec = event.record, Self.isSyntacticallySafeRelativePath(rec.relativePath) {
                        manifest?.entries[rec.trackID.uuidString] = rec
                    }
                    // Noted before it is written, so it may not have come that far.
                    if let cover = event.coverPath, Self.isSyntacticallySafeRelativePath(cover),
                       let size = Self.fileFacts(of: destinationURL.appendingPathComponent(cover))?.size,
                       event.coverSize == nil || event.coverSize == size {
                        coverSet.insert(cover)
                        var sizes = manifest?.coverSizes ?? [:]
                        sizes[cover] = size
                        manifest?.coverSizes = sizes
                    }
                case .playlist:
                    if let playlist = event.playlistPath, Self.isSyntacticallySafeRelativePath(playlist),
                       manifest?.playlistPaths.contains(playlist) == false,
                       FileManager.default.fileExists(atPath: destinationURL.appendingPathComponent(playlist).path) {
                        manifest?.playlistPaths.append(playlist)
                    }
                case .remove:
                    manifest?.entries.removeValue(forKey: event.trackID.uuidString)
                }
                if let currentLast = manifest?.lastSyncedAt, event.timestamp > currentLast {
                    manifest?.lastSyncedAt = event.timestamp
                }
            }
            if manifest != nil {
                manifest?.coverPaths = Array(coverSet).sorted()
            }
        }

        return manifest
    }

    private static func fileFacts(of url: URL) -> (size: Int64, modified: Date)? {
        guard let facts = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (facts[.size] as? NSNumber)?.int64Value else { return nil }
        return (size, facts[.modificationDate] as? Date ?? .distantPast)
    }

    /// Returns whether the whole line is in the journal. On a full drive it is not.
    @discardableResult
    private func appendJournalEvent(_ event: PortableSyncJournalEvent, to destinationURL: URL) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let line = try? encoder.encode(event) else { return false }
        // Begins with a new line too: the last one may have been cut off when the drive was pulled out.
        let lineData = Data([UInt8(ascii: "\n")]) + line + Data([UInt8(ascii: "\n")])
        let journalURL = destinationURL.appendingPathComponent(PortableSyncManifest.journalFilename)
        let fd = open(journalURL.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let isWhole = lineData.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var remaining = raw.count
            var offset = 0
            while remaining > 0 {
                let written = write(fd, base.advanced(by: offset), remaining)
                if written <= 0 { return false }
                offset += written
                remaining -= written
            }
            return true
        }
        fsync(fd)
        return isWhole
    }

    private func writeManifest(_ manifest: PortableSyncManifest, to destinationURL: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        var manifest = manifest
        // Always there, so that a list without it is known to come from version 1.0.
        manifest.otherProfiles = manifest.otherProfiles ?? [:]
        let data = try encoder.encode(manifest)
        func write(as name: String) throws {
            let url = destinationURL.appendingPathComponent(name)
            let tmp = destinationURL.appendingPathComponent(".skmanifest.tmp.\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: tmp) }
            // Not `.atomic`: that writes another file beside this one, which stays on the drive when it is pulled out.
            try data.write(to: tmp)
            DriveFlush.keepOrder(tmp)
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: url)
            }
            DriveFlush.waitUntilStored(url)
        }
        // One after the other, so a drive pulled out in between always keeps one whole list. Without any, the next sync
        // would take every song on the drive for somebody else's and copy all of them again.
        try write(as: PortableSyncManifest.filename)
        try? write(as: PortableSyncManifest.copyFilename)
        // The list has reached the drive, so the journal is no longer needed.
        let journalURL = destinationURL.appendingPathComponent(PortableSyncManifest.journalFilename)
        try? FileManager.default.removeItem(at: journalURL)
    }

    // MARK: - Path & FAT32 Sanitization

    private static let dosReservedNames: Set<String> = [
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"
    ]

    public static func sanitizePathComponent(_ raw: String, fat32Safe: Bool, maxLength: Int = 110) -> String {
        // Normalize to NFC so case-insensitive FAT32/APFS collision checks are consistent (P1-22).
        var s = raw.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip ASCII control characters 0x00...0x1F (invalid on FAT32/exFAT).
        s = String(s.unicodeScalars.filter { $0.value >= 0x20 })
        if s.isEmpty { s = "Unknown" }
        let illegal: CharacterSet = fat32Safe
            ? CharacterSet(charactersIn: ":/\\*?\"<>|")
            : CharacterSet(charactersIn: "/:")
        s = s.components(separatedBy: illegal).joined(separator: "_")
        while s.contains("  ") {
            s = s.replacingOccurrences(of: "  ", with: " ")
        }
        if fat32Safe {
            // Strip leading dots (avoids hidden folders like "...And Justice for All" on Rockbox) and trailing dots/spaces.
            while s.hasPrefix(".") || s.hasPrefix(" ") {
                s.removeFirst()
            }
            while s.hasSuffix(".") || s.hasSuffix(" ") {
                s.removeLast()
            }
            if s.isEmpty { s = "Unknown" }
            let baseStem = s.split(separator: ".", maxSplits: 1).first.map(String.init) ?? s
            if dosReservedNames.contains(baseStem.uppercased()) {
                s = "_\(s)"
            }
        }
        if s.isEmpty || s == "." || s == ".." {
            s = "Unknown"
        }
        if s.count > maxLength {
            s = String(s.prefix(maxLength)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            if s.isEmpty || s == "." || s == ".." { s = "Track" }
        }
        // Drives limit names to 255 bytes, and a Japanese or Chinese character takes three. Leaves room for " (2)" and ".flac".
        if s.utf8.count > 230 {
            while s.utf8.count > 230 { s.removeLast() }
            s = s.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        }
        if s.isEmpty || s == "." || s == ".." {
            s = "Unknown"
        }
        return s
    }

    /// The part of the file a CUE track plays, or `nil` when the track is a whole file of its own.
    private static func cueSection(of track: Track) -> (start: Double, end: Double?)? {
        guard track.cueSheetPath != nil || track.cueTrackNumber != nil else { return nil }
        let start = max(0, track.cueStartSeconds ?? 0)
        let end = track.cueEndSeconds.flatMap { $0 > start ? $0 : nil }
        if start == 0, end == nil { return nil }
        return (start: start, end: end)
    }

    /// A CUE track has to be cut out of its album file, so "keep original" rules export it losslessly instead.
    private static func effectiveRule(for track: Track, rule: PortableTranscodeRule) -> PortableTranscodeRule {
        guard cueSection(of: track) != nil else { return rule }
        switch rule {
        case .transcodeLosslessToAAC:
            return rule
        case .transcodeHiResToALAC16_44 where track.sampleRate > 48_000 || track.bitDepth > 16:
            return rule
        default:
            return .transcodeIncompatibleToALAC
        }
    }

    /// Identifies how a file on the device was made, so it is made again when the rule or the CUE times change.
    private static func manifestRuleKey(for track: Track, rule: PortableTranscodeRule) -> String {
        // Edits kept in the library only do not change the original file, so they need a mark of their own.
        let edits = track.userEditedFields.isEmpty
            ? "" : "_edits_\(Int(clamped: (track.tagsUpdatedAt?.timeIntervalSince1970 ?? 0).rounded()))"
        let effective = effectiveRule(for: track, rule: rule)
        // Files converted before 1.1 had a lower bitrate than chosen and a coarse change of sample rate.
        let revision: String
        switch effective {
        case .transcodeLosslessToAAC, .transcodeHiResToALAC16_44:
            revision = shouldTranscode(track: track, rule: rule).transcode ? "_r2" : ""
        case .keepOriginal, .transcodeIncompatibleToALAC:
            revision = ""
        }
        guard let section = cueSection(of: track) else { return rule.ruleKey + revision + edits }
        return "\(effective.ruleKey)\(revision)_cue_\(section.start)-\(section.end ?? 0)\(edits)"
    }

    public static func shouldTranscode(track: Track, rule: PortableTranscodeRule) -> (transcode: Bool, targetExtension: String) {
        if cueSection(of: track) != nil { return (true, "m4a") }
        let srcExt = URL(fileURLWithPath: track.filePath).pathExtension.lowercased()
        let fallbackExt = srcExt.isEmpty ? track.format.rawValue : srcExt
        let isLossless = track.isLossless || track.format.isLossless
        switch rule {
        case .keepOriginal:
            return (false, fallbackExt)
        case .transcodeLosslessToAAC:
            return isLossless ? (true, "m4a") : (false, fallbackExt)
        case .transcodeHiResToALAC16_44:
            if isLossless && (track.sampleRate > 48_000 || track.bitDepth > 16) {
                return (true, "m4a")
            }
            return (false, fallbackExt)
        case .transcodeIncompatibleToALAC:
            let widelySupported: Set<AudioFormat> = [.flac, .alac, .mp3, .aac, .wav]
            if widelySupported.contains(track.format) {
                return (false, fallbackExt)
            }
            return (true, "m4a")
        }
    }

    public static func buildRelativePath(
        for track: Track,
        profile: PortableSyncProfile,
        usedLowerPaths: inout Set<String>
    ) -> (relativePath: String, willTranscode: Bool) {
        let decision = shouldTranscode(track: track, rule: profile.transcodeRule)
        let ext = decision.targetExtension

        let albumArtist = track.albumArtistDisplay.isEmpty ? "Unknown Artist" : track.albumArtistDisplay
        let album = track.album.isEmpty ? "Unknown Album" : track.album
        let title = track.displayTitle.isEmpty ? String(localized: "Untitled") : track.displayTitle
        let trackStr = track.trackNumber.map { String(format: "%02d", $0) } ?? "00"
        let isPartOfSet = (track.discNumber ?? 1) > 1 || (track.discTotal ?? 1) > 1
        let discStr = isPartOfSet ? "\(track.discNumber ?? 1)-" : ""
        let yearStr = track.year.map(String.init) ?? "0000"

        var rendered = profile.folderTemplate
        rendered = rendered.replacingOccurrences(of: "{albumartist}", with: sanitizePathComponent(albumArtist, fat32Safe: profile.fat32SafeFilenames))
        rendered = rendered.replacingOccurrences(of: "{artist}", with: sanitizePathComponent(track.artistDisplay.isEmpty ? albumArtist : track.artistDisplay, fat32Safe: profile.fat32SafeFilenames))
        rendered = rendered.replacingOccurrences(of: "{album}", with: sanitizePathComponent(album, fat32Safe: profile.fat32SafeFilenames))
        rendered = rendered.replacingOccurrences(of: "{title}", with: sanitizePathComponent(title, fat32Safe: profile.fat32SafeFilenames))
        // Players sort by file name. Without the disc number the discs of a set would be shuffled together.
        let needsDisc = !profile.folderTemplate.contains("{disc}")
        rendered = rendered.replacingOccurrences(of: "{track:02}", with: needsDisc ? discStr + trackStr : trackStr)
        rendered = rendered.replacingOccurrences(of: "{disc}", with: discStr)
        rendered = rendered.replacingOccurrences(of: "{year}", with: yearStr)

        let rawSegments = rendered.split(separator: "/").map { sanitizePathComponent(String($0), fat32Safe: profile.fat32SafeFilenames) }
        var segments = rawSegments.isEmpty ? [sanitizePathComponent(title, fat32Safe: profile.fat32SafeFilenames)] : rawSegments

        // Enforce <= 240 char full relative path for FAT32 / car stereos
        var candidate = segments.joined(separator: "/") + "." + ext
        if candidate.count > 240, let last = segments.last {
            let overflow = candidate.count - 236
            let trimmed = String(last.prefix(max(12, last.count - overflow)))
            segments[segments.count - 1] = sanitizePathComponent(trimmed, fat32Safe: profile.fat32SafeFilenames)
            candidate = segments.joined(separator: "/") + "." + ext
        }

        // Collision disambiguation (NFC + case-insensitive for FAT32/APFS)
        let normKey: (String) -> String = { $0.precomposedStringWithCanonicalMapping.lowercased() }
        if usedLowerPaths.contains(normKey(candidate)) {
            let base = segments.removeLast()
            var suffix = 2
            while true {
                let nextName = "\(base) (\(suffix))"
                let nextPath = (segments + [nextName]).joined(separator: "/") + "." + ext
                if !usedLowerPaths.contains(normKey(nextPath)) {
                    candidate = nextPath
                    break
                }
                suffix += 1
            }
        }
        usedLowerPaths.insert(normKey(candidate))
        return (candidate, decision.transcode)
    }

    // MARK: - Dry-Run Incremental Sync Planner

    /// `otherTargets` are the numbers of the other sync targets of this Mac. A list of the same library that belongs to none
    /// of them is from a target that was removed and added again, and is continued.
    public func planSync(
        profile: PortableSyncProfile,
        tracks: [Track],
        playlists: [PortablePlaylistExportSpec],
        destinationURL: URL,
        otherTargets: Set<UUID>? = nil
    ) -> PortableSyncPlan {
        let fm = FileManager.default
        let rawManifest = readManifest(at: destinationURL)
        var ownPriorState = rawManifest?.state(for: profile.id)
        var otherProfilesMap = rawManifest?.otherProfileStates(excluding: profile.id) ?? [:]
        // Songs added to the library again have new IDs. Their files on the device are recognized by path.
        let wantedKeys = Set(tracks.map(\.id.uuidString))
        if ownPriorState == nil, let otherTargets,
           let former = otherProfilesMap.values
               .filter({ state in !otherTargets.contains(state.profileID) && state.entries.keys.contains(where: wantedKeys.contains) })
               .max(by: { $0.lastSyncedAt < $1.lastSyncedAt }) {
            ownPriorState = former
            otherProfilesMap[former.profileID.uuidString] = nil
        }
        var ownEntries = ownPriorState?.entries ?? [:]
        let ownPlaylists = ownPriorState?.playlistPaths ?? []
        let ownCovers = ownPriorState?.coverPaths ?? []
        var planPathCache = Self.PathContainmentCache(destinationURL: destinationURL)
        let normalized: (String) -> String = { $0.precomposedStringWithCanonicalMapping.lowercased() }
        var unclaimedByPath: [String: String] = [:]
        for (key, record) in ownEntries where !wantedKeys.contains(key) {
            unclaimedByPath[normalized(record.relativePath)] = key
        }
        var otherRecordsByPath: [String: [SyncedTrackRecord]] = [:]
        var otherProfileLowerPaths = Set<String>()
        for state in otherProfilesMap.values {
            for record in state.entries.values {
                let norm = normalized(record.relativePath)
                otherRecordsByPath[norm, default: []].append(record)
                otherProfileLowerPaths.insert(norm)
            }
        }

        var items: [PortableSyncItem] = []
        var usedLowerPaths = Set<String>()
        /// Paths that a song of this plan really gets. `usedLowerPaths` also has those a song would have got if its file
        /// did not have another name already.
        var takenLowerPaths: [String: String] = [:]
        var trackPathsByID: [UUID: String] = [:]
        var activeTrackIDStrings = Set<String>()
        var bytesToWrite: Int64 = 0
        var bytesToFree: Int64 = 0

        for track in tracks {
            let key = track.id.uuidString
            activeTrackIDStrings.insert(key)

            let (plannedRelPath, willTranscode) = Self.buildRelativePath(
                for: track,
                profile: profile,
                usedLowerPaths: &usedLowerPaths
            )

            let sourceURL = URL(fileURLWithPath: track.filePath)
            let attrs = try? fm.attributesOfItem(atPath: sourceURL.path)
            let srcSize = (attrs?[.size] as? NSNumber)?.int64Value ?? track.fileSize
            let srcMtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let trackRuleKey = Self.manifestRuleKey(for: track, rule: profile.transcodeRule)

            // P2: Recognize an already-disambiguated " (N)" managed path from a prior sync so it is skipped instead of re-copied every run.
            var effectivePlanPath = plannedRelPath
            var matchedExistingPath = false
            if ownEntries[key] == nil,
               let oldKey = unclaimedByPath[normalized(plannedRelPath)],
               var record = ownEntries[oldKey],
               record.sourceFileSize == srcSize, abs(record.sourceModifiedEpoch - srcMtime) < 1.5 {
                record.trackID = track.id
                ownEntries[oldKey] = nil
                ownEntries[key] = record
                unclaimedByPath[normalized(plannedRelPath)] = nil
            }
            // Another target already put this very file where it belongs.
            if ownEntries[key] == nil {
                let candidates = (otherRecordsByPath[normalized(plannedRelPath)] ?? []) + otherProfilesMap.values.compactMap { $0.entries[key] }
                if var adopted = candidates.first(where: { rec in
                    rec.sourceFileSize == srcSize
                        && abs(rec.sourceModifiedEpoch - srcMtime) < 1.5
                        && Self.isMadeAlike(rec, track, rule: profile.transcodeRule)
                        && Self.isSameOrDisambiguated(rec.relativePath, planned: plannedRelPath)
                        && takenLowerPaths[normalized(rec.relativePath)] == nil
                        && fm.fileExists(atPath: destinationURL.appendingPathComponent(rec.relativePath).path)
                }) {
                    adopted.trackID = track.id
                    adopted.transcodeRuleKey = trackRuleKey
                    ownEntries[key] = adopted
                }
            }
            if let prev = ownEntries[key],
               prev.sourceFileSize == srcSize,
               abs(prev.sourceModifiedEpoch - srcMtime) < 1.5,
               prev.transcodeRuleKey == trackRuleKey {
                // "Song (2)" can be the second "Song" or a song of that title, which may have got the name in this plan.
                if Self.isSameOrDisambiguated(prev.relativePath, planned: plannedRelPath), takenLowerPaths[normalized(prev.relativePath)] == nil {
                    let prevDestURL = destinationURL.appendingPathComponent(prev.relativePath)
                    if fm.fileExists(atPath: prevDestURL.path) {
                        effectivePlanPath = prev.relativePath
                        usedLowerPaths.insert(prev.relativePath.precomposedStringWithCanonicalMapping.lowercased())
                        matchedExistingPath = true
                    }
                }
            }

            trackPathsByID[track.id] = effectivePlanPath
            takenLowerPaths[normalized(effectivePlanPath)] = effectivePlanPath

            if matchedExistingPath {
                items.append(PortableSyncItem(
                    trackID: track.id,
                    track: track,
                    action: .skipUnchanged,
                    relativePath: effectivePlanPath,
                    estimatedBytes: 0
                ))
            } else {
                let destinationInsideDrive = planPathCache.isSafeRelativePath(effectivePlanPath, checkLeafSymlink: true)
                let estBytes: Int64
                if !destinationInsideDrive {
                    estBytes = 0
                } else if willTranscode {
                    let duration = track.effectiveDurationSeconds
                    switch Self.effectiveRule(for: track, rule: profile.transcodeRule) {
                    case .transcodeLosslessToAAC(let kbps):
                        let rawEst = duration.isFinite ? duration * Double(max(0, kbps)) * 125.0 : .nan
                        if rawEst.isFinite, rawEst < Double(Int64.max) {
                            estBytes = max(64_000, Int64(clamped: rawEst))
                        } else {
                            estBytes = max(64_000, srcSize)
                        }
                    case _ where Self.cueSection(of: track) != nil:
                        // Only this track's share of the album file, at a typical lossless ratio.
                        let pcmBytesPerSecond = Double(max(0, track.sampleRate)) * Double(max(1, track.channels)) * Double(max(16, track.bitDepth)) / 8.0
                        let rawEst = duration.isFinite ? duration * pcmBytesPerSecond * 0.7 : .nan
                        if rawEst.isFinite, rawEst < Double(Int64.max) {
                            estBytes = max(128_000, Int64(clamped: rawEst))
                        } else {
                            estBytes = max(128_000, srcSize)
                        }
                    case .transcodeHiResToALAC16_44:
                        estBytes = max(128_000, Int64(clamped: Double(max(0, srcSize)) * 0.45))
                    default:
                        estBytes = max(128_000, srcSize)
                    }
                } else {
                    estBytes = max(0, srcSize)
                }
                let (nextBytesToWrite, writeOverflow) = bytesToWrite.addingReportingOverflow(estBytes)
                bytesToWrite = writeOverflow ? Int64.max : nextBytesToWrite
                if destinationInsideDrive,
                   let previous = ownEntries[key],
                   !otherProfileLowerPaths.contains(normalized(previous.relativePath)),
                   planPathCache.isSafeRelativePath(previous.relativePath, checkLeafSymlink: true),
                   fm.fileExists(atPath: destinationURL.appendingPathComponent(previous.relativePath).path) {
                    let (nextBytesToFree, freeOverflow) = bytesToFree.addingReportingOverflow(max(0, previous.syncedByteSize))
                    bytesToFree = freeOverflow ? Int64.max : nextBytesToFree
                }
                items.append(PortableSyncItem(
                    trackID: track.id,
                    track: track,
                    action: willTranscode ? .transcode : .copyOriginal,
                    relativePath: effectivePlanPath,
                    estimatedBytes: estBytes
                ))
            }
        }

        // Safe orphan pruning (P0-C & #85):
        // - ONLY ever consider paths explicitly recorded in THIS profile's own list.
        // - NEVER remove a path that another profile sharing this drive still lists.
        // - NEVER schedule removal for a path that a newly planned track (e.g. re-imported UUID) maps to!
        // - Schedule orphan removals FIRST so execution removes stale files before writing new ones.
        var orphanItems: [PortableSyncItem] = []
        if profile.pruneRemovedSonoKeepFiles {
            for (key, record) in ownEntries where !activeTrackIDStrings.contains(key) && record.sourceFileSize != Self.leftover {
                let normOrphan = record.relativePath.precomposedStringWithCanonicalMapping.lowercased()
                if let taken = takenLowerPaths[normOrphan], !Self.isAnotherSpelling(record.relativePath, of: taken, in: destinationURL) {
                    continue
                }
                if otherRecordsByPath[normOrphan]?.contains(where: {
                    !Self.isAnotherSpelling(record.relativePath, of: $0.relativePath, in: destinationURL)
                }) == true {
                    // Another profile still owns this file on the drive; drop it from our own list only.
                    ownEntries.removeValue(forKey: key)
                    continue
                }
                let orphanInsideDrive = planPathCache.isSafeRelativePath(record.relativePath, checkLeafSymlink: true)
                let orphanURL = destinationURL.appendingPathComponent(record.relativePath)
                let existsOnDisk = orphanInsideDrive && fm.fileExists(atPath: orphanURL.path)
                if existsOnDisk {
                    bytesToFree += max(0, record.syncedByteSize)
                }
                // P2: Always queue orphan cleanup so stale manifest entries are purged even if the file was already removed externally.
                orphanItems.append(PortableSyncItem(
                    trackID: record.trackID,
                    track: nil,
                    action: .removeOrphan,
                    relativePath: record.relativePath,
                    estimatedBytes: existsOnDisk ? record.syncedByteSize : 0
                ))
            }
        }
        let orderedItems = orphanItems + items

        let availBytes: Int64? = {
            if let vals = try? destinationURL.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
               let cap = vals.volumeAvailableCapacity {
                return Int64(cap)
            }
            return nil
        }()

        let plannedManifest: PortableSyncManifest? = rawManifest == nil ? nil : PortableSyncManifest(
            profileID: profile.id,
            deviceKind: profile.deviceKind,
            lastSyncedAt: ownPriorState?.lastSyncedAt ?? .distantPast,
            entries: ownEntries,
            playlistPaths: ownPlaylists,
            coverPaths: ownCovers,
            coverSizes: ownPriorState?.coverSizes,
            otherProfiles: otherProfilesMap.isEmpty ? nil : otherProfilesMap
        )

        return PortableSyncPlan(
            items: orderedItems,
            playlists: playlists,
            trackRelativePathsByID: trackPathsByID,
            existingManifest: plannedManifest,
            estimatedBytesToWrite: bytesToWrite,
            estimatedBytesToFree: bytesToFree,
            availableVolumeBytes: availBytes,
            lastOwnSync: ownPriorState?.lastSyncedAt
        )
    }

    /// "Song (2).flac" is where a second "Song.flac" went.
    private static func isSameOrDisambiguated(_ path: String, planned plannedRelPath: String) -> Bool {
        if path == plannedRelPath { return true }
        let plannedURL = URL(fileURLWithPath: plannedRelPath)
        let prevURL = URL(fileURLWithPath: path)
        guard plannedURL.deletingLastPathComponent().path == prevURL.deletingLastPathComponent().path,
              plannedURL.pathExtension.lowercased() == prevURL.pathExtension.lowercased() else {
            return false
        }
        let plannedBase = plannedURL.deletingPathExtension().lastPathComponent
        let prevBase = prevURL.deletingPathExtension().lastPathComponent
        return prevBase.hasPrefix("\(plannedBase) (") && prevBase.hasSuffix(")")
    }

    /// Stands in place of the size of the source when another target wrote its own version over the file.
    private static let replacedByAnotherTarget: Int64 = -1
    /// Stands in place of the size of the source while a song is on its way to a path where another file still is.
    private static let onItsWay: Int64 = -1
    /// Stands in place of the size of the source for a file that still has to be deleted, such as the old one of a renamed song.
    private static let leftover: Int64 = -2

    /// Whether the file another target wrote is the one this target would write now, given the same source file.
    private static func isMadeAlike(_ record: SyncedTrackRecord, _ track: Track, rule: PortableTranscodeRule) -> Bool {
        if record.transcodeRuleKey == manifestRuleKey(for: track, rule: rule) { return true }
        // Two rules that both leave this song as it is. A converted file has another ending or another size.
        let sourceExtension = URL(fileURLWithPath: track.filePath).pathExtension.lowercased()
        return track.userEditedFields.isEmpty && !shouldTranscode(track: track, rule: rule).transcode
            && !record.transcodeRuleKey.contains("_edits_") && !record.transcodeRuleKey.contains("_cue_")
            && record.syncedByteSize == record.sourceFileSize
            && URL(fileURLWithPath: record.relativePath).pathExtension.lowercased() == sourceExtension
    }

    /// Whether this target may write its version over the file of another target: the same song in the same format.
    private static func isSameForm(_ record: SyncedTrackRecord, _ track: Track, rule: PortableTranscodeRule) -> Bool {
        guard record.sourceFileSize != replacedByAnotherTarget else { return false }
        func format(_ key: String) -> Substring { key.range(of: "_edits_").map { key[..<$0.lowerBound] } ?? key[...] }
        return isMadeAlike(record, track, rule: rule)
            || record.trackID == track.id && format(record.transcodeRuleKey) == format(manifestRuleKey(for: track, rule: rule))
    }

    // MARK: - Execute Atomic Incremental Sync

    /// `lyrics` reads the words of a song from the library. The rows of a list only know that there are some. `cover` reads
    /// the picture with the given hash, for songs whose cover was chosen in the library and is not in their file.
    public func executeSync(
        plan: PortableSyncPlan,
        profile: PortableSyncProfile,
        destinationURL: URL,
        progress: (@Sendable (Int, Int, String) -> Void)? = nil,
        lyrics: (@Sendable (UUID) async -> (plain: String?, synced: String?)?)? = nil,
        cover: (@Sendable (String) async -> Data?)? = nil
    ) async throws -> PortableSyncReport {
        // P1 #2: Propagate parent task cancellation into the detached worker so Cancel stops promptly and saves manifest in defer.
        let worker = Task.detached(priority: .utility) {
            let fm = FileManager.default
            try fm.createDirectory(at: destinationURL, withIntermediateDirectories: true)
            let companions = CompanionFileCleaner(destination: destinationURL)

            // M1: Clean up any leftover `.sksync.tmp.*` temp files from a prior interrupted sync
            // before copying new files (never touches unrelated user files).
            _ = self.sweepStaleTempFiles(in: destinationURL)

            let ownInitialState = plan.existingManifest?.state(for: profile.id)
            var manifestEntries = ownInitialState?.entries ?? [:]
            var otherProfilesMap = plan.existingManifest?.otherProfileStates(excluding: profile.id) ?? [:]
            var otherEntriesByLowerPath: [String: [(profileKey: String, trackKey: String, record: SyncedTrackRecord)]] = [:]
            for (pKey, state) in otherProfilesMap {
                for (tKey, rec) in state.entries {
                    let norm = rec.relativePath.precomposedStringWithCanonicalMapping.lowercased()
                    otherEntriesByLowerPath[norm, default: []].append((pKey, tKey, rec))
                }
            }
            let plannedPathByLower = Dictionary(
                plan.trackRelativePathsByID.values.map { ($0.precomposedStringWithCanonicalMapping.lowercased(), $0) },
                uniquingKeysWith: { first, _ in first }
            )
            // Another Mac has its own number for the same song. In the lists of one library, another number is another song.
            let targetsOfThisLibrary = Set(otherProfilesMap.filter { _, state in
                state.entries.values.contains {
                    plan.trackRelativePathsByID[$0.trackID] != nil || ownInitialState?.entries[$0.trackID.uuidString] != nil
                }
            }.keys)
            func isOwnedByOtherProfile(_ path: String) -> Bool {
                (otherEntriesByLowerPath[path.precomposedStringWithCanonicalMapping.lowercased()] ?? []).contains {
                    !Self.isAnotherSpelling(path, of: $0.record.relativePath, in: destinationURL)
                }
            }
            func isPlanned(_ path: String) -> Bool {
                plannedPathByLower[path.precomposedStringWithCanonicalMapping.lowercased()].map {
                    !Self.isAnotherSpelling(path, of: $0, in: destinationURL)
                } ?? false
            }
            let otherCoverLowerPaths = Set(
                otherProfilesMap.values.flatMap { $0.coverPaths }.map { $0.precomposedStringWithCanonicalMapping.lowercased() }
            )
            let otherPlaylistLowerPaths = Set(
                otherProfilesMap.values.flatMap { $0.playlistPaths }.map { $0.precomposedStringWithCanonicalMapping.lowercased() }
            )
            var knownManagedLowerPaths = Set(
                manifestEntries.values.map { $0.relativePath.precomposedStringWithCanonicalMapping.lowercased() }
            )
            let unchangedLowerPaths = Set(plan.items.filter { $0.action == .skipUnchanged }.map {
                $0.relativePath.precomposedStringWithCanonicalMapping.lowercased()
            })
            // Which song the list of files names for each path.
            var ownerByLowerPath = Dictionary(
                manifestEntries.map { ($0.value.relativePath.precomposedStringWithCanonicalMapping.lowercased(), $0.key) },
                uniquingKeysWith: { first, _ in first }
            )
            var copied = 0
            var transcoded = 0
            var skipped = 0
            var removed = 0
            var bytesWritten: Int64 = 0
            var warnings: [String] = []
            var failedCount = 0
            var writtenAlbumFolders = Set<String>()
            var writtenPlaylistPaths: [String] = ownInitialState?.playlistPaths ?? []
            var managedCoverPaths: Set<String> = Set(ownInitialState?.coverPaths ?? [])
            var coverSizes = ownInitialState?.coverSizes ?? [:]
            for path in managedCoverPaths where coverSizes[path] == nil {
                // Written by version 1.0. One that is newer than its last sync was put there by somebody else. Two hours are
                // for drives that store the time without its zone.
                guard let facts = Self.fileFacts(of: destinationURL.appendingPathComponent(path)) else { continue }
                if facts.modified.timeIntervalSince(ownInitialState?.lastSyncedAt ?? .distantPast) < 7_200 {
                    coverSizes[path] = facts.size
                } else {
                    managedCoverPaths.remove(path)
                }
            }
            var managedCoverLowerPaths: Set<String> = Set(managedCoverPaths.map { $0.precomposedStringWithCanonicalMapping.lowercased() })
            // P2: Only populate paths for tracks that were actually skipped or synced cleanly (never failed tracks).
            var updatedTrackPaths: [UUID: String] = [:]

            let destRootStandard = destinationURL.standardizedFileURL.path
            func relativePathFromRoot(for url: URL) -> String? {
                let p = url.standardizedFileURL.path
                guard p.hasPrefix(destRootStandard + "/") else { return nil }
                return String(p.dropFirst(destRootStandard.count + 1))
            }
            func isManagedCoverFile(at coverURL: URL, norm coverNorm: String) -> Bool {
                guard managedCoverLowerPaths.contains(coverNorm), !otherCoverLowerPaths.contains(coverNorm) else { return false }
                return managedCoverPaths.contains { existing in
                    existing.precomposedStringWithCanonicalMapping.lowercased() == coverNorm
                        && coverSizes[existing] == Self.fileFacts(of: coverURL)?.size
                        && Self.isSafeRelativePath(existing, inside: destinationURL)
                        && Self.isSameFileOnDisk(destinationURL.appendingPathComponent(existing), coverURL)
                }
            }
            func pruneEmptyAncestorsAndOrphanCover(startingAt dir: URL) {
                var current = dir.standardizedFileURL
                while current.path != destRootStandard && current.path.hasPrefix(destRootStandard + "/") {
                    guard let entries = try? fm.contentsOfDirectory(atPath: current.path) else { break }
                    let nonHidden = entries.filter { $0 != ".DS_Store" }
                    if nonHidden.isEmpty {
                        try? fm.removeItem(at: current)
                    } else if nonHidden.count == 1 && nonHidden[0].lowercased() == "cover.jpg" {
                        // P1-2: ONLY delete cover.jpg if SonoKeep explicitly wrote it and recorded it in the manifest!
                        let coverURL = current.appendingPathComponent(nonHidden[0])
                        if let coverRel = relativePathFromRoot(for: coverURL) {
                            let coverNorm = coverRel.precomposedStringWithCanonicalMapping.lowercased()
                            if isManagedCoverFile(at: coverURL, norm: coverNorm) {
                                let remainingSameNorm = managedCoverPaths.filter { existing in
                                    existing.precomposedStringWithCanonicalMapping.lowercased() == coverNorm
                                        && !Self.hasExactSamePathBytes(existing, coverRel)
                                        && Self.isSafeRelativePath(existing, inside: destinationURL)
                                        && Self.isDifferentFileOnDisk(destinationURL.appendingPathComponent(existing), coverURL)
                                }
                                try? fm.removeItem(at: coverURL)
                                managedCoverPaths = managedCoverPaths.filter {
                                    $0.precomposedStringWithCanonicalMapping.lowercased() != coverNorm
                                }.union(remainingSameNorm)
                                if remainingSameNorm.isEmpty {
                                    managedCoverLowerPaths.remove(coverNorm)
                                }
                                try? fm.removeItem(at: current)
                            } else {
                                break
                            }
                        } else {
                            break
                        }
                    } else {
                        break
                    }
                    current = current.deletingLastPathComponent().standardizedFileURL
                }
            }

            func note(_ kind: PortableSyncJournalEvent.Kind, _ id: UUID, _ record: SyncedTrackRecord? = nil) -> Bool {
                self.appendJournalEvent(
                    PortableSyncJournalEvent(
                        kind: kind, profileID: profile.id, deviceKind: profile.deviceKind,
                        trackID: id, record: record, coverPath: nil, timestamp: Date()
                    ),
                    to: destinationURL
                )
            }
            /// Puts a file into the list that will be deleted, now or at the next sync. Without this nobody would know it any
            /// more when the drive is pulled out, or when it cannot be deleted.
            func noteLeftover(at path: String) throws -> UUID {
                let id = UUID()
                let record = SyncedTrackRecord(
                    trackID: id, relativePath: path, sourceFileSize: Self.leftover, sourceModifiedEpoch: 0,
                    transcodeRuleKey: "leftover", artworkHash: nil, syncedByteSize: 0
                )
                guard note(.upsert, id, record) else { throw CocoaError(.fileWriteOutOfSpace) }
                manifestEntries[id.uuidString] = record
                return id
            }
            /// Deletes a file that is in the list under `id`. It stays in the list when it cannot be deleted.
            func deleteLeftover(_ id: UUID, at url: URL) {
                try? fm.removeItem(at: url)
                guard !fm.fileExists(atPath: url.path) else { return }
                companions.removeCompanion(of: url)
                manifestEntries[id.uuidString] = nil
                _ = note(.remove, id)
                pruneEmptyAncestorsAndOrphanCover(startingAt: url.deletingLastPathComponent())
            }

            // P1-18: Always persist manifest progress in defer even on cancellation or partial error.
            func currentManifest() -> PortableSyncManifest {
                PortableSyncManifest(
                    profileID: profile.id,
                    deviceKind: profile.deviceKind,
                    lastSyncedAt: Date(),
                    entries: manifestEntries,
                    playlistPaths: writtenPlaylistPaths,
                    coverPaths: Array(managedCoverPaths).sorted(),
                    coverSizes: coverSizes.filter { managedCoverPaths.contains($0.key) },
                    otherProfiles: otherProfilesMap.isEmpty ? nil : otherProfilesMap
                )
            }
            defer {
                try? self.writeManifest(currentManifest(), to: destinationURL)
                for name in [PortableSyncManifest.filename, PortableSyncManifest.copyFilename, PortableSyncManifest.journalFilename] {
                    companions.removeCompanion(of: destinationURL.appendingPathComponent(name))
                }
            }

            // Only what there is to do. Counting songs that stay as they are would fill the bar at once and then leave it
            // standing while the few new ones are copied.
            let totalSteps = max(1, plan.items.filter { $0.action != .skipUnchanged }.count + plan.playlists.count)
            var currentStep = 0
            var filesSinceManifestCheckpoint = 0

            // P0-C: Execute removals first, then writes/skips.
            var syncPathCache = Self.PathContainmentCache(destinationURL: destinationURL)
            let sortedItems = plan.items.sorted { lhs, rhs in
                let lhsRank = lhs.action == .removeOrphan ? 0 : 1
                let rhsRank = rhs.action == .removeOrphan ? 0 : 1
                return lhsRank < rhsRank
            }

            for item in sortedItems {
                if Task.isCancelled { break }
                if item.action != .skipUnchanged { currentStep += 1 }
                switch item.action {
                case .skipUnchanged:
                    skipped += 1
                    if syncPathCache.isSafeRelativePath(item.relativePath, checkLeafSymlink: true) {
                        companions.removeCompanion(of: destinationURL.appendingPathComponent(item.relativePath))
                    }
                    if let id = item.trackID {
                        updatedTrackPaths[id] = item.relativePath
                    }

                case .removeOrphan:
                    guard syncPathCache.isSafeRelativePath(item.relativePath, checkLeafSymlink: true) else {
                        warnings.append(String(localized: "Ignored unsafe manifest path: \(item.relativePath)"))
                        if let id = item.trackID { manifestEntries.removeValue(forKey: id.uuidString) }
                        continue
                    }
                    let normRel = item.relativePath.precomposedStringWithCanonicalMapping.lowercased()
                    // Double-check P0-C & #85: never delete a path targeted by an active track or owned by another profile.
                    if !isPlanned(item.relativePath) && !isOwnedByOtherProfile(item.relativePath) {
                        let targetURL = destinationURL.appendingPathComponent(item.relativePath)
                        if fm.fileExists(atPath: targetURL.path) {
                            try? fm.removeItem(at: targetURL)
                            guard !fm.fileExists(atPath: targetURL.path) else {
                                // Stays in the list, so that the next sync tries again.
                                warnings.append(String(localized: "Failed to sync \(item.relativePath): \(CocoaError(.fileWriteNoPermission).localizedDescription)"))
                                failedCount += 1
                                continue
                            }
                            companions.removeCompanion(of: targetURL)
                            removed += 1
                            pruneEmptyAncestorsAndOrphanCover(startingAt: targetURL.deletingLastPathComponent())
                        }
                        if plannedPathByLower[normRel] == nil { knownManagedLowerPaths.remove(normRel) }
                    }
                    if let id = item.trackID {
                        manifestEntries.removeValue(forKey: id.uuidString)
                        self.appendJournalEvent(
                            PortableSyncJournalEvent(
                                kind: .remove,
                                profileID: profile.id,
                                deviceKind: profile.deviceKind,
                                trackID: id,
                                record: nil,
                                coverPath: nil,
                                timestamp: Date()
                            ),
                            to: destinationURL
                        )
                    }
                    progress?(currentStep, totalSteps, String(localized: "Removed: \(item.relativePath)"))

                case .copyOriginal, .transcode:
                    guard var track = item.track else { continue }
                    guard syncPathCache.isSafeRelativePath(item.relativePath, checkLeafSymlink: true) else {
                        if Self.isSyntacticallySafeRelativePath(item.relativePath) {
                            warnings.append(String(localized: "Skipped \(track.displayTitle) because its destination is in a linked folder."))
                        } else {
                            warnings.append(String(localized: "Skipped \(track.displayTitle) because its destination path is outside the drive."))
                        }
                        failedCount += 1
                        continue
                    }
                    let sourceURL = URL(fileURLWithPath: track.filePath)
                    guard fm.fileExists(atPath: sourceURL.path) else {
                        warnings.append(String(localized: "Missing source file: \(track.displayTitle)"))
                        failedCount += 1
                        continue
                    }

                    if track.hasLyricsFlag == true, track.lyricsPlain == nil, track.lyricsSyncedLRC == nil,
                       item.action == .transcode || !track.userEditedFields.isEmpty,
                       let words = await lyrics?(track.id) {
                        track.lyricsPlain = words.plain
                        track.lyricsSyncedLRC = words.synced
                    }
                    var ownCover: Data?
                    if track.userEditedFields.contains(TrackMetadataField.artwork.rawValue), let hash = track.artworkHash, !hash.isEmpty {
                        ownCover = await cover?(hash)
                    }

                    // P0-C & #85: Never overwrite a pre-existing non-SonoKeep file or another profile's different-format file!
                    // Disambiguate cleanly with " (2)" so unrelated or differently-formatted drive files stay untouched.
                    var effectiveRelPath = item.relativePath
                    var destURL = destinationURL.appendingPathComponent(effectiveRelPath)
                    let initialNorm = effectiveRelPath.precomposedStringWithCanonicalMapping.lowercased()
                    let destExistsOnDisk = fm.fileExists(atPath: destURL.path)
                    let othersHere = (otherEntriesByLowerPath[initialNorm] ?? []).filter {
                        !Self.isAnotherSpelling($0.record.relativePath, of: item.relativePath, in: destinationURL)
                    }
                    // This song goes elsewhere when another target has a different one at this path. For the lists of another
                    // Mac that cannot be known, so its song is replaced once. It then goes elsewhere itself.
                    let wasReplacedHere = manifestEntries[track.id.uuidString].map {
                        $0.sourceFileSize == Self.replacedByAnotherTarget
                            && $0.relativePath.precomposedStringWithCanonicalMapping.lowercased() == initialNorm
                    } ?? false
                    let belongsToAnotherSong = othersHere.contains {
                        $0.record.trackID != track.id && (wasReplacedHere || targetsOfThisLibrary.contains($0.profileKey))
                    }
                    let destIsOwnManagedFile: Bool = {
                        guard destExistsOnDisk, !belongsToAnotherSong, knownManagedLowerPaths.contains(initialNorm) else { return false }
                        guard let owner = ownerByLowerPath[initialNorm],
                              let ownerRecord = manifestEntries[owner],
                              othersHere.isEmpty || ownerRecord.sourceFileSize != Self.replacedByAnotherTarget,
                              Self.isSafeRelativePath(ownerRecord.relativePath, inside: destinationURL) else {
                            return false
                        }
                        return Self.isSameFileOnDisk(destinationURL.appendingPathComponent(ownerRecord.relativePath), destURL)
                    }()
                    let destIsOtherSameRuleManagedFile: Bool = {
                        guard destExistsOnDisk, !destIsOwnManagedFile, !belongsToAnotherSong else { return false }
                        for entry in othersHere {
                            let rec = entry.record
                            guard Self.isSameForm(rec, track, rule: profile.transcodeRule),
                                  Self.isSafeRelativePath(rec.relativePath, inside: destinationURL) else {
                                continue
                            }
                            if Self.isSameFileOnDisk(destinationURL.appendingPathComponent(rec.relativePath), destURL) {
                                return true
                            }
                        }
                        return false
                    }()
                    let destIsManagedFile = destIsOwnManagedFile || destIsOtherSameRuleManagedFile
                    let ownedByOtherPreservedTrack: Bool = {
                        guard !profile.pruneRemovedSonoKeepFiles,
                              let owner = ownerByLowerPath[initialNorm],
                              owner != track.id.uuidString,
                              let ownerID = UUID(uuidString: owner),
                              plan.trackRelativePathsByID[ownerID] == nil,
                              let ownerRecord = manifestEntries[owner],
                              Self.isSafeRelativePath(ownerRecord.relativePath, inside: destinationURL) else {
                            return false
                        }
                        let ownerURL = destinationURL.appendingPathComponent(ownerRecord.relativePath)
                        return fm.fileExists(atPath: ownerURL.path) && !Self.isSameFileOnDisk(ownerURL, destURL)
                    }()
                    if (destExistsOnDisk && !destIsManagedFile) || ownedByOtherPreservedTrack {
                        let ext = destURL.pathExtension
                        let baseWithoutExt = destURL.deletingPathExtension().lastPathComponent
                        let relDir = (effectiveRelPath as NSString).deletingLastPathComponent
                        var suffix = 2
                        while true {
                            let candidateName = ext.isEmpty ? "\(baseWithoutExt) (\(suffix))" : "\(baseWithoutExt) (\(suffix)).\(ext)"
                            let candidateRel = relDir.isEmpty || relDir == "." ? candidateName : "\(relDir)/\(candidateName)"
                            let candidateURL = destinationURL.appendingPathComponent(candidateRel)
                            let candidateNorm = candidateRel.precomposedStringWithCanonicalMapping.lowercased()
                            if !fm.fileExists(atPath: candidateURL.path) && !knownManagedLowerPaths.contains(candidateNorm)
                                && otherEntriesByLowerPath[candidateNorm] == nil
                                && plannedPathByLower[candidateNorm] == nil {
                                effectiveRelPath = candidateRel
                                destURL = candidateURL
                                warnings.append(String(localized: "Preserved existing drive file at \(item.relativePath); wrote \(candidateRel) instead."))
                                break
                            }
                            suffix += 1
                        }
                    }
                    guard syncPathCache.isSafeRelativePath(effectiveRelPath, checkLeafSymlink: true) else {
                        if Self.isSyntacticallySafeRelativePath(effectiveRelPath) {
                            warnings.append(String(localized: "Skipped \(track.displayTitle) because its destination is in a linked folder."))
                        } else {
                            warnings.append(String(localized: "Skipped \(track.displayTitle) because its destination path is outside the drive."))
                        }
                        failedCount += 1
                        continue
                    }

                    // P2-2: Remember any old managed path for this track, but only delete it AFTER the new write/transcode succeeds!
                    let pendingOldManagedRelPath: String? = {
                        guard let oldPath = manifestEntries[track.id.uuidString]?.relativePath,
                              !Self.hasExactSamePathBytes(oldPath, effectiveRelPath) else { return nil }
                        let oldNorm = oldPath.precomposedStringWithCanonicalMapping.lowercased()
                        // Another song of this plan may get the name. Until it does, the file there is this song's old one,
                        // which nobody would know any more if the sync ended before that.
                        let isStillOurs = ownerByLowerPath[oldNorm] == track.id.uuidString && !unchangedLowerPaths.contains(oldNorm)
                        // Case-only or Unicode-normalization rename (distinct file on case-sensitive or non-normalizing drives).
                        let isOtherSpelling = oldNorm == effectiveRelPath.precomposedStringWithCanonicalMapping.lowercased()
                        return !isPlanned(oldPath) || isStillOurs || isOtherSpelling ? oldPath : nil
                    }()

                    let parentDir = destURL.deletingLastPathComponent()
                    do {
                        try companions.createFolder(parentDir)

                        let tmpURL = parentDir.appendingPathComponent(".sksync.tmp.\(UUID().uuidString).\(destURL.pathExtension)")
                        defer {
                            try? fm.removeItem(at: tmpURL)
                            companions.removeCompanion(of: tmpURL)
                            companions.removeCompanion(of: destURL)
                        }

                        // Capture source file size and modification date before opening the source file so an edit made
                        // while copying or transcoding leaves newer stats on disk and triggers a re-sync next time.
                        let srcAttrs = try? fm.attributesOfItem(atPath: sourceURL.path)
                        let srcSize = (srcAttrs?[.size] as? NSNumber)?.int64Value ?? track.fileSize
                        let srcMtime = (srcAttrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0

                        if item.action == .transcode {
                            // P1 #3: Never copy raw non-M4A source bytes into a .m4a target on transcode failure.
                            // Skip the failed file with a clear warning so it is neither corrupted nor marked complete in manifest.
                            let transcodeTrack = Self.trackForTranscodeTags(from: track, sourceURL: sourceURL)
                            try Self.transcodeSandboxNative(
                                from: sourceURL,
                                to: tmpURL,
                                rule: Self.effectiveRule(for: track, rule: profile.transcodeRule),
                                track: transcodeTrack,
                                artworkPolicy: profile.artworkPolicy,
                                cover: ownCover
                            )
                        } else {
                            try fm.copyItem(at: sourceURL, to: tmpURL)
                            if !track.userEditedFields.isEmpty {
                                // Not every format can be written. The unedited copy is still good music.
                                try? MetadataIO.writeUserEdits(of: track, intoCopyAt: tmpURL, cover: ownCover)
                            }
                        }

                        let writtenSize = ((try? fm.attributesOfItem(atPath: tmpURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
                        let syncedRecord = SyncedTrackRecord(
                            trackID: track.id,
                            relativePath: effectiveRelPath,
                            sourceFileSize: srcSize,
                            sourceModifiedEpoch: srcMtime,
                            transcodeRuleKey: Self.manifestRuleKey(for: track, rule: profile.transcodeRule),
                            artworkHash: track.artworkHash,
                            syncedByteSize: writtenSize
                        )

                        // The song has to be on the drive before any list says so.
                        DriveFlush.keepOrder(tmpURL)

                        let writtenNorm = effectiveRelPath.precomposedStringWithCanonicalMapping.lowercased()
                        let priorOwnerByPath = ownerByLowerPath[writtenNorm]
                        var removedOwner: (key: String, id: UUID, record: SyncedTrackRecord)? = nil
                        var supersededOwnerRelPath: String? = nil
                        if let owner = priorOwnerByPath, owner != track.id.uuidString, let ownerID = UUID(uuidString: owner),
                           let ownerRecord = manifestEntries[owner],
                           ownerRecord.relativePath.precomposedStringWithCanonicalMapping.lowercased() == writtenNorm {
                            if !Self.hasExactSamePathBytes(ownerRecord.relativePath, effectiveRelPath) {
                                supersededOwnerRelPath = ownerRecord.relativePath
                            }
                            removedOwner = (owner, ownerID, ownerRecord)
                        }
                        ownerByLowerPath[writtenNorm] = track.id.uuidString

                        // Written down first: a player unplugged right after the move would otherwise hold a file SonoKeep does
                        // not know, and the next sync would add "Song (2)" beside it. A song on its way to a path where
                        // another file is counts as changed until it is there.
                        let priorRecord = manifestEntries[track.id.uuidString]
                        let isNotedHere = priorRecord.map { Self.hasExactSamePathBytes($0.relativePath, effectiveRelPath) } ?? false
                        // A file that somebody put here while this song was being converted is not ours. The move then fails.
                        let replacesFile = destExistsOnDisk && effectiveRelPath == item.relativePath && fm.fileExists(atPath: destURL.path)
                        var leftovers: [(id: UUID, url: URL)] = []
                        do {
                            for path in [supersededOwnerRelPath, pendingOldManagedRelPath].compactMap({ $0 }) {
                                let norm = path.precomposedStringWithCanonicalMapping.lowercased()
                                let url = destinationURL.appendingPathComponent(path)
                                guard syncPathCache.isSafeRelativePath(path, checkLeafSymlink: true), !isOwnedByOtherProfile(path),
                                      fm.fileExists(atPath: url.path),
                                      norm != writtenNorm || !replacesFile || Self.isDifferentFileOnDisk(url, destURL) else { continue }
                                leftovers.append((try noteLeftover(at: path), url))
                            }
                            if !isNotedHere || !replacesFile {
                                var onItsWay = syncedRecord
                                if replacesFile { onItsWay.sourceFileSize = Self.onItsWay }
                                guard note(.upsert, track.id, onItsWay) else { throw CocoaError(.fileWriteOutOfSpace) }
                            }
                            if let owner = removedOwner {
                                // The file there was another song. After a pulled cable the list must not say that it is still here.
                                manifestEntries[owner.key] = nil
                                guard note(.remove, owner.id) else { throw CocoaError(.fileWriteOutOfSpace) }
                            }
                            if replacesFile {
                                _ = try fm.replaceItemAt(destURL, withItemAt: tmpURL)
                            } else {
                                try fm.moveItem(at: tmpURL, to: destURL)
                            }
                        } catch {
                            ownerByLowerPath[writtenNorm] = priorOwnerByPath
                            for old in leftovers {
                                manifestEntries[old.id.uuidString] = nil
                                _ = note(.remove, old.id)
                            }
                            _ = priorRecord == nil ? note(.remove, track.id) : note(.upsert, track.id, priorRecord)
                            if let prior = removedOwner {
                                manifestEntries[prior.key] = prior.record
                                _ = note(.upsert, prior.id, prior.record)
                            }
                            throw error
                        }
                        manifestEntries[track.id.uuidString] = syncedRecord
                        knownManagedLowerPaths.insert(writtenNorm)
                        updatedTrackPaths[track.id] = effectiveRelPath
                        if replacesFile { _ = note(.upsert, track.id, syncedRecord) }
                        for old in leftovers {
                            let norm = relativePathFromRoot(for: old.url)?.precomposedStringWithCanonicalMapping.lowercased()
                            deleteLeftover(old.id, at: old.url)
                            if let norm, norm != writtenNorm {
                                if manifestEntries[old.id.uuidString] == nil {
                                    removed += 1
                                    knownManagedLowerPaths.remove(norm)
                                } else {
                                    ownerByLowerPath[norm] = old.id.uuidString
                                }
                            }
                        }

                        if item.action == .transcode {
                            transcoded += 1
                        } else {
                            copied += 1
                        }

                        // Another target had this file in another format, or from another file. It keeps the path in its list,
                        // so that nobody deletes the file, and its next sync writes the song again.
                        for (index, entry) in (otherEntriesByLowerPath[writtenNorm] ?? []).enumerated()
                        where (!Self.isSameForm(entry.record, track, rule: profile.transcodeRule) || entry.record.trackID != track.id
                            && (entry.record.sourceFileSize != srcSize || abs(entry.record.sourceModifiedEpoch - srcMtime) >= 1.5))
                            && !Self.isDifferentFileOnDisk(destinationURL.appendingPathComponent(entry.record.relativePath), destURL) {
                            guard let state = otherProfilesMap[entry.profileKey] else { continue }
                            var replaced = entry.record
                            replaced.sourceFileSize = Self.replacedByAnotherTarget
                            otherEntriesByLowerPath[writtenNorm]?[index].record = replaced
                            otherProfilesMap[entry.profileKey]?.entries[entry.trackKey] = replaced
                            self.appendJournalEvent(
                                PortableSyncJournalEvent(
                                    kind: .upsert, profileID: state.profileID, deviceKind: state.deviceKind,
                                    trackID: replaced.trackID, record: replaced, coverPath: nil, timestamp: state.lastSyncedAt
                                ),
                                to: destinationURL
                            )
                        }

                        bytesWritten += writtenSize

                        // Optionally write album cover.jpg once per album folder (Rockbox / DAP standard)
                        let coverChanged = priorRecord.map { $0.artworkHash != track.artworkHash } ?? false
                        if profile.artworkPolicy.writeFolderCoverJPG {
                            let folderKey = parentDir.path
                            if !writtenAlbumFolders.contains(folderKey) {
                                writtenAlbumFolders.insert(folderKey)
                                let coverDest = parentDir.appendingPathComponent("cover.jpg")
                                if let coverRel = relativePathFromRoot(for: coverDest),
                                   syncPathCache.isSafeRelativePath(coverRel, checkLeafSymlink: true) {
                                    let isOwnCover = isManagedCoverFile(
                                        at: coverDest,
                                        norm: coverRel.precomposedStringWithCanonicalMapping.lowercased()
                                    )
                                    if !fm.fileExists(atPath: coverDest.path) || (coverChanged && isOwnCover),
                                       let jpeg = Self.loadBaselineJPEGArtwork(
                                           from: sourceURL, maxDimensionPx: profile.artworkPolicy.maxDimensionPx, own: ownCover
                                       ) {
                                        self.appendJournalEvent(
                                            PortableSyncJournalEvent(
                                                kind: .upsert, profileID: profile.id, deviceKind: profile.deviceKind,
                                                trackID: track.id, record: nil, coverPath: coverRel,
                                                coverSize: Int64(jpeg.count), timestamp: Date()
                                            ),
                                            to: destinationURL
                                        )
                                        if Self.writeFolderCover(jpeg, to: coverDest) {
                                            managedCoverPaths.insert(coverRel)
                                            coverSizes[coverRel] = Int64(jpeg.count)
                                            managedCoverLowerPaths.insert(coverRel.precomposedStringWithCanonicalMapping.lowercased())
                                        }
                                        companions.removeCompanion(of: coverDest)
                                    }
                                }
                            }
                        }

                        // Every finished track is in the journal by now, so a crash or a pulled cable loses nothing.
                        // The full list is only rewritten when the journal has grown: for a large library it is
                        // several megabytes, and writing it after every few songs is slow and wears the card out.
                        filesSinceManifestCheckpoint += 1
                        if filesSinceManifestCheckpoint >= max(100, manifestEntries.count / 4) {
                            filesSinceManifestCheckpoint = 0
                            try? self.writeManifest(currentManifest(), to: destinationURL)
                        }

                        let label = item.action == .transcode
                            ? String(localized: "Transcoded: \(track.displayTitle)")
                            : String(localized: "Copied: \(track.displayTitle)")
                        progress?(currentStep, totalSteps, label)
                    } catch {
                        // P1-18: Continue past per-file failures instead of aborting the entire sync without saving manifest.
                        if error is CancellationError { continue }
                        failedCount += 1
                        warnings.append(String(localized: "Failed to sync \(track.displayTitle): \(error.localizedDescription)"))
                    }
                }
            }

            // Files that an earlier sync could not delete. Only when all songs are there, because one of them may be the last copy.
            if failedCount == 0, !Task.isCancelled, manifestEntries.values.contains(where: { $0.sourceFileSize == Self.leftover }) {
                let paths = Dictionary(grouping: manifestEntries.values) { $0.relativePath.precomposedStringWithCanonicalMapping.lowercased() }
                for records in paths.values {
                    for old in records where old.sourceFileSize == Self.leftover {
                        let url = destinationURL.appendingPathComponent(old.relativePath)
                        let isNeeded = isOwnedByOtherProfile(old.relativePath) || records.contains {
                            $0.sourceFileSize != Self.leftover
                                && !Self.isDifferentFileOnDisk(url, destinationURL.appendingPathComponent($0.relativePath))
                        }
                        if isNeeded || !syncPathCache.isSafeRelativePath(old.relativePath, checkLeafSymlink: true) {
                            manifestEntries[old.trackID.uuidString] = nil
                        } else {
                            deleteLeftover(old.trackID, at: url)
                        }
                    }
                }
            }

            // Keep previously synced tracks in playlists when this run could not rewrite them
            // (for example, when their music disk is unavailable or their folder became a link),
            // as long as their manifest entry was not superseded by another track and the file still exists.
            for item in plan.items where item.action != .removeOrphan {
                guard let id = item.trackID, updatedTrackPaths[id] == nil else { continue }
                if let entry = manifestEntries[id.uuidString],
                   Self.isSyntacticallySafeRelativePath(entry.relativePath),
                   fm.fileExists(atPath: destinationURL.appendingPathComponent(entry.relativePath).path) {
                    updatedTrackPaths[id] = entry.relativePath
                }
            }

            // Export relative .m3u8 playlists (skip if cancelled)
            if !Task.isCancelled {
                let resolvedPlaylistDir = Self.resolvedPlaylistDirectory(profile.playlistDirectory, inside: destinationURL)
                let playlistDirTrimmed = resolvedPlaylistDir.relativeDirectory
                let playlistRootURL = resolvedPlaylistDir.directoryURL
                if resolvedPlaylistDir.fellBack && !plan.playlists.isEmpty {
                    warnings.append(String(localized: "Playlist folder \"\(profile.playlistDirectory)\" could not be used; playlists were placed in the drive root."))
                }
                if !plan.playlists.isEmpty { try? companions.createFolder(playlistRootURL) }

                let tracksByID = Dictionary(plan.items.compactMap { item -> (UUID, Track)? in
                    guard let id = item.trackID, let track = item.track else { return nil }
                    return (id, track)
                }, uniquingKeysWith: { first, _ in first })
                let previousPlaylists = Set(ownInitialState?.playlistPaths ?? [])
                var previousPlaylistsByLower: [String: [String]] = [:]
                for prevPL in previousPlaylists {
                    previousPlaylistsByLower[prevPL.precomposedStringWithCanonicalMapping.lowercased(), default: []].append(prevPL)
                }
                var otherPlaylistsByLower: [String: [String]] = [:]
                for state in otherProfilesMap.values {
                    for otherPL in state.playlistPaths {
                        otherPlaylistsByLower[otherPL.precomposedStringWithCanonicalMapping.lowercased(), default: []].append(otherPL)
                    }
                }
                var claimedThisRunLower = Set<String>()
                var newlyWrittenPlaylists: [String] = []
                var failedPlaylistLowerPaths = Set<String>()

                var stoppedEarly = false
                for pl in plan.playlists {
                    if Task.isCancelled {
                        stoppedEarly = true
                        break
                    }
                    currentStep += 1
                    let safeName = Self.sanitizePathComponent(pl.name, fat32Safe: profile.fat32SafeFilenames, maxLength: 80)
                    let baseFilename = "\(safeName).m3u8"
                    let baseRelPLPath = playlistDirTrimmed.isEmpty ? baseFilename : "\(playlistDirTrimmed)/\(baseFilename)"
                    let baseNorm = baseRelPLPath.precomposedStringWithCanonicalMapping.lowercased()

                    var lines = ["#EXTM3U"]
                    for tid in pl.trackIDs {
                        guard let trackRel = updatedTrackPaths[tid] else { continue }
                        if let track = tracksByID[tid] {
                            let secs = Int(clamped: track.effectiveDurationSeconds.rounded())
                            let label = "\(track.artistDisplay) - \(track.displayTitle)"
                                .components(separatedBy: .newlines).joined(separator: " ")
                            lines.append("#EXTINF:\(secs),\(label)")
                        }
                        lines.append(Self.path(to: trackRel, fromFolder: playlistDirTrimmed))
                    }
                    let content = Data((lines.joined(separator: "\n") + "\n").utf8)

                    // P0: Never overwrite a user's pre-existing non-manifest .m3u8 playlist on the drive!
                    var relPLPath = baseRelPLPath
                    var plURL = playlistRootURL.appendingPathComponent(baseFilename)
                    let baseExistsOnDisk = fm.fileExists(atPath: plURL.path)
                    let isThisFile = { (path: String) in
                        Self.isSafeRelativePath(path, inside: destinationURL)
                            && Self.isSameFileOnDisk(destinationURL.appendingPathComponent(path), plURL)
                    }
                    // The playlist of another target may have the same name and other songs. Two targets of one Mac that
                    // export the same playlist share the file.
                    let baseIsManaged = baseExistsOnDisk && (
                        previousPlaylistsByLower[baseNorm]?.contains(where: isThisFile) ?? false
                            || otherPlaylistsByLower[baseNorm]?.contains(where: isThisFile) ?? false
                            && (try? Data(contentsOf: plURL)) == content
                    )
                    if (baseExistsOnDisk && !baseIsManaged) || claimedThisRunLower.contains(baseNorm) {
                        var suffix = 2
                        while true {
                            let candidateName = "\(safeName) (\(suffix)).m3u8"
                            let candidateRel = playlistDirTrimmed.isEmpty ? candidateName : "\(playlistDirTrimmed)/\(candidateName)"
                            let candidateNorm = candidateRel.precomposedStringWithCanonicalMapping.lowercased()
                            let candidateURL = playlistRootURL.appendingPathComponent(candidateName)
                            let candidateExistsOnDisk = fm.fileExists(atPath: candidateURL.path)
                            let canReuseManaged = !claimedThisRunLower.contains(candidateNorm) && (previousPlaylistsByLower[candidateNorm]?.contains { prevPL in
                                Self.isSafeRelativePath(prevPL, inside: destinationURL)
                                    && (!candidateExistsOnDisk || Self.isSameFileOnDisk(destinationURL.appendingPathComponent(prevPL), candidateURL))
                            } ?? false)
                            let isFreeOnDisk = !candidateExistsOnDisk && !claimedThisRunLower.contains(candidateNorm)
                            if canReuseManaged || isFreeOnDisk {
                                relPLPath = candidateRel
                                plURL = candidateURL
                                if !canReuseManaged {
                                    warnings.append(String(localized: "Preserved existing drive playlist at \(baseRelPLPath); wrote \(candidateRel) instead."))
                                }
                                break
                            }
                            suffix += 1
                        }
                    }
                    guard Self.isSafeRelativePath(relPLPath, inside: destinationURL) else {
                        failedPlaylistLowerPaths.insert(relPLPath.precomposedStringWithCanonicalMapping.lowercased())
                        warnings.append(String(localized: "Skipped playlist \(pl.name) because its destination path is outside the drive."))
                        failedCount += 1
                        continue
                    }
                    claimedThisRunLower.insert(relPLPath.precomposedStringWithCanonicalMapping.lowercased())

                    let tmpPL = playlistRootURL.appendingPathComponent(".skpl.tmp.\(UUID().uuidString)")
                    do {
                        let before = try? Data(contentsOf: plURL)
                        if before == content, previousPlaylists.contains(where: { Self.hasExactSamePathBytes($0, relPLPath) }) {
                            newlyWrittenPlaylists.append(relPLPath)
                            progress?(currentStep, totalSteps, String(localized: "Playlist: \(pl.name)"))
                            continue
                        }
                        try content.write(to: tmpPL)
                        if before == nil {
                            guard self.appendJournalEvent(
                                PortableSyncJournalEvent(
                                    kind: .playlist, profileID: profile.id, deviceKind: profile.deviceKind, trackID: profile.id,
                                    record: nil, coverPath: nil, playlistPath: relPLPath, timestamp: Date()
                                ),
                                to: destinationURL
                            ) else { throw CocoaError(.fileWriteOutOfSpace) }
                        }
                        if fm.fileExists(atPath: plURL.path) {
                            _ = try fm.replaceItemAt(plURL, withItemAt: tmpPL)
                        } else {
                            try fm.moveItem(at: tmpPL, to: plURL)
                        }
                        companions.removeCompanion(of: plURL)
                        newlyWrittenPlaylists.append(relPLPath)
                        if before != nil, before != content {
                            // Another target that shared this file looks again whether it still says the same.
                            let norm = relPLPath.precomposedStringWithCanonicalMapping.lowercased()
                            for key in otherProfilesMap.keys {
                                otherProfilesMap[key]?.playlistPaths.removeAll { path in
                                    path.precomposedStringWithCanonicalMapping.lowercased() == norm
                                        && !Self.isDifferentFileOnDisk(destinationURL.appendingPathComponent(path), plURL)
                                }
                            }
                        }
                        progress?(currentStep, totalSteps, String(localized: "Playlist: \(pl.name)"))
                    } catch {
                        try? fm.removeItem(at: tmpPL)
                        companions.removeCompanion(of: tmpPL)
                        failedPlaylistLowerPaths.insert(relPLPath.precomposedStringWithCanonicalMapping.lowercased())
                        warnings.append(String(localized: "Failed to write playlist \(pl.name): \(error.localizedDescription)"))
                        failedCount += 1
                    }
                }

                // P2-3: Compare case-insensitively (protects case-only renames on FAT32/APFS) and never prune playlists whose write failed this run.
                var newPlaylistByLower: [String: String] = [:]
                for plPath in newlyWrittenPlaylists {
                    newPlaylistByLower[plPath.precomposedStringWithCanonicalMapping.lowercased()] = plPath
                }
                var keptPlaylists = newlyWrittenPlaylists
                for stalePL in previousPlaylists {
                    let staleLower = stalePL.precomposedStringWithCanonicalMapping.lowercased()
                    if let matchingNew = newPlaylistByLower[staleLower] {
                        if !Self.hasExactSamePathBytes(stalePL, matchingNew),
                           Self.isSafeRelativePath(stalePL, inside: destinationURL),
                           Self.isSafeRelativePath(matchingNew, inside: destinationURL) {
                            let staleURL = destinationURL.appendingPathComponent(stalePL)
                            let newURL = destinationURL.appendingPathComponent(matchingNew)
                            if Self.isDifferentFileOnDisk(staleURL, newURL) {
                                try? fm.removeItem(at: staleURL)
                                companions.removeCompanion(of: staleURL)
                            }
                        }
                        continue
                    }
                    // Playlists that were not reached any more are not stale.
                    if stoppedEarly || failedPlaylistLowerPaths.contains(staleLower) {
                        keptPlaylists.append(stalePL)
                        continue
                    }
                    // #85: Never delete a playlist file that another profile sharing this drive still owns.
                    if otherPlaylistLowerPaths.contains(staleLower) {
                        continue
                    }
                    guard Self.isSafeRelativePath(stalePL, inside: destinationURL) else {
                        continue
                    }
                    let staleURL = destinationURL.appendingPathComponent(stalePL)
                    if fm.fileExists(atPath: staleURL.path) {
                        try? fm.removeItem(at: staleURL)
                        if fm.fileExists(atPath: staleURL.path) { keptPlaylists.append(stalePL) }
                        companions.removeCompanion(of: staleURL)
                    }
                }
                writtenPlaylistPaths = keptPlaylists
            }

            if Task.isCancelled {
                warnings.append(String(localized: "Sync cancelled. Files already synced stay on the device and are skipped next time."))
            }
            return PortableSyncReport(
                copiedCount: copied,
                transcodedCount: transcoded,
                skippedCount: skipped,
                removedCount: removed,
                playlistsWritten: writtenPlaylistPaths.count,
                bytesWritten: bytesWritten,
                warnings: warnings,
                failedCount: failedCount,
                wasCancelled: Task.isCancelled,
                completedAt: Date()
            )
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    /// The way from a playlist's folder to a song, both given from the top of the drive.
    static func path(to song: String, fromFolder folder: String) -> String {
        let folders = folder.split(separator: "/")
        let steps = song.split(separator: "/")
        let shared = zip(folders, steps.dropLast()).prefix { $0 == $1 }.count
        let path = (Array(repeating: "..", count: folders.count - shared) + steps.dropFirst(shared).map(String.init)).joined(separator: "/")
        // A line that starts with "#" is a comment, so players would leave out the songs of a folder such as "#1 Hits".
        // Asked by its byte: in "#️⃣ Hits" the sign is part of an emoji, which players do not know.
        return path.utf8.first == UInt8(ascii: "#") ? "./" + path : path
    }

    /// Returns `true` only when both paths have identical UTF-8 bytes (distinguishing case and NFC/NFD normalization).
    private static func hasExactSamePathBytes(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.elementsEqual(rhs.utf8)
    }

    /// Returns `true` when both URLs resolve to the same existing file entry on disk (same device and inode).
    /// On case-insensitive volumes (FAT32, exFAT, default APFS), paths differing only in case share one inode and return `true`.
    static func isSameFileOnDisk(_ lhs: URL, _ rhs: URL) -> Bool {
        var lhsStat = stat()
        var rhsStat = stat()
        guard lstat(lhs.path, &lhsStat) == 0, lstat(rhs.path, &rhsStat) == 0 else {
            return false
        }
        if lhsStat.st_dev == rhsStat.st_dev && lhsStat.st_ino == rhsStat.st_ino { return true }
        // Some network folders give each spelling of a name a number of its own. When the folder lists only one of the two
        // spellings although both open, they are one file.
        func spelling(_ url: URL) -> String { url.standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased() }
        return spelling(lhs) == spelling(rhs)
            && (try? FileManager.default.contentsOfDirectory(atPath: lhs.deletingLastPathComponent().path)) != nil
            && !isDifferentFileOnDisk(lhs, rhs)
    }

    /// Whether `path` and `other` differ only in their spelling and are two files, as on a drive that tells capitals apart.
    private static func isAnotherSpelling(_ path: String, of other: String, in destinationURL: URL) -> Bool {
        !hasExactSamePathBytes(path, other)
            && isDifferentFileOnDisk(destinationURL.appendingPathComponent(path), destinationURL.appendingPathComponent(other))
    }

    /// Returns `true` only when both URLs resolve to existing, distinct file entries on disk:
    /// different `(st_dev, st_ino)` AND the directory listing confirms both diverging names exist.
    /// On case-insensitive volumes (FAT32, exFAT, default APFS), paths differing only in case share one inode and return `false`.
    /// On network/FUSE mounts (such as sshfs/macFUSE) that synthesize distinct inodes for case variants of one file,
    /// the directory listing contains only one spelling, so this returns `false` rather than deleting the file.
    static func isDifferentFileOnDisk(_ lhs: URL, _ rhs: URL) -> Bool {
        isDifferentFileOnDisk(
            lhs,
            rhs,
            fileIdentity: { url in
                var st = stat()
                guard lstat(url.path, &st) == 0 else { return nil }
                return (st.st_dev, st.st_ino)
            },
            listDirectory: { path in
                try? FileManager.default.contentsOfDirectory(atPath: path)
            }
        )
    }

    static func isDifferentFileOnDisk(
        _ lhs: URL,
        _ rhs: URL,
        fileIdentity: (URL) -> (dev_t, ino_t)?,
        listDirectory: (String) -> [String]?
    ) -> Bool {
        guard let lhsID = fileIdentity(lhs), let rhsID = fileIdentity(rhs) else {
            return false
        }
        guard lhsID.0 != rhsID.0 || lhsID.1 != rhsID.1 else {
            return false
        }

        var lhsComps = lhs.standardizedFileURL.pathComponents
        var rhsComps = rhs.standardizedFileURL.pathComponents
        while lhsComps.count > 1 && lhsComps.last == "/" { lhsComps.removeLast() }
        while rhsComps.count > 1 && rhsComps.last == "/" { rhsComps.removeLast() }

        let minCount = min(lhsComps.count, rhsComps.count)
        var divergeIndex = 0
        while divergeIndex < minCount && hasExactSamePathBytes(lhsComps[divergeIndex], rhsComps[divergeIndex]) {
            divergeIndex += 1
        }
        guard divergeIndex > 0, divergeIndex < minCount else {
            return false
        }

        func pathFromComponents(_ comps: ArraySlice<String>) -> String {
            guard let first = comps.first else { return "" }
            if first == "/" {
                return comps.count == 1 ? "/" : "/" + comps.dropFirst().joined(separator: "/")
            }
            return comps.joined(separator: "/")
        }

        let sharedParentPath = pathFromComponents(lhsComps[0..<divergeIndex])
        guard let sharedEntries = listDirectory(sharedParentPath) else {
            return false
        }

        let lhsBranch = lhsComps[divergeIndex]
        let rhsBranch = rhsComps[divergeIndex]
        let lhsBranchNFC = lhsBranch.precomposedStringWithCanonicalMapping
        let rhsBranchNFC = rhsBranch.precomposedStringWithCanonicalMapping
        let bothDivergingEntriesExist: Bool
        if hasExactSamePathBytes(lhsBranchNFC, rhsBranchNFC) {
            bothDivergingEntriesExist =
                sharedEntries.contains { hasExactSamePathBytes($0, lhsBranch) }
                && sharedEntries.contains { hasExactSamePathBytes($0, rhsBranch) }
        } else {
            bothDivergingEntriesExist =
                sharedEntries.contains { hasExactSamePathBytes($0.precomposedStringWithCanonicalMapping, lhsBranchNFC) }
                && sharedEntries.contains { hasExactSamePathBytes($0.precomposedStringWithCanonicalMapping, rhsBranchNFC) }
        }
        guard bothDivergingEntriesExist else {
            return false
        }

        func verifyRemainingComponents(_ comps: [String], from startIndex: Int) -> Bool {
            for idx in startIndex..<comps.count {
                let dirPath = pathFromComponents(comps[0..<idx])
                guard let entries = listDirectory(dirPath) else {
                    return false
                }
                let targetNFC = comps[idx].precomposedStringWithCanonicalMapping
                guard entries.contains(where: { hasExactSamePathBytes($0.precomposedStringWithCanonicalMapping, targetNFC) }) else {
                    return false
                }
            }
            return true
        }

        if divergeIndex + 1 < lhsComps.count {
            guard verifyRemainingComponents(lhsComps, from: divergeIndex + 1) else { return false }
        }
        if divergeIndex + 1 < rhsComps.count {
            guard verifyRemainingComponents(rhsComps, from: divergeIndex + 1) else { return false }
        }
        return true
    }

    /// The tags of a converted copy. CUE tracks take them from the library. For whole files the library and the file
    /// complete each other, and where they differ the newer one counts.
    internal static func trackForTranscodeTags(from track: Track, sourceURL: URL) -> Track {
        guard track.cueSheetPath == nil, track.cueTrackNumber == nil else {
            return track
        }
        guard let (onDisk, _) = try? MetadataIO.readTrack(at: sourceURL) else {
            return track
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: sourceURL.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value
        let isAsScanned = size == track.fileSize
            && (attributes?[.modificationDate] as? Date).map { abs($0.timeIntervalSince(track.dateModified)) < 1.5 } ?? false
        return mergeTranscodeTags(library: track, file: onDisk, fileIsAsScanned: isAsScanned)
    }

    /// With `fileIsAsScanned` the library has seen this version of the file. A difference is then something only the library
    /// has, such as a value found while files are not changed. The same goes for edits from version 1.0, which have no names.
    internal static func mergeTranscodeTags(library track: Track, file onDisk: Track, fileIsAsScanned: Bool = false) -> Track {
        var merged = taking(tagsOf: onDisk, over: track)
        if fileIsAsScanned || track.hasLegacyMetadataGuard {
            merged = taking(tagsOf: track, over: merged)
        }
        // Loudness is measured by SonoKeep and has no mark of an edit, and lyrics in the row were just read from the library.
        merged.replayGainTrackDb = track.replayGainTrackDb ?? onDisk.replayGainTrackDb
        merged.replayGainTrackPeak = track.replayGainTrackPeak ?? onDisk.replayGainTrackPeak
        merged.replayGainAlbumDb = track.replayGainAlbumDb ?? onDisk.replayGainAlbumDb
        merged.replayGainAlbumPeak = track.replayGainAlbumPeak ?? onDisk.replayGainAlbumPeak

        if let words = track.lyricsPlain, !words.isEmpty { merged.lyricsPlain = words }
        if let words = track.lyricsSyncedLRC, !words.isEmpty { merged.lyricsSyncedLRC = words }
        if merged.lyricsPlain?.isEmpty == false || merged.lyricsSyncedLRC?.isEmpty == false { merged.hasLyricsFlag = true }

        let fileLyricsPlain = merged.lyricsPlain
        let fileLyricsSynced = merged.lyricsSyncedLRC
        merged.copyUserEdits(from: track)
        if track.hasLyricsFlag == true, track.lyricsPlain == nil, track.lyricsSyncedLRC == nil {
            merged.lyricsPlain = fileLyricsPlain
            merged.lyricsSyncedLRC = fileLyricsSynced
        }
        return merged
    }

    /// `base` with every tag that `onDisk` has.
    private static func taking(tagsOf onDisk: Track, over base: Track) -> Track {
        var merged = base
        if !onDisk.title.isEmpty { merged.title = onDisk.title }
        if !onDisk.artists.isEmpty { merged.artists = onDisk.artists }
        if !onDisk.album.isEmpty { merged.album = onDisk.album }
        if !onDisk.albumArtists.isEmpty { merged.albumArtists = onDisk.albumArtists }
        if !onDisk.genres.isEmpty { merged.genres = onDisk.genres }
        if let v = onDisk.trackNumber { merged.trackNumber = v }
        if let v = onDisk.trackTotal { merged.trackTotal = v }
        if let v = onDisk.discNumber { merged.discNumber = v }
        if let v = onDisk.discTotal { merged.discTotal = v }
        if let v = onDisk.releaseDate, !v.isEmpty { merged.releaseDate = v }
        if let v = onDisk.year {
            merged.year = v
            if (onDisk.releaseDate?.isEmpty ?? true),
               let existingRD = merged.releaseDate, !existingRD.hasPrefix("\(v)") {
                merged.releaseDate = nil
            }
        }
        if let v = onDisk.originalYear { merged.originalYear = v }
        if let v = onDisk.comment, !v.isEmpty { merged.comment = v }
        if let v = onDisk.grouping, !v.isEmpty { merged.grouping = v }
        if let v = onDisk.copyright, !v.isEmpty { merged.copyright = v }
        if let v = onDisk.isrc, !v.isEmpty { merged.isrc = v }
        if let v = onDisk.barcode, !v.isEmpty { merged.barcode = v }
        if let v = onDisk.catalogNumber, !v.isEmpty { merged.catalogNumber = v }
        if let v = onDisk.recordLabel, !v.isEmpty { merged.recordLabel = v }
        if let v = onDisk.bpm, v > 0 { merged.bpm = v }
        if let v = onDisk.musicalKey, !v.isEmpty { merged.musicalKey = v }
        if onDisk.isCompilation { merged.isCompilation = true }
        if onDisk.isGapless { merged.isGapless = true }
        if let v = onDisk.sortTitle, !v.isEmpty { merged.sortTitle = v }
        if let v = onDisk.sortArtist, !v.isEmpty { merged.sortArtist = v }
        if let v = onDisk.sortAlbum, !v.isEmpty { merged.sortAlbum = v }
        if let v = onDisk.sortAlbumArtist, !v.isEmpty { merged.sortAlbumArtist = v }
        if let v = onDisk.sortComposer, !v.isEmpty { merged.sortComposer = v }
        if !onDisk.composers.isEmpty { merged.composers = onDisk.composers }
        if let v = onDisk.work, !v.isEmpty { merged.work = v }
        if let v = onDisk.movement, !v.isEmpty { merged.movement = v }
        if let v = onDisk.movementNumber { merged.movementNumber = v }
        if let v = onDisk.movementTotal { merged.movementTotal = v }
        if !onDisk.conductors.isEmpty { merged.conductors = onDisk.conductors }
        if !onDisk.performers.isEmpty { merged.performers = onDisk.performers }
        if let v = onDisk.orchestra, !v.isEmpty { merged.orchestra = v }
        if !onDisk.moods.isEmpty { merged.moods = onDisk.moods }
        if !onDisk.styles.isEmpty { merged.styles = onDisk.styles }
        if !onDisk.customFields.isEmpty {
            for (k, v) in onDisk.customFields where !v.isEmpty {
                merged.customFields[k] = v
            }
        }
        if let v = onDisk.musicBrainzTrackID, !v.isEmpty { merged.musicBrainzTrackID = v }
        if let v = onDisk.musicBrainzRecordingID, !v.isEmpty { merged.musicBrainzRecordingID = v }
        if let v = onDisk.musicBrainzReleaseID, !v.isEmpty { merged.musicBrainzReleaseID = v }
        if let v = onDisk.musicBrainzArtistID, !v.isEmpty { merged.musicBrainzArtistID = v }
        if let v = onDisk.discogsReleaseID, !v.isEmpty { merged.discogsReleaseID = v }
        if let v = onDisk.lyricsPlain, !v.isEmpty { merged.lyricsPlain = v }
        if let v = onDisk.lyricsSyncedLRC, !v.isEmpty { merged.lyricsSyncedLRC = v }
        if onDisk.hasLyricsFlag == true { merged.hasLyricsFlag = true }
        return merged
    }

    // MARK: - Sandbox-Native CoreAudio & In-Process Codec Transcoding (AAC / ALAC + MP4 Tags & Artwork)

    private static func transcodeSandboxNative(
        from sourceURL: URL,
        to destinationURL: URL,
        rule: PortableTranscodeRule,
        track: Track,
        artworkPolicy: PortableArtworkPolicy,
        cover: Data?
    ) throws {
        if case .keepOriginal = rule {
            try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
            return
        }

        // P1-20: Use SonoKeep's built-in NativeSandboxAudioReader for Ogg Vorbis, Opus, WavPack, APE, and WMA
        // (formats ExtAudioFile cannot open directly), and ExtAudioFile for CoreAudio-native formats.
        let useSandboxReader = NativeSandboxAudioReader.supports(track.format)
        var sandboxReader: NativeSandboxAudioReader?
        var inputSong: CoreAudioSongFile?
        var sourceSampleRate: Double = Double(max(44_100, track.sampleRate))
        var fileChannels = max(1, track.channels)
        var sourceBitDepth: Int = max(16, track.bitDepth)

        if useSandboxReader {
            let reader = try NativeSandboxAudioReader(url: sourceURL, format: track.format)
            sandboxReader = reader
            sourceSampleRate = max(8_000.0, reader.format.sampleRate)
            fileChannels = max(1, reader.format.channels)
            sourceBitDepth = max(16, reader.format.bitDepth)
        } else {
            let opened = CoreAudioSongFile.open(sourceURL)
            var status = opened.status
            inputSong = opened.song
            if inputSong == nil {
                if let reader = try? NativeSandboxAudioReader(url: sourceURL) {
                    sandboxReader = reader
                    sourceSampleRate = max(8_000.0, reader.format.sampleRate)
                    fileChannels = max(1, reader.format.channels)
                    sourceBitDepth = max(16, reader.format.bitDepth)
                } else {
                    throw NSError(domain: "PortableFolderSyncEngine", code: Int(status), userInfo: [
                        NSLocalizedDescriptionKey: String(localized: "Cannot open input audio (\(String(status)))")
                    ])
                }
            } else if let inRef = inputSong?.ext {
                var srcDesc = AudioStreamBasicDescription()
                var descSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
                status = ExtAudioFileGetProperty(inRef, kExtAudioFileProperty_FileDataFormat, &descSize, &srcDesc)
                if status == noErr {
                    sourceSampleRate = max(8_000.0, srcDesc.mSampleRate)
                    fileChannels = max(1, Int(srcDesc.mChannelsPerFrame))
                    if srcDesc.mBitsPerChannel >= 24 {
                        sourceBitDepth = 24
                    }
                }
            }
        }
        defer {
            inputSong?.close()
        }
        // Players and car stereos expect stereo, so surround files are mixed down.
        let sourceChannels = UInt32(min(2, fileChannels))
        let isSurround = fileChannels > 2

        let cueSection = Self.cueSection(of: track)
        let cueStartFrame = Int64(clamped: ((cueSection?.start ?? 0) * sourceSampleRate).rounded())

        let targetSampleRate: Double
        var outDesc = AudioStreamBasicDescription()
        var useFloat32Client = false
        var use24BitALAC = false

        switch rule {
        case .transcodeLosslessToAAC:
            targetSampleRate = min(48_000.0, max(44_100.0, sourceSampleRate))
            outDesc.mSampleRate = targetSampleRate
            outDesc.mFormatID = kAudioFormatMPEG4AAC
            outDesc.mChannelsPerFrame = sourceChannels
            useFloat32Client = true
        case .transcodeHiResToALAC16_44:
            targetSampleRate = 44_100.0
            outDesc.mSampleRate = targetSampleRate
            outDesc.mFormatID = kAudioFormatAppleLossless
            outDesc.mFormatFlags = kAppleLosslessFormatFlag_16BitSourceData
            outDesc.mChannelsPerFrame = sourceChannels
        case .transcodeIncompatibleToALAC:
            targetSampleRate = max(44_100.0, sourceSampleRate)
            outDesc.mSampleRate = targetSampleRate
            outDesc.mFormatID = kAudioFormatAppleLossless
            use24BitALAC = sourceBitDepth > 16
            outDesc.mFormatFlags = use24BitALAC ? kAppleLosslessFormatFlag_24BitSourceData : kAppleLosslessFormatFlag_16BitSourceData
            outDesc.mChannelsPerFrame = sourceChannels
        case .keepOriginal:
            return
        }

        do {
            var outputFile: ExtAudioFileRef?
            var status = ExtAudioFileCreateWithURL(
                destinationURL as CFURL,
                kAudioFileM4AType,
                &outDesc,
                nil,
                AudioFileFlags.eraseFile.rawValue,
                &outputFile
            )
            guard status == noErr, let outRef = outputFile else {
                throw NSError(domain: "PortableFolderSyncEngine", code: Int(status), userInfo: [
                    NSLocalizedDescriptionKey: String(localized: "Cannot create M4A output (\(String(status)))")
                ])
            }
            var outputDisposed = false
            defer {
                if !outputDisposed {
                    ExtAudioFileDispose(outRef)
                }
            }

            // Samples that are only copied stay exactly the same. Everything else rounded to 16 bits gets dither.
            let writes16Bit = outDesc.mFormatID == kAudioFormatAppleLossless && !use24BitALAC
            let isExactCopy = targetSampleRate == sourceSampleRate && sourceBitDepth <= 16
                && track.format.isLossless && !isSurround

            let clientSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)

            if let reader = sandboxReader {
                var floatDesc = AudioStreamBasicDescription(
                    mSampleRate: sourceSampleRate,
                    mFormatID: kAudioFormatLinearPCM,
                    mFormatFlags: kLinearPCMFormatFlagIsFloat | kLinearPCMFormatFlagIsPacked,
                    mBytesPerPacket: 4 * sourceChannels,
                    mFramesPerPacket: 1,
                    mBytesPerFrame: 4 * sourceChannels,
                    mChannelsPerFrame: sourceChannels,
                    mBitsPerChannel: 32,
                    mReserved: 0
                )
                status = ExtAudioFileSetProperty(outRef, kExtAudioFileProperty_ClientDataFormat, clientSize, &floatDesc)
                guard status == noErr else {
                    throw NSError(domain: "PortableFolderSyncEngine", code: Int(status), userInfo: [
                        NSLocalizedDescriptionKey: String(localized: "Cannot set Float32 output client format (\(String(status)))")
                    ])
                }

                ConversionQuality.useBest(for: outRef, dither: writes16Bit && !isExactCopy)
                if case .transcodeLosslessToAAC(let kbps) = rule { ConversionQuality.setAACBitrate(kbps, for: outRef) }

                let framesPerChunk = 4096
                var pcmBuffer = [Float](repeating: 0, count: framesPerChunk * fileChannels)
                if cueStartFrame > 0 { try reader.seek(toFrame: cueStartFrame) }
                var framesLeft = Self.cueFrameCount(cueSection, sampleRate: sourceSampleRate)
                while framesLeft > 0 {
                    if Task.isCancelled { throw CancellationError() }
                    let framesWanted = Int(min(Int64(framesPerChunk), framesLeft))
                    let readFrames = try pcmBuffer.withUnsafeMutableBufferPointer { ptr in
                        try reader.readFrames(into: ptr.baseAddress!, maxFrames: framesWanted)
                    }
                    if readFrames == 0 { break }
                    framesLeft -= Int64(readFrames)
                    if isSurround { StereoFoldDown.fold(&pcmBuffer, channels: fileChannels, frames: readFrames) }
                    let byteCount = UInt32(readFrames * Int(floatDesc.mBytesPerFrame))
                    status = pcmBuffer.withUnsafeMutableBytes { raw in
                        var abl = AudioBufferList(
                            mNumberBuffers: 1,
                            mBuffers: AudioBuffer(
                                mNumberChannels: sourceChannels,
                                mDataByteSize: byteCount,
                                mData: raw.baseAddress
                            )
                        )
                        return ExtAudioFileWrite(outRef, UInt32(readFrames), &abl)
                    }
                    guard status == noErr else {
                        throw NSError(domain: "PortableFolderSyncEngine", code: Int(status), userInfo: [
                            NSLocalizedDescriptionKey: String(localized: "Audio write failed (\(String(status)))")
                        ])
                    }
                }
            } else if let inputSong {
                let inRef = inputSong.ext
                var clientDesc: AudioStreamBasicDescription
                if useFloat32Client || use24BitALAC || isSurround {
                    clientDesc = AudioStreamBasicDescription(
                        mSampleRate: targetSampleRate,
                        mFormatID: kAudioFormatLinearPCM,
                        mFormatFlags: kLinearPCMFormatFlagIsFloat | kLinearPCMFormatFlagIsPacked,
                        mBytesPerPacket: 4 * sourceChannels,
                        mFramesPerPacket: 1,
                        mBytesPerFrame: 4 * sourceChannels,
                        mChannelsPerFrame: sourceChannels,
                        mBitsPerChannel: 32,
                        mReserved: 0
                    )
                } else {
                    clientDesc = AudioStreamBasicDescription(
                        mSampleRate: targetSampleRate,
                        mFormatID: kAudioFormatLinearPCM,
                        mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                        mBytesPerPacket: 2 * sourceChannels,
                        mFramesPerPacket: 1,
                        mBytesPerFrame: 2 * sourceChannels,
                        mChannelsPerFrame: sourceChannels,
                        mBitsPerChannel: 16,
                        mReserved: 0
                    )
                }

                var readDesc = clientDesc
                if isSurround {
                    readDesc.mChannelsPerFrame = UInt32(fileChannels)
                    readDesc.mBytesPerFrame = UInt32(4 * fileChannels)
                    readDesc.mBytesPerPacket = readDesc.mBytesPerFrame
                }
                let channelOrder = SurroundChannelOrder.toStandard(for: inRef, channels: fileChannels)
                status = ExtAudioFileSetProperty(inRef, kExtAudioFileProperty_ClientDataFormat, clientSize, &readDesc)
                guard status == noErr else {
                    throw NSError(domain: "PortableFolderSyncEngine", code: Int(status), userInfo: [
                        NSLocalizedDescriptionKey: String(localized: "Cannot set input client PCM format (\(String(status)))")
                    ])
                }
                status = ExtAudioFileSetProperty(outRef, kExtAudioFileProperty_ClientDataFormat, clientSize, &clientDesc)
                guard status == noErr else {
                    throw NSError(domain: "PortableFolderSyncEngine", code: Int(status), userInfo: [
                        NSLocalizedDescriptionKey: String(localized: "Cannot set output client PCM format (\(String(status)))")
                    ])
                }

                let readsRounded = clientDesc.mBitsPerChannel == 16
                ConversionQuality.useBest(for: inRef, dither: readsRounded && !isExactCopy)
                if !readsRounded { ConversionQuality.useBest(for: outRef, dither: writes16Bit) }
                if case .transcodeLosslessToAAC(let kbps) = rule { ConversionQuality.setAACBitrate(kbps, for: outRef) }

                if cueStartFrame > 0 {
                    status = inputSong.seek(toFrame: cueStartFrame)
                    guard status == noErr else {
                        throw NSError(domain: "PortableFolderSyncEngine", code: Int(status), userInfo: [
                            NSLocalizedDescriptionKey: String(localized: "Cannot find the start of this track in the album file (\(String(status)))")
                        ])
                    }
                }
                var framesLeft = Self.cueFrameCount(cueSection, sampleRate: targetSampleRate)

                let framesPerChunk: UInt32 = 8192
                let byteCount = Int(framesPerChunk * readDesc.mBytesPerFrame)
                let rawBuffer = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 16)
                defer { rawBuffer.deallocate() }
                var surround = [Float](repeating: 0, count: isSurround ? Int(framesPerChunk) * fileChannels : 0)

                while framesLeft > 0 {
                    if Task.isCancelled { throw CancellationError() }
                    var frameCount = UInt32(min(Int64(framesPerChunk), framesLeft))
                    var bufferList = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(
                            mNumberChannels: readDesc.mChannelsPerFrame,
                            mDataByteSize: UInt32(byteCount),
                            mData: rawBuffer
                        )
                    )
                    status = ExtAudioFileRead(inRef, &frameCount, &bufferList)
                    guard status == noErr else {
                        throw NSError(domain: "PortableFolderSyncEngine", code: Int(status), userInfo: [
                            NSLocalizedDescriptionKey: String(localized: "Audio read failed (\(String(status)))")
                        ])
                    }
                    if frameCount == 0 { break }
                    framesLeft -= Int64(frameCount)
                    if isSurround {
                        let frames = Int(frameCount)
                        let samples = rawBuffer.assumingMemoryBound(to: Float.self)
                        if let channelOrder { SurroundChannelOrder.apply(channelOrder, to: samples, frames: frames) }
                        surround.withUnsafeMutableBufferPointer {
                            $0.baseAddress!.update(from: samples, count: frames * fileChannels)
                        }
                        StereoFoldDown.fold(&surround, channels: fileChannels, frames: frames)
                        surround.withUnsafeBufferPointer { samples.update(from: $0.baseAddress!, count: frames * 2) }
                    }
                    bufferList.mBuffers.mNumberChannels = sourceChannels
                    bufferList.mBuffers.mDataByteSize = frameCount * clientDesc.mBytesPerFrame
                    status = ExtAudioFileWrite(outRef, frameCount, &bufferList)
                    guard status == noErr else {
                        throw NSError(domain: "PortableFolderSyncEngine", code: Int(status), userInfo: [
                            NSLocalizedDescriptionKey: String(localized: "Audio write failed (\(String(status)))")
                        ])
                    }
                }
            }
            outputDisposed = true
            let disposeStatus = ExtAudioFileDispose(outRef)
            guard disposeStatus == noErr else {
                throw NSError(domain: "PortableFolderSyncEngine", code: Int(disposeStatus), userInfo: [
                    NSLocalizedDescriptionKey: String(localized: "Audio write failed (\(String(disposeStatus)))")
                ])
            }
        }

        // P0-D: Write MP4 metadata tags + optional baseline JPEG cover artwork to the finalized M4A file
        // so Rockbox, DAPs, and car head units index artist/album/title/track/cover properly.
        // Never swallow errors here: on a nearly full drive, writing the tagged copy fails and must abort
        // the song rather than replacing the existing drive copy with an untagged file.
        let rawM4A = try Data(contentsOf: destinationURL)
        var artworks: [EmbeddedArtwork] = []
        if artworkPolicy.embedBaselineJPEG,
           let jpegData = Self.loadBaselineJPEGArtwork(from: sourceURL, maxDimensionPx: artworkPolicy.maxDimensionPx, own: cover) {
            artworks = [EmbeddedArtwork(kind: .frontCover, mimeType: "image/jpeg", description: "Cover", data: jpegData)]
        }
        var tags = track
        tags.moveReleaseDateToEditedYear()
        let quieterDb = SurroundMixLevel.quieterDb(channels: fileChannels)
        tags.replayGainTrackDb = tags.replayGainTrackDb.map { $0 + quieterDb }
        tags.replayGainAlbumDb = tags.replayGainAlbumDb.map { $0 + quieterDb }
        let taggedM4A = try MP4TagCodec.writeMP4(originalData: rawM4A, track: tags, artworks: artworks)
        // Not `.atomic`: this is the unfinished file already. Another one beside it would need the space twice and would stay on
        // the drive when it is pulled out.
        try taggedM4A.write(to: destinationURL)
    }

    /// Frames to export for a CUE track; everything up to the end of the file when there is no end time.
    private static func cueFrameCount(_ section: (start: Double, end: Double?)?, sampleRate: Double) -> Int64 {
        guard let section, let end = section.end else { return .max }
        return Int64(clamped: ((end - section.start) * sampleRate).rounded())
    }

    /// `own` is a cover that only the library has. It comes before those in and beside the file.
    private static func loadBaselineJPEGArtwork(from sourceTrackURL: URL, maxDimensionPx: Int, own: Data?) -> Data? {
        var sourceImageData = own
        if sourceImageData == nil, let embedded = try? MetadataIO.extractArtworks(from: sourceTrackURL),
           let first = embedded.first(where: { !$0.data.isEmpty }) {
            sourceImageData = first.data
        }
        if sourceImageData == nil {
            let dir = sourceTrackURL.deletingLastPathComponent()
            let candidates = ["cover.jpg", "folder.jpg", "front.jpg", "cover.png", "folder.png"]
            for name in candidates {
                let p = dir.appendingPathComponent(name)
                if let data = try? Data(contentsOf: p), !data.isEmpty {
                    sourceImageData = data
                    break
                }
            }
        }
        guard let data = sourceImageData,
              let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let cgImage: CGImage?
        if maxDimensionPx > 0 {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: max(200, maxDimensionPx),
                kCGImageSourceCreateThumbnailWithTransform: true
            ]
            cgImage = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        } else {
            cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil)
        }
        guard let img = cgImage else { return nil }
        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.86,
            kCGImagePropertyJFIFIsProgressive: false
        ]
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return outData as Data
    }

    private static func writeFolderCover(_ jpeg: Data, to destinationCoverURL: URL) -> Bool {
        let fm = FileManager.default
        // One of the names that the next sync clears away when the drive was pulled out in between.
        let tmpURL = destinationCoverURL.deletingLastPathComponent().appendingPathComponent(".sksync.tmp.\(UUID().uuidString).jpg")
        defer { try? fm.removeItem(at: tmpURL) }
        do {
            try jpeg.write(to: tmpURL)
            if fm.fileExists(atPath: destinationCoverURL.path) {
                _ = try fm.replaceItemAt(destinationCoverURL, withItemAt: tmpURL)
            } else {
                try fm.moveItem(at: tmpURL, to: destinationCoverURL)
            }
            return true
        } catch {
            return false
        }
    }
}
#endif
