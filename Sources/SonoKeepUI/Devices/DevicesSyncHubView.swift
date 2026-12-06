import AppKit
import Foundation
import SwiftUI
import SonoKeepCore
import SonoKeepIntegrations

// MARK: - Device & Sync Hub Models

/// Supported external device sync targets in SonoKeep v2.
public enum SyncDeviceKind: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
    case portableFolder
    case iphoneCompanion
    case ipodClassic
    case brimdropAndroid

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .portableFolder: return "Portable & Folder Sync"
        case .iphoneCompanion: return "iPhone (Coming Soon)"
        case .ipodClassic: return "Rockbox / Portable"
        case .brimdropAndroid: return "Android (Coming Soon)"
        }
    }

    public var shortKindLabel: String {
        switch self {
        case .portableFolder: return "Portable"
        case .iphoneCompanion: return "Coming Soon"
        case .ipodClassic: return "Rockbox"
        case .brimdropAndroid: return "Coming Soon"
        }
    }

    public var systemImage: String {
        switch self {
        case .portableFolder: return "externaldrive"
        case .iphoneCompanion: return "iphone"
        case .ipodClassic: return "ipodclassic"
        case .brimdropAndroid: return "smartphone"
        }
    }

    public var isComingSoon: Bool {
        self == .iphoneCompanion || self == .brimdropAndroid
    }
}

/// Descriptor for a paired or detected sync device shown in the Devices sidebar section and hub.
public struct PairedDeviceDescriptor: Identifiable, Hashable, Sendable, Codable {
    public let id: UUID
    public var name: String
    public var kind: SyncDeviceKind
    public var mountURL: URL?
    public var isConnected: Bool
    /// P0-B: App-scoped security bookmark for sandbox-safe relaunch access to portable sync folders/volumes.
    public var bookmarkData: Data?
    /// P1-19: Persisted per-device Portable & Folder Sync settings (transcoding rule, FAT32, cover art, playlists, pruning).
    public var portableProfile: PortableSyncProfile?

    public init(
        id: UUID = UUID(),
        name: String,
        kind: SyncDeviceKind,
        mountURL: URL? = nil,
        isConnected: Bool = false,
        bookmarkData: Data? = nil,
        portableProfile: PortableSyncProfile? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.mountURL = mountURL
        self.isConnected = isConnected
        self.bookmarkData = bookmarkData
        self.portableProfile = portableProfile
    }

    public func resolveAccessibleURL() -> (url: URL, needsStopAccess: Bool)? {
        if let bm = bookmarkData {
            var stale = false
            if let resolved = try? URL(
                resolvingBookmarkData: bm,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) {
                let started = resolved.startAccessingSecurityScopedResource()
                return (resolved, started)
            }
        }
        if let mountURL {
            return (mountURL, false)
        }
        return nil
    }
}

// MARK: - iPod Capacity & Transcode Logic

/// Proportions for the segmented iPod Classic capacity bar (Music / Other / Free).
public struct IPodCapacityBreakdown: Sendable, Hashable {
    public let totalBytes: Int64
    public let musicBytes: Int64
    public let otherBytes: Int64
    public let freeBytes: Int64

    public let musicFraction: Double
    public let otherFraction: Double
    public let freeFraction: Double

    public var isEmpty: Bool { totalBytes <= 0 }

    /// Computes clamped Music / Other / Free proportions from total capacity, music usage, and available capacity.
    /// Guarantees fractions sum to `1.0` when `totalBytes > 0`, and all `0.0` (no NaN) when `totalBytes <= 0`.
    public init(totalBytes: Int64, musicBytes: Int64, availableBytes: Int64) {
        let safeTotal = max(0, totalBytes)
        guard safeTotal > 0 else {
            self.totalBytes = 0
            self.musicBytes = 0
            self.otherBytes = 0
            self.freeBytes = 0
            self.musicFraction = 0
            self.otherFraction = 0
            self.freeFraction = 0
            return
        }

        let safeFree = min(safeTotal, max(0, availableBytes))
        let maxUsed = safeTotal - safeFree
        let safeMusic = min(maxUsed, max(0, musicBytes))
        let safeOther = max(0, maxUsed - safeMusic)

        self.totalBytes = safeTotal
        self.musicBytes = safeMusic
        self.otherBytes = safeOther
        self.freeBytes = safeFree

        let totalDouble = Double(safeTotal)
        let mFrac = Double(safeMusic) / totalDouble
        let oFrac = Double(safeOther) / totalDouble
        let fFrac = max(0.0, 1.0 - mFrac - oFrac)

        self.musicFraction = mFrac
        self.otherFraction = oFrac
        self.freeFraction = fFrac
    }

    /// Computes clamped Music / Other / Free proportions from explicit byte counts.
    public init(totalBytes: Int64, musicBytes: Int64, otherBytes: Int64, freeBytes: Int64) {
        let safeTotal = max(0, totalBytes)
        guard safeTotal > 0 else {
            self.totalBytes = 0
            self.musicBytes = 0
            self.otherBytes = 0
            self.freeBytes = 0
            self.musicFraction = 0
            self.otherFraction = 0
            self.freeFraction = 0
            return
        }

        let clampedMusic = max(0, musicBytes)
        let clampedOther = max(0, otherBytes)
        let clampedFree = max(0, freeBytes)
        let sum = clampedMusic + clampedOther + clampedFree

        if sum <= 0 {
            self.totalBytes = safeTotal
            self.musicBytes = 0
            self.otherBytes = 0
            self.freeBytes = safeTotal
            self.musicFraction = 0
            self.otherFraction = 0
            self.freeFraction = 1.0
            return
        }

        let denom = Double(max(safeTotal, sum))
        let mFrac = Double(clampedMusic) / denom
        let oFrac = Double(clampedOther) / denom
        let fFrac = max(0.0, 1.0 - mFrac - oFrac)

        self.totalBytes = safeTotal
        self.musicBytes = clampedMusic
        self.otherBytes = clampedOther
        self.freeBytes = clampedFree
        self.musicFraction = mFrac
        self.otherFraction = oFrac
        self.freeFraction = fFrac
    }

    public var formattedSummary: String {
        guard !isEmpty else { return "Capacity unavailable" }
        let musicText = SyncHubFormatters.bytes(musicBytes)
        let otherText = SyncHubFormatters.bytes(otherBytes)
        let freeText = SyncHubFormatters.bytes(freeBytes)
        return "\(musicText) Music · \(otherText) Other · \(freeText) Free"
    }
}

/// iPod Classic transcode policy shown in the Options section (Opus Spec 9.2).
public enum IPodTranscodePolicy: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case keepALAC
    case aac256WhenFull

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .keepALAC:
            return "Keep ALAC"
        case .aac256WhenFull:
            return "AAC 256 when device is full"
        }
    }

    /// Resolves the target format for unsupported lossless inputs (e.g. FLAC) given estimated size and free capacity.
    public func resolvedTargetFormat(estimatedALACBytes: Int64, availableBytes: Int64) -> AudioFormat {
        switch self {
        case .keepALAC:
            return .alac
        case .aac256WhenFull:
            if availableBytes > 0 && estimatedALACBytes > availableBytes {
                return .aac
            }
            return .alac
        }
    }
}

// MARK: - Companion Sync Status & Options Summary

/// Pure value model for the iPhone Companion page status line and artwork-safe export toggle.
public struct CompanionSyncStatusSummary: Sendable, Hashable {
    public static let artworkSafeExportOptionTitle = "Artwork-safe export (embedded JPEG, 600px baseline)"
    public static let previewBadgeLabel = "PREVIEW"

    public var manifestVersion: Int
    public var trackCount: Int
    public var playlistCount: Int
    public var lastUpdated: Date?
    public var artworkSafeExportEnabled: Bool

    public init(
        manifestVersion: Int = SyncManifest.currentSchemaVersion,
        trackCount: Int = 0,
        playlistCount: Int = 0,
        lastUpdated: Date? = nil,
        artworkSafeExportEnabled: Bool = true
    ) {
        self.manifestVersion = max(1, manifestVersion)
        self.trackCount = max(0, trackCount)
        self.playlistCount = max(0, playlistCount)
        self.lastUpdated = lastUpdated
        self.artworkSafeExportEnabled = artworkSafeExportEnabled
    }

    /// Formats the Opus Spec 9.2 status line: `"Manifest vN · X tracks · Y playlists · last updated"`.
    public func formattedStatusLine(relativeTo now: Date = Date()) -> String {
        let trackText = SyncHubFormatters.groupedCount(trackCount)
        let trackWord = trackCount == 1 ? "track" : "tracks"
        let playlistText = SyncHubFormatters.groupedCount(playlistCount)
        let playlistWord = playlistCount == 1 ? "playlist" : "playlists"
        let updatedText = lastUpdated.map { SyncHubFormatters.relativeTimestamp($0, relativeTo: now) } ?? "not yet exported"
        return "Manifest v\(manifestVersion) · \(trackText) \(trackWord) · \(playlistText) \(playlistWord) · \(updatedText)"
    }

    /// Builds `CompanionSyncExportOptions` reflecting the artwork-safe export toggle and transcode policy.
    public func makeExportOptions(
        libraryDeviceID: String = "mac-sonokeep",
        libraryDeviceName: String = Host.current().localizedName ?? "SonoKeep Mac",
        transcodePolicy: CompanionTranscodePolicy = .original
    ) -> CompanionSyncExportOptions {
        CompanionSyncExportOptions(
            libraryDeviceID: libraryDeviceID,
            libraryDeviceName: libraryDeviceName,
            transcodePolicy: transcodePolicy,
            ensureEmbeddedArtwork: artworkSafeExportEnabled,
            writeAlbumSidecarArtwork: artworkSafeExportEnabled,
            exportM3U8Playlists: true,
            removeDeletedItems: true
        )
    }
}

/// Selectable Companion transcode policy choices in the UI.
public enum CompanionTranscodeChoice: String, CaseIterable, Identifiable, Sendable, Hashable {
    case original
    case hiResToALAC48
    case hiResToAAC256
    case allToAAC256

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .original: return "Original files (no transcoding)"
        case .hiResToALAC48: return "Hi-Res to ALAC 48 kHz"
        case .hiResToAAC256: return "Hi-Res & lossless to AAC 256"
        case .allToAAC256: return "All tracks to AAC 256"
        }
    }

    public var enginePolicy: CompanionTranscodePolicy {
        switch self {
        case .original: return .original
        case .hiResToALAC48: return .hiResToALAC(maxSampleRate: 48_000)
        case .hiResToAAC256: return .hiResToAAC(bitrateKbps: 256)
        case .allToAAC256: return .allToAAC(bitrateKbps: 256)
        }
    }
}

// MARK: - Brimdrop Transfer Record & Context Menu Helper

/// Record of an album transfer initiated via Brimdrop Android handoff.
public struct BrimdropTransferRecord: Identifiable, Codable, Sendable, Hashable {
    public enum Status: String, Codable, Sendable, Hashable {
        case staged
        case handedOff
        case completed
        case failed

        public var displayLabel: String {
            switch self {
            case .staged: return "Staged"
            case .handedOff: return "Handed off"
            case .completed: return "Completed"
            case .failed: return "Failed"
            }
        }

        public var symbolName: String {
            switch self {
            case .staged: return "tray.and.arrow.up"
            case .handedOff: return "arrow.up.forward.circle"
            case .completed: return "checkmark"
            case .failed: return "xmark.circle"
            }
        }
    }

    public let id: UUID
    public let deviceName: String
    public let albumTitle: String
    public let albumArtist: String
    public let trackCount: Int
    public let bytesTransferred: Int64
    public let timestamp: Date
    public let status: Status
    public let stagingDirectoryURL: URL?
    public let detail: String?

    public init(
        id: UUID = UUID(),
        deviceName: String,
        albumTitle: String,
        albumArtist: String,
        trackCount: Int,
        bytesTransferred: Int64,
        timestamp: Date = Date(),
        status: Status,
        stagingDirectoryURL: URL? = nil,
        detail: String? = nil
    ) {
        self.id = id
        self.deviceName = deviceName
        self.albumTitle = albumTitle
        self.albumArtist = albumArtist
        self.trackCount = max(0, trackCount)
        self.bytesTransferred = max(0, bytesTransferred)
        self.timestamp = timestamp
        self.status = status
        self.stagingDirectoryURL = stagingDirectoryURL
        self.detail = detail
    }

    /// Formats status, track count, bytes transferred, and relative timestamp into a single clean line.
    public func formattedSummaryLine(relativeTo now: Date = Date()) -> String {
        let trackWord = trackCount == 1 ? "track" : "tracks"
        let sizeText = SyncHubFormatters.bytes(bytesTransferred)
        let timeText = SyncHubFormatters.relativeTimestamp(timestamp, relativeTo: now)
        return "\(status.displayLabel) · \(trackCount) \(trackWord) · \(sizeText) · \(timeText)"
    }
}

/// Activity row used across the Activity section of all device sync pages.
public struct SyncActivityEntry: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public let deviceKind: SyncDeviceKind
    public let title: String
    public let detail: String
    public let timestamp: Date
    public let isError: Bool

    public init(
        id: UUID = UUID(),
        deviceKind: SyncDeviceKind,
        title: String,
        detail: String,
        timestamp: Date = Date(),
        isError: Bool = false
    ) {
        self.id = id
        self.deviceKind = deviceKind
        self.title = title
        self.detail = detail
        self.timestamp = timestamp
        self.isError = isError
    }
}

/// Pure formatting helpers for Devices / Sync Hub (zero em/en dashes).
public enum SyncHubFormatters {
    public static func bytes(_ count: Int64) -> String {
        let safe = max(0, count)
        if safe == 0 { return "0 B" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        formatter.countStyle = .file
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: safe)
    }

    public static func groupedCount(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.groupingSize = 3
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    public static func relativeTimestamp(_ date: Date, relativeTo now: Date = Date()) -> String {
        let delta = max(0, now.timeIntervalSince(date))
        if delta < 60 {
            return "just now"
        }
        let minutes = Int(delta / 60.0)
        if minutes < 60 {
            return "\(minutes) min ago"
        }
        let hours = Int(delta / 3600.0)
        if hours < 24 {
            return hours == 1 ? "1 hr ago" : "\(hours) hr ago"
        }
        let days = Int(delta / 86_400.0)
        if days < 7 {
            return days == 1 ? "1 day ago" : "\(days) days ago"
        }
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .none
        return df.string(from: date)
    }

    public static func formattedPIN(_ pin: String) -> String {
        let digits = pin.filter(\.isNumber)
        guard digits.count == 6 else { return pin }
        let prefix = digits.prefix(3)
        let suffix = digits.suffix(3)
        return "\(prefix) \(suffix)"
    }
}

/// Reusable context menu helper for album views: `Send Album to ▸ <Device>` (Opus Spec 9.2).
public struct BrimdropSendAlbumMenuView: View {
    public let albumTitle: String
    public let albumArtist: String
    public let tracks: [Track]
    public let devices: [PairedDeviceDescriptor]
    public let fallbackPreference: BrimdropFallbackPreference
    public let onTransferCompleted: ((BrimdropTransferRecord) -> Void)?

    public init(
        albumTitle: String,
        albumArtist: String,
        tracks: [Track],
        devices: [PairedDeviceDescriptor],
        fallbackPreference: BrimdropFallbackPreference = .webAppAndFinder,
        onTransferCompleted: ((BrimdropTransferRecord) -> Void)? = nil
    ) {
        self.albumTitle = albumTitle
        self.albumArtist = albumArtist
        self.tracks = tracks
        self.devices = devices.filter { $0.kind == .brimdropAndroid }
        self.fallbackPreference = fallbackPreference
        self.onTransferCompleted = onTransferCompleted
    }

    public var body: some View {
        if !devices.isEmpty && !tracks.isEmpty {
            Menu("Send Album to") {
                ForEach(devices) { device in
                    Button(device.name) {
                        let record = BrimdropAlbumHandoffHelper.sendAlbum(
                            tracks: tracks,
                            albumTitle: albumTitle,
                            albumArtist: albumArtist,
                            toDeviceName: device.name,
                            fallbackPreference: fallbackPreference
                        )
                        onTransferCompleted?(record)
                    }
                }
            }
        }
    }
}

/// Executes Brimdrop staging + macOS handoff and returns a structured transfer log record.
public enum BrimdropAlbumHandoffHelper {
    @MainActor
    public static func sendAlbum(
        tracks: [Track],
        albumTitle: String? = nil,
        albumArtist: String? = nil,
        toDeviceName deviceName: String,
        service: BrimdropHandoffService = BrimdropHandoffService(),
        fallbackPreference: BrimdropFallbackPreference = .webAppAndFinder
    ) -> BrimdropTransferRecord {
        let resolvedTitle = albumTitle ?? tracks.first?.album ?? "Album"
        let resolvedArtist = albumArtist ?? tracks.first?.albumArtistDisplay ?? "Unknown Artist"

        do {
            let package = try service.stageAlbum(
                tracks: tracks,
                albumTitleOverride: albumTitle,
                albumArtistOverride: albumArtist
            )
            let outcome = service.performHandoff(for: package, fallbackPreference: fallbackPreference)
            let status: BrimdropTransferRecord.Status
            let detail: String
            switch outcome.action {
            case .brimdropApp:
                status = outcome.launched ? .handedOff : .staged
                detail = outcome.launched ? "Sent to Brimdrop app" : "Staged for Brimdrop app"
            case .macOSShareSheet:
                status = .staged
                detail = "Staged for macOS Share Sheet"
            case .finderReveal:
                status = .handedOff
                detail = "Revealed staged folder in Finder"
            case .webAppFallback:
                status = outcome.launched ? .handedOff : .staged
                detail = "Opened Brimdrop web fallback and Finder folder"
            }

            return BrimdropTransferRecord(
                deviceName: deviceName,
                albumTitle: package.albumTitle,
                albumArtist: package.albumArtist,
                trackCount: package.manifest.tracks.count,
                bytesTransferred: package.manifest.totalBytes,
                timestamp: Date(),
                status: status,
                stagingDirectoryURL: package.stagingDirectoryURL,
                detail: detail
            )
        } catch {
            return BrimdropTransferRecord(
                deviceName: deviceName,
                albumTitle: resolvedTitle,
                albumArtist: resolvedArtist,
                trackCount: tracks.count,
                bytesTransferred: 0,
                timestamp: Date(),
                status: .failed,
                stagingDirectoryURL: nil,
                detail: error.localizedDescription
            )
        }
    }
}

// MARK: - Devices / Sync Hub View (Opus Spec 9.2)

/// Unified Devices & Sync Hub driving iPhone Companion (Preview), iPod Classic, and Brimdrop Android handoff.
/// Every device page uses the exact same 4 sections in order: Status, Contents, Options, Activity.
public struct DevicesSyncHubView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let initialSelectedDeviceID: UUID?
    public let externalPairedDevices: [PairedDeviceDescriptor]?
    public let onPairedDevicesChanged: (([PairedDeviceDescriptor]) -> Void)?

    // Paired devices state
    @State private var pairedDevices: [PairedDeviceDescriptor] = []
    @State private var selectedDeviceID: UUID?
    @State private var showAddDeviceSheet: Bool = false

    // Engines (long-lived local instances)
    @State private var companionEngine = CompanionSyncEngine()
    @State private var companionBonjour = CompanionBonjourService()
    @State private var ipodEngine = IPodClassicSyncEngine()
    @State private var brimdropService = BrimdropHandoffService()

    // iPhone Companion state
    @State private var companionStatus = CompanionSyncStatusSummary()
    @State private var companionTranscode: CompanionTranscodeChoice = .original
    @State private var pairingSession = CompanionPairingSession()
    @State private var isBonjourAdvertising: Bool = false
    @State private var discoveredBonjourPeers: [CompanionDiscoveredPeer] = []
    @State private var lastCompanionExportURL: URL?
    @State private var isExportingCompanion: Bool = false

    // Portable & Folder Sync state (DAPs, SD cards, USB drives, Car drives, Rockbox iPods)
    private let portableSyncEngine = PortableFolderSyncEngine()
    @State private var portableKind: PortableDeviceKind = .portablePlayer
    @State private var portableDestinationURL: URL?
    @State private var detectedRemovableVolumes: [RemovableVolumeInfo] = []
    @State private var portableTranscodeRule: PortableTranscodeRule = .keepOriginal
    @State private var portableFAT32Safe: Bool = true
    @State private var portableWriteCoverJPG: Bool = true
    @State private var portablePruneRemoved: Bool = false
    @State private var portableSyncEntireLibrary: Bool = false
    @State private var selectedPortablePlaylistIDs: Set<UUID> = []
    @State private var currentPortablePlan: PortableSyncPlan?
    @State private var isPlanningPortable: Bool = false
    @State private var isSyncingPortable: Bool = false
    @State private var portableProgressText: String?
    @State private var portablePlanTask: Task<Void, Never>?
    @State private var portableSyncTask: Task<Void, Never>?
    @State private var isHydratingDeviceProfile: Bool = false
    @State private var addTargetKind: PortableDeviceKind = .portablePlayer
    @State private var lastManifestSyncDate: Date?
    @State private var targetHasRockboxFolder: Bool = false
    @State private var targetFreeBytes: Int64?
    @State private var targetExistsOnDisk: Bool = false

    // iPod Classic state (retained for internal model compatibility)
    @State private var detectedIPodVolumes: [IPodVolumeInfo] = []
    @State private var selectedIPodPlaylistIDs: Set<UUID> = []
    @State private var ipodTranscodePolicy: IPodTranscodePolicy = .keepALAC
    @State private var ipodPreserveArtwork: Bool = true
    @State private var ipodRemoveUnselected: Bool = true
    @State private var ipodBackupDatabase: Bool = true
    @State private var currentIPodPlan: IPodSyncPlan?
    @State private var isSyncingIPod: Bool = false

    // Brimdrop Android state
    @State private var brimdropAvailability: BrimdropAvailability = BrimdropAvailability(
        isInstalled: false,
        applicationURL: nil,
        supportsURLScheme: false
    )
    @State private var brimdropFallback: BrimdropFallbackPreference = .webAppAndFinder
    @State private var brimdropTransfers: [BrimdropTransferRecord] = []
    @State private var showAlbumChooserSheet: Bool = false

    // Shared activity log
    @State private var activityLog: [SyncActivityEntry] = []

    public init(
        selectedDeviceID: UUID? = nil,
        pairedDevices: [PairedDeviceDescriptor]? = nil,
        onPairedDevicesChanged: (([PairedDeviceDescriptor]) -> Void)? = nil
    ) {
        self.initialSelectedDeviceID = selectedDeviceID
        self.externalPairedDevices = pairedDevices
        self.onPairedDevicesChanged = onPairedDevicesChanged
    }

    private var activeDevices: [PairedDeviceDescriptor] {
        externalPairedDevices ?? pairedDevices
    }

    private var selectedDevice: PairedDeviceDescriptor? {
        if let id = selectedDeviceID, let match = activeDevices.first(where: { $0.id == id }) {
            return match
        }
        return activeDevices.first
    }

    public var body: some View {
        ZStack {
            palette.background.ignoresSafeArea()

            if activeDevices.isEmpty {
                emptyStateView
            } else {
                VStack(spacing: 0) {
                    // P2-10: sidebar already provides per-device rows; no duplicate tab bar here
                    if let device = selectedDevice {
                        ScrollView {
                            VStack(alignment: .leading, spacing: SKTokens.space16) {
                                devicePageHeader(device)
                                switch device.kind {
                                case .portableFolder, .ipodClassic:
                                    portableFolderDevicePage(device)
                                case .iphoneCompanion:
                                    comingSoonDevicePage(
                                        device: device,
                                        platformTitle: "iPhone Companion",
                                        description: "Wireless and USB playlist sync with artwork protection for iPhone is coming soon. Updates will follow based on demand."
                                    )
                                case .brimdropAndroid:
                                    comingSoonDevicePage(
                                        device: device,
                                        platformTitle: "Android Sync",
                                        description: "Direct Android album handoff and companion sync is coming soon. In the meantime, sync any Android SD card or folder with Portable & Folder Sync."
                                    )
                                }
                            }
                            .padding(SKTokens.space24)
                            .frame(maxWidth: 920, alignment: .leading)
                            .frame(maxWidth: .infinity, alignment: .center)
                        }
                    }
                }
            }
        }
        .onAppear {
            if let initial = initialSelectedDeviceID {
                selectedDeviceID = initial
            }
            if let ext = externalPairedDevices {
                pairedDevices = ext
            }
            if selectedDeviceID == nil {
                selectedDeviceID = activeDevices.first?.id
            }
            if let dev = selectedDevice {
                hydratePortableProfile(from: dev)
            }
            refreshRemovableVolumes()
            schedulePortablePlanRecompute(immediate: true)
        }
        .onDisappear {
            portablePlanTask?.cancel()
        }
        .onChange(of: initialSelectedDeviceID) { _, newValue in
            if let newValue {
                selectedDeviceID = newValue
                if let dev = activeDevices.first(where: { $0.id == newValue }) {
                    hydratePortableProfile(from: dev)
                }
                schedulePortablePlanRecompute(immediate: true)
            }
        }
        .onChange(of: externalPairedDevices) { _, newValue in
            if let newValue {
                pairedDevices = newValue
                if selectedDeviceID == nil || !newValue.contains(where: { $0.id == selectedDeviceID }) {
                    selectedDeviceID = newValue.first?.id
                    if let dev = selectedDevice {
                        hydratePortableProfile(from: dev)
                    }
                }
            }
        }
        .onChange(of: portableKind) { _, newKind in
            guard !isHydratingDeviceProfile else { return }
            let url = portableDestinationURL ?? selectedDevice?.mountURL ?? URL(fileURLWithPath: "/tmp")
            let preset = PortableSyncProfile.defaultProfile(for: newKind, destinationURL: url)
            portableTranscodeRule = preset.transcodeRule
            portableFAT32Safe = preset.fat32SafeFilenames
            portableWriteCoverJPG = preset.artworkPolicy.writeFolderCoverJPG
            persistCurrentPortableProfile()
            schedulePortablePlanRecompute()
        }
        .onChange(of: portableTranscodeRule) { _, _ in
            guard !isHydratingDeviceProfile else { return }
            persistCurrentPortableProfile()
            schedulePortablePlanRecompute()
        }
        .onChange(of: portableFAT32Safe) { _, _ in
            guard !isHydratingDeviceProfile else { return }
            persistCurrentPortableProfile()
            schedulePortablePlanRecompute()
        }
        .onChange(of: portableWriteCoverJPG) { _, _ in
            guard !isHydratingDeviceProfile else { return }
            persistCurrentPortableProfile()
            schedulePortablePlanRecompute()
        }
        .onChange(of: portableSyncEntireLibrary) { _, _ in
            guard !isHydratingDeviceProfile else { return }
            persistCurrentPortableProfile()
            schedulePortablePlanRecompute()
        }
        .onChange(of: selectedPortablePlaylistIDs) { _, _ in
            guard !isHydratingDeviceProfile else { return }
            persistCurrentPortableProfile()
            schedulePortablePlanRecompute()
        }
        .onChange(of: portablePruneRemoved) { _, _ in
            guard !isHydratingDeviceProfile else { return }
            persistCurrentPortableProfile()
            schedulePortablePlanRecompute()
        }
        .sheet(isPresented: $showAddDeviceSheet) {
            addDeviceSheet
        }
    }

    // MARK: - Empty State (Opus Spec 12: One Sentence, One Button)

    private var emptyStateView: some View {
        VStack(spacing: SKTokens.space16) {
            Text("Connect a portable player, SD card, USB drive, car drive, or Rockbox iPod to start syncing.")
                .font(SKTokens.bodyFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)

            Button("Choose Sync Folder or Drive…") {
                choosePortableSyncFolder()
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.accent)
            .controlSize(.regular)
        }
        .padding(SKTokens.space32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("No sync devices configured")
    }

    // MARK: - Top Device Switcher & Header

    private var deviceSwitcherBar: some View {
        HStack(spacing: SKTokens.space8) {
            ForEach(activeDevices) { device in
                let isSelected = selectedDevice?.id == device.id
                Button {
                    withAnimation(SKTokens.standardAnimation(reduceMotion: reduceMotion)) {
                        selectedDeviceID = device.id
                    }
                } label: {
                    HStack(spacing: SKTokens.space4) {
                        Image(systemName: device.kind.systemImage)
                            .font(SKTokens.captionFont(textSize))
                        Text(device.name)
                            .font(SKTokens.captionFont(textSize, weight: isSelected ? .semibold : .regular))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected ? palette.ink : palette.secondaryInk)
                    .padding(.horizontal, SKTokens.space12)
                    .padding(.vertical, SKTokens.space4)
                    .frame(minHeight: 24)
                    .background(
                        RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                            .fill(isSelected ? palette.surface : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                            .stroke(
                                isSelected ? palette.hairline : Color.clear,
                                lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                            )
                    )
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }

            Spacer(minLength: SKTokens.space8)

            Button {
                showAddDeviceSheet = true
            } label: {
                Label("Add Device", systemImage: "plus")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, SKTokens.space24)
        .padding(.vertical, SKTokens.space8)
    }

    private func devicePageHeader(_ device: PairedDeviceDescriptor) -> some View {
        HStack(alignment: .center, spacing: SKTokens.space12) {
            Image(systemName: device.kind.systemImage)
                .font(.system(size: textSize.bodyFontSize + 7, weight: .regular))
                .foregroundStyle(palette.ink)
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: SKTokens.space8) {
                    Text(device.name)
                        .font(.system(size: textSize.bodyFontSize + 5, weight: .semibold))
                        .foregroundStyle(palette.ink)

                    if device.kind.isComingSoon {
                        Text("COMING SOON")
                            .font(SKTokens.monoCaption(textSize, weight: .medium))
                            .foregroundStyle(palette.secondaryInk)
                            .padding(.horizontal, SKTokens.space8)
                            .padding(.vertical, 2)
                            .overlay(
                                Capsule()
                                    .stroke(
                                        palette.hairline,
                                        lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                                    )
                            )
                            .accessibilityLabel("Coming soon")
                    }
                }

                Text(headerSubtitle(for: device))
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
            }

            Spacer(minLength: SKTokens.space12)

            if !device.kind.isComingSoon {
                Button {
                    showAddDeviceSheet = true
                } label: {
                    Label("Add Target", systemImage: "plus")
                        .font(SKTokens.captionFont(textSize))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private func headerSubtitle(for device: PairedDeviceDescriptor) -> String {
        switch device.kind {
        case .portableFolder, .ipodClassic:
            return "Portable & Folder Sync"
        case .iphoneCompanion:
            return "iPhone companion sync"
        case .brimdropAndroid:
            return "Android companion sync"
        }
    }

    // MARK: - Live Portable & Folder Sync Page (DAPs, SD Cards, USB, Car, Rockbox iPods)

    @ViewBuilder
    private func portableFolderDevicePage(_ device: PairedDeviceDescriptor) -> some View {
        let targetURL = portableDestinationURL ?? device.mountURL
        let matchedVolume = detectedRemovableVolumes.first(where: { $0.url.path == targetURL?.path })

        // Section 1: Status (Mounted state, .rockbox detection, free space, last sync, target preset)
        syncSectionCard(title: "Status") {
            VStack(alignment: .leading, spacing: SKTokens.space12) {
                HStack(spacing: SKTokens.space12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: SKTokens.space8) {
                            Text(targetURL == nil ? "Not selected" : (targetExistsOnDisk ? "Ready" : "Disconnected"))
                                .font(SKTokens.bodyFont(textSize, weight: .medium))
                                .foregroundStyle(targetExistsOnDisk ? palette.ink : palette.secondaryInk)
                            if targetHasRockboxFolder {
                                Text("· .rockbox detected")
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                            }
                            if let free = targetFreeBytes {
                                Text("· \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free")
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                                    .monospacedDigit()
                            }
                            if let lastSync = lastManifestSyncDate {
                                Text("· Last sync \(SyncHubFormatters.relativeTimestamp(lastSync))")
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(palette.tertiaryInk)
                            }
                        }
                        if let url = targetURL {
                            Text(url.path)
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(url.path)
                        }
                    }

                    Spacer(minLength: SKTokens.space8)

                    Button("Detect Drives") {
                        refreshRemovableVolumes()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Choose Folder…") {
                        choosePortableSyncFolder(forExistingDevice: device)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if let vol = matchedVolume {
                        Button("Eject Safely") {
                            try? portableSyncEngine.ejectVolume(at: vol.url)
                            refreshRemovableVolumes()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                if let vol = matchedVolume {
                    let breakdown = IPodCapacityBreakdown(
                        totalBytes: vol.totalBytes,
                        musicBytes: currentPortablePlan?.estimatedBytesToWrite ?? 0,
                        availableBytes: vol.availableBytes
                    )
                    IPodCapacityBarView(breakdown: breakdown)
                } else if !detectedRemovableVolumes.isEmpty {
                    HStack(spacing: SKTokens.space8) {
                        Text("Mounted drives:")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                        ForEach(detectedRemovableVolumes.prefix(4)) { vol in
                            Button(vol.name) {
                                // P0-B: Open NSOpenPanel pre-pointed at the volume so macOS grants a real security-scoped bookmark.
                                choosePortableSyncFolder(forExistingDevice: device, initialDirectory: vol.url)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                } else if targetURL == nil {
                    Text("Plug in a portable player, SD card, USB drive, car drive, or Rockbox iPod, or choose any folder.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
            }
        }

        // Section 2: Contents (Playlists + Dry-Run Sync Plan + Single Primary Sync Now button)
        syncSectionCard(title: "Contents") {
            VStack(alignment: .leading, spacing: SKTokens.space12) {
                Toggle("Sync entire library (\(appState.allTracks.count) \(appState.allTracks.count == 1 ? "track" : "tracks"))", isOn: $portableSyncEntireLibrary)
                    .toggleStyle(.checkbox)
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.ink)

                if !portableSyncEntireLibrary {
                    if appState.manualPlaylists.isEmpty {
                        Text("No playlists created yet. Create a playlist or enable Sync entire library.")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    } else {
                        VStack(alignment: .leading, spacing: SKTokens.space4) {
                            ForEach(appState.manualPlaylists) { pl in
                                let isSelected = selectedPortablePlaylistIDs.contains(pl.id)
                                Toggle(isOn: Binding(
                                    get: { isSelected },
                                    set: { checked in
                                        if checked { selectedPortablePlaylistIDs.insert(pl.id) }
                                        else { selectedPortablePlaylistIDs.remove(pl.id) }
                                    }
                                )) {
                                    HStack {
                                        Text(pl.name)
                                            .font(SKTokens.bodyFont(textSize))
                                            .foregroundStyle(palette.ink)
                                        Spacer()
                                        Text("\(pl.trackIDs.count) \(pl.trackIDs.count == 1 ? "track" : "tracks")")
                                            .font(SKTokens.monoCaption(textSize))
                                            .foregroundStyle(palette.secondaryInk)
                                            .monospacedDigit()
                                    }
                                }
                                .toggleStyle(.checkbox)
                            }
                        }
                    }
                }

                hairlineDivider

                HStack(spacing: SKTokens.space12) {
                    if isPlanningPortable && currentPortablePlan == nil {
                        HStack(spacing: SKTokens.space8) {
                            ProgressView().controlSize(.small)
                            Text("Calculating incremental sync plan…")
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                        }
                    } else if let plan = currentPortablePlan {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Plan: \(plan.copyCount) copy · \(plan.transcodeCount) transcode · \(plan.skipCount) unchanged\(plan.removeCount > 0 ? " · \(plan.removeCount) remove" : "")")
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(plan.exceedsCapacity ? SKTokens.criticalColor : palette.ink)
                                .monospacedDigit()
                            if plan.exceedsCapacity {
                                Text("Not enough free space on destination drive for this selection.")
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(SKTokens.criticalColor)
                            } else if let progress = portableProgressText {
                                Text(progress)
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                                    .lineLimit(1)
                            } else {
                                Text("Writes relative .m3u8 playlists and tracks synced files in .sonokeep-sync-manifest.json.")
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                            }
                        }
                    } else {
                        Text("Choose a destination drive or folder to preview incremental sync changes.")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }

                    Spacer(minLength: SKTokens.space8)

                    if isSyncingPortable {
                        Button("Cancel") {
                            portableSyncTask?.cancel()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    Button {
                        runPortableSyncNow(for: device)
                    } label: {
                        if isSyncingPortable {
                            HStack(spacing: SKTokens.space8) {
                                ProgressView().controlSize(.small)
                                Text("Syncing…")
                            }
                        } else {
                            Text("Sync Now")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.accent)
                    .disabled(
                        isSyncingPortable
                            || targetURL == nil
                            || !targetExistsOnDisk
                            || appState.allTracks.isEmpty
                            || (currentPortablePlan?.exceedsCapacity == true)
                            || (!portableSyncEntireLibrary && selectedPortablePlaylistIDs.isEmpty)
                    )
                }
            }
        }

        // Section 3: Options (Per-device target preset, transcoding rule, FAT32 naming, cover art, safe pruning)
        syncSectionCard(title: "Options") {
            VStack(alignment: .leading, spacing: SKTokens.space12) {
                HStack {
                    Text("Device preset")
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    Picker("Device preset", selection: $portableKind) {
                        ForEach(PortableDeviceKind.allCases) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 280)
                }

                HStack {
                    Text("Transcoding rule")
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    Picker("Transcoding rule", selection: $portableTranscodeRule) {
                        ForEach(PortableTranscodeRule.allPresets, id: \.self) { rule in
                            Text(rule.displayName).tag(rule)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 280)
                }

                hairlineDivider

                Toggle("FAT32-safe filenames (strip reserved characters, cap path length)", isOn: $portableFAT32Safe)
                    .toggleStyle(.checkbox)
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.ink)

                Toggle("Write album cover.jpg for Rockbox and portable players", isOn: $portableWriteCoverJPG)
                    .toggleStyle(.checkbox)
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.ink)

                Toggle("Remove files previously synced by SonoKeep when unselected (never touches other drive files)", isOn: $portablePruneRemoved)
                    .toggleStyle(.checkbox)
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.ink)
            }
        }

        // Section 4: Activity
        syncSectionCard(title: "Activity") {
            let entries = activityLog.filter { $0.deviceKind == .portableFolder || $0.deviceKind == .ipodClassic }
            if entries.isEmpty {
                Text("No portable sync runs yet.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
            } else {
                VStack(alignment: .leading, spacing: SKTokens.space8) {
                    ForEach(entries.prefix(8)) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: SKTokens.space8) {
                            Text(entry.title)
                                .font(SKTokens.bodyFont(textSize, weight: .medium))
                                .foregroundStyle(entry.isError ? SKTokens.criticalColor : palette.ink)
                            Text(entry.detail)
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                            Spacer()
                            Text(entry.timestamp, style: .time)
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                                .monospacedDigit()
                        }
                    }
                }
            }
        }

        // Honest compact companion roadmap note (replaces fake Coming Soon sidebar devices per P1-23)
        HStack(spacing: SKTokens.space8) {
            Image(systemName: "iphone.and.arrow.forward")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.tertiaryInk)
            Text("iPhone and Android companion sync: Coming soon. Sync any Android SD card or folder above today.")
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
            Spacer()
        }
        .padding(.horizontal, SKTokens.space12)
        .padding(.vertical, SKTokens.space8)
    }

    // MARK: - Honest Coming Soon Page (iPhone & Android)

    @ViewBuilder
    private func comingSoonDevicePage(
        device: PairedDeviceDescriptor,
        platformTitle: String,
        description: String
    ) -> some View {
        syncSectionCard(title: "Status") {
            VStack(alignment: .leading, spacing: SKTokens.space8) {
                Text("\(platformTitle) · Coming Soon")
                    .font(SKTokens.bodyFont(textSize, weight: .medium))
                    .foregroundStyle(palette.ink)
                Text(description)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func refreshRemovableVolumes() {
        detectedRemovableVolumes = portableSyncEngine.detectMountedRemovableVolumes()
    }

    private func hydratePortableProfile(from device: PairedDeviceDescriptor) {
        isHydratingDeviceProfile = true
        defer { isHydratingDeviceProfile = false }

        let resolvedURL = device.resolveAccessibleURL()?.url ?? device.mountURL
        portableDestinationURL = resolvedURL
        if let saved = device.portableProfile {
            portableKind = saved.deviceKind
            portableTranscodeRule = saved.transcodeRule
            portableFAT32Safe = saved.fat32SafeFilenames
            portableWriteCoverJPG = saved.artworkPolicy.writeFolderCoverJPG
            portablePruneRemoved = saved.pruneRemovedSonoKeepFiles
            portableSyncEntireLibrary = saved.syncEntireLibrary
            selectedPortablePlaylistIDs = saved.selectedPlaylistIDs
        } else if let url = resolvedURL {
            let detected = PortableFolderSyncEngine.detectSuggestedDeviceKind(at: url)
            let defaults = PortableSyncProfile.defaultProfile(for: detected, name: device.name, destinationURL: url)
            portableKind = detected
            portableTranscodeRule = defaults.transcodeRule
            portableFAT32Safe = defaults.fat32SafeFilenames
            portableWriteCoverJPG = defaults.artworkPolicy.writeFolderCoverJPG
            portablePruneRemoved = defaults.pruneRemovedSonoKeepFiles
            portableSyncEntireLibrary = defaults.syncEntireLibrary
            selectedPortablePlaylistIDs = defaults.selectedPlaylistIDs
        }
        refreshTargetDiskStatus(for: device)
    }

    private func refreshTargetDiskStatus(for device: PairedDeviceDescriptor) {
        guard let resolved = device.resolveAccessibleURL() else {
            targetExistsOnDisk = false
            targetHasRockboxFolder = false
            targetFreeBytes = nil
            lastManifestSyncDate = nil
            return
        }
        defer { if resolved.needsStopAccess { resolved.url.stopAccessingSecurityScopedResource() } }
        let url = resolved.url
        let fm = FileManager.default
        targetExistsOnDisk = fm.fileExists(atPath: url.path)
        targetHasRockboxFolder = fm.fileExists(atPath: url.appendingPathComponent(".rockbox").path)
        if let vals = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
           let cap = vals.volumeAvailableCapacity {
            targetFreeBytes = Int64(cap)
        } else {
            targetFreeBytes = nil
        }
        lastManifestSyncDate = portableSyncEngine.readManifest(at: url)?.lastSyncedAt
    }

    private func persistCurrentPortableProfile() {
        guard let current = selectedDevice,
              let url = portableDestinationURL ?? current.mountURL else { return }
        let profile = currentPortableProfile(for: url, id: current.portableProfile?.id ?? current.id)
        var updatedList = activeDevices
        if let idx = updatedList.firstIndex(where: { $0.id == current.id }) {
            updatedList[idx].portableProfile = profile
            updatedList[idx].mountURL = url
            pairedDevices = updatedList
            onPairedDevicesChanged?(updatedList)
        }
    }

    private func choosePortableSyncFolder(
        forExistingDevice existing: PairedDeviceDescriptor? = nil,
        presetKind: PortableDeviceKind? = nil,
        initialDirectory: URL? = nil
    ) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Select Target"
        panel.message = "Choose a portable player, SD card, USB drive, car drive, Rockbox iPod, or sync folder."
        if let initialDirectory {
            panel.directoryURL = initialDirectory
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }

        // P0-B: Create persistent app-scoped security bookmark so sandbox access survives relaunch.
        let bookmark = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let resolvedKind = presetKind ?? PortableFolderSyncEngine.detectSuggestedDeviceKind(at: url)
        let profile = PortableSyncProfile.defaultProfile(
            for: resolvedKind,
            name: url.lastPathComponent,
            destinationURL: url
        )

        if let existing {
            var updatedList = activeDevices
            if let idx = updatedList.firstIndex(where: { $0.id == existing.id }) {
                updatedList[idx].mountURL = url
                updatedList[idx].bookmarkData = bookmark ?? updatedList[idx].bookmarkData
                updatedList[idx].isConnected = true
                if updatedList[idx].portableProfile == nil {
                    updatedList[idx].portableProfile = profile
                }
                pairedDevices = updatedList
                onPairedDevicesChanged?(updatedList)
                hydratePortableProfile(from: updatedList[idx])
            }
        } else {
            let newDevice = PairedDeviceDescriptor(
                name: url.lastPathComponent,
                kind: .portableFolder,
                mountURL: url,
                isConnected: true,
                bookmarkData: bookmark,
                portableProfile: profile
            )
            addDevice(newDevice)
            hydratePortableProfile(from: newDevice)
        }
        schedulePortablePlanRecompute(immediate: true)
    }

    private func currentPortableProfile(for url: URL, id: UUID = UUID()) -> PortableSyncProfile {
        var profile = PortableSyncProfile.defaultProfile(for: portableKind, name: url.lastPathComponent, destinationURL: url)
        profile = PortableSyncProfile(
            id: id,
            name: url.lastPathComponent,
            deviceKind: portableKind,
            destinationPath: url.path,
            folderTemplate: profile.folderTemplate,
            playlistDirectory: profile.playlistDirectory,
            fat32SafeFilenames: portableFAT32Safe,
            transcodeRule: portableTranscodeRule,
            artworkPolicy: PortableArtworkPolicy(
                embedBaselineJPEG: profile.artworkPolicy.embedBaselineJPEG,
                maxDimensionPx: profile.artworkPolicy.maxDimensionPx,
                writeFolderCoverJPG: portableWriteCoverJPG
            ),
            pruneRemovedSonoKeepFiles: portablePruneRemoved,
            selectedPlaylistIDs: selectedPortablePlaylistIDs,
            syncEntireLibrary: portableSyncEntireLibrary
        )
        return profile
    }

    private func selectedTracksAndPlaylistsForPortableSync() -> ([Track], [PortablePlaylistExportSpec]) {
        let playlistsToExport: [ManualPlaylist] = portableSyncEntireLibrary
            ? appState.manualPlaylists
            : appState.manualPlaylists.filter { selectedPortablePlaylistIDs.contains($0.id) }
        let specs = playlistsToExport.map { PortablePlaylistExportSpec(name: $0.name, trackIDs: $0.trackIDs) }
        if portableSyncEntireLibrary {
            return (appState.allTracks, specs)
        }
        let wantedIDs = Set(playlistsToExport.flatMap(\.trackIDs))
        let filtered = appState.allTracks.filter { wantedIDs.contains($0.id) }
        return (filtered, specs)
    }

    /// P1-17: Debounced off-main-thread incremental sync planner so 500k libraries never block the UI.
    private func schedulePortablePlanRecompute(immediate: Bool = false) {
        portablePlanTask?.cancel()
        guard let device = selectedDevice else {
            currentPortablePlan = nil
            isPlanningPortable = false
            return
        }
        let fallbackURL = portableDestinationURL ?? device.mountURL
        guard fallbackURL != nil else {
            currentPortablePlan = nil
            isPlanningPortable = false
            return
        }
        let (tracks, playlists) = selectedTracksAndPlaylistsForPortableSync()
        let profileSnapshot = currentPortableProfile(
            for: fallbackURL!,
            id: device.portableProfile?.id ?? device.id
        )
        let engine = portableSyncEngine
        isPlanningPortable = true

        portablePlanTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled else { return }
            }
            let result = await Task.detached(priority: .userInitiated) { () -> (PortableSyncPlan?, Bool, Bool, Int64?, Date?) in
                let resolved = device.resolveAccessibleURL()
                let url = resolved?.url ?? fallbackURL!
                defer {
                    if resolved?.needsStopAccess == true {
                        resolved?.url.stopAccessingSecurityScopedResource()
                    }
                }
                let fm = FileManager.default
                let exists = fm.fileExists(atPath: url.path)
                let hasRockbox = fm.fileExists(atPath: url.appendingPathComponent(".rockbox").path)
                let free: Int64? = (try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity).map(Int64.init)
                let lastSync = engine.readManifest(at: url)?.lastSyncedAt
                guard exists else { return (nil, false, hasRockbox, free, lastSync) }
                let plan = engine.planSync(
                    profile: profileSnapshot,
                    tracks: tracks,
                    playlists: playlists,
                    destinationURL: url
                )
                return (plan, true, hasRockbox, free, lastSync)
            }.value

            guard !Task.isCancelled else { return }
            self.currentPortablePlan = result.0
            self.targetExistsOnDisk = result.1
            self.targetHasRockboxFolder = result.2
            self.targetFreeBytes = result.3
            self.lastManifestSyncDate = result.4
            self.isPlanningPortable = false
        }
    }

    private func runPortableSyncNow(for device: PairedDeviceDescriptor) {
        guard let fallbackURL = portableDestinationURL ?? device.mountURL else { return }
        let profile = currentPortableProfile(for: fallbackURL, id: device.portableProfile?.id ?? device.id)
        let (tracks, playlists) = selectedTracksAndPlaylistsForPortableSync()
        isSyncingPortable = true
        portableProgressText = "Preparing sync…"
        let engine = portableSyncEngine

        portableSyncTask?.cancel()
        portableSyncTask = Task {
            let resolved = device.resolveAccessibleURL()
            let url = resolved?.url ?? fallbackURL
            defer {
                if resolved?.needsStopAccess == true {
                    resolved?.url.stopAccessingSecurityScopedResource()
                }
            }
            do {
                let plan = await Task.detached(priority: .userInitiated) {
                    engine.planSync(profile: profile, tracks: tracks, playlists: playlists, destinationURL: url)
                }.value
                await MainActor.run {
                    self.currentPortablePlan = plan
                }
                guard !plan.exceedsCapacity else {
                    await MainActor.run {
                        self.isSyncingPortable = false
                        self.portableProgressText = nil
                        self.appendActivity(kind: .portableFolder, title: "Sync skipped", detail: "Not enough free space on destination drive.", isError: true)
                    }
                    return
                }
                let report = try await engine.executeSync(plan: plan, profile: profile, destinationURL: url) { done, total, label in
                    Task { @MainActor in
                        portableProgressText = "\(done)/\(total) · \(label)"
                    }
                }
                await MainActor.run {
                    isSyncingPortable = false
                    portableProgressText = nil
                    portableSyncTask = nil
                    let detail = "\(report.copiedCount) copied · \(report.transcodedCount) transcoded · \(report.skippedCount) unchanged · \(report.playlistsWritten) \(report.playlistsWritten == 1 ? "playlist" : "playlists")"
                    appendActivity(kind: .portableFolder, title: "Synced \(url.lastPathComponent)", detail: detail, isError: false)
                    appState.showToast("Portable Sync Complete", detail: detail)
                    schedulePortablePlanRecompute(immediate: true)
                }
            } catch {
                await MainActor.run {
                    isSyncingPortable = false
                    portableProgressText = nil
                    portableSyncTask = nil
                    appendActivity(kind: .portableFolder, title: "Sync failed", detail: error.localizedDescription, isError: true)
                }
            }
        }
    }

    // MARK: - Shared 4-Section Card Wrapper (Status, Contents, Options, Activity)

    private func syncSectionCard<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: SKTokens.space12) {
            Text(title.uppercased())
                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                .foregroundStyle(palette.secondaryInk)
                .accessibilityAddTraits(.isHeader)

            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .skCard(padding: SKTokens.space16)
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(palette.hairline)
            .frame(height: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
    }

    // MARK: - 1. iPhone Companion Page (Status -> Contents -> Options -> Activity)

    @ViewBuilder
    private func companionDevicePage(_ device: PairedDeviceDescriptor) -> some View {
        // Section 1: Status
        syncSectionCard(title: "Status") {
            VStack(alignment: .leading, spacing: SKTokens.space8) {
                Text(companionStatus.formattedStatusLine())
                    .font(SKTokens.bodyFont(textSize, weight: .medium).monospacedDigit())
                    .foregroundStyle(palette.ink)
                    .textSelection(.enabled)

                HStack(spacing: SKTokens.space12) {
                    HStack(spacing: SKTokens.space4) {
                        Image(systemName: isBonjourAdvertising ? "checkmark" : "antenna.radiowaves.left.and.right")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(isBonjourAdvertising ? palette.ink : palette.secondaryInk)
                        Text(isBonjourAdvertising
                             ? "Advertising \(CompanionSyncEngine.bonjourServiceType) on local network"
                             : "Local network sync standby")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }

                    Spacer()

                    if let exportURL = lastCompanionExportURL {
                        Text(exportURL.path)
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.tertiaryInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(exportURL.path)
                    }
                }
            }
        }

        // Section 2: Contents
        syncSectionCard(title: "Contents") {
            VStack(alignment: .leading, spacing: SKTokens.space12) {
                HStack(spacing: SKTokens.space24) {
                    metricBlock(value: SyncHubFormatters.groupedCount(appState.allTracks.count), label: "Tracks")
                    metricBlock(value: SyncHubFormatters.groupedCount(appState.manualPlaylists.count), label: "Playlists")
                    metricBlock(value: SyncHubFormatters.groupedCount(appState.smartPlaylists.count), label: "Smart Playlists")
                    Spacer()
                }

                hairlineDivider

                HStack(spacing: SKTokens.space12) {
                    Text("Exports a manifest-verified sync folder for USB transfer or Finder sync with incremental delta updates.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: SKTokens.space8)

                    // ONE primary button on this page
                    Button {
                        exportCompanionPackage()
                    } label: {
                        if isExportingCompanion {
                            HStack(spacing: SKTokens.space8) {
                                ProgressView().controlSize(.small)
                                Text("Exporting...")
                            }
                        } else {
                            Text("Export Sync Package...")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.accent)
                    .disabled(isExportingCompanion || appState.allTracks.isEmpty)
                }
            }
        }

        // Section 3: Options
        syncSectionCard(title: "Options") {
            VStack(alignment: .leading, spacing: SKTokens.space12) {
                VStack(alignment: .leading, spacing: SKTokens.space4) {
                    Toggle(
                        CompanionSyncStatusSummary.artworkSafeExportOptionTitle,
                        isOn: $companionStatus.artworkSafeExportEnabled
                    )
                    .toggleStyle(.checkbox)
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.ink)

                    Text("Embeds baseline artwork into exported copies and writes SHA-256 verified sidecar payloads so cover art survives transfer cleanly.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .padding(.leading, 20)
                        .fixedSize(horizontal: false, vertical: true)
                }

                hairlineDivider

                HStack {
                    Text("Audio format policy")
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    Picker("Audio format policy", selection: $companionTranscode) {
                        ForEach(CompanionTranscodeChoice.allCases) { choice in
                            Text(choice.displayName).tag(choice)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 240)
                }

                hairlineDivider

                // Bonjour Local Sync Pairing PIN
                VStack(alignment: .leading, spacing: SKTokens.space8) {
                    HStack(alignment: .center, spacing: SKTokens.space12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Bonjour local sync pairing PIN")
                                .font(SKTokens.bodyFont(textSize, weight: .medium))
                                .foregroundStyle(palette.ink)
                            Text("Enter this 6-digit PIN in the iPhone Companion preview on the same Wi-Fi network.")
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                        }

                        Spacer()

                        Text(SyncHubFormatters.formattedPIN(pairingSession.pin))
                            .font(.system(size: textSize.bodyFontSize + 8, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(palette.ink)
                            .padding(.horizontal, SKTokens.space12)
                            .padding(.vertical, SKTokens.space4)
                            .background(palette.background)
                            .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                    .stroke(
                                        palette.hairline,
                                        lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                                    )
                            )
                            .textSelection(.enabled)
                            .accessibilityLabel("Pairing PIN \(pairingSession.pin.map(String.init).joined(separator: " "))")
                    }

                    HStack(spacing: SKTokens.space8) {
                        Button("New PIN") {
                            pairingSession = CompanionPairingSession()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button(isBonjourAdvertising ? "Stop Local Pairing" : "Start Local Pairing") {
                            toggleBonjourAdvertising()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()

                        if !discoveredBonjourPeers.isEmpty {
                            Text("\(discoveredBonjourPeers.count) peer(s) on LAN")
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.secondaryInk)
                        }
                    }
                }
            }
        }

        // Section 4: Activity
        syncSectionCard(title: "Activity") {
            activitySectionBody(for: .iphoneCompanion, emptyMessage: "No Companion exports yet.")
        }
    }

    // MARK: - 2. iPod Classic Page (Status -> Contents -> Options -> Activity)

    @ViewBuilder
    private func ipodClassicDevicePage(_ device: PairedDeviceDescriptor) -> some View {
        let mountedVolume = resolvedIPodVolume(for: device)
        let breakdown = ipodCapacityBreakdown(for: mountedVolume)

        // Section 1: Status
        syncSectionCard(title: "Status") {
            VStack(alignment: .leading, spacing: SKTokens.space12) {
                HStack(spacing: SKTokens.space8) {
                    if let volume = mountedVolume {
                        Image(systemName: "checkmark")
                            .font(SKTokens.captionFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.ink)
                        Text("Connected · \(volume.existingTrackCount) tracks · \(volume.existingPlaylistCount) playlists on iPod")
                            .font(SKTokens.bodyFont(textSize, weight: .medium).monospacedDigit())
                            .foregroundStyle(palette.ink)
                    } else {
                        Image(systemName: "cable.connector")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                        Text("iPod volume not mounted")
                            .font(SKTokens.bodyFont(textSize, weight: .medium))
                            .foregroundStyle(palette.secondaryInk)
                    }

                    Spacer()

                    Button("Scan Volumes") {
                        refreshMountedIPods(autoRegister: false)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Choose Volume...") {
                        chooseIPodVolumeFolder(for: device)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                // Segmented Capacity Bar (Music / Other / Free using SKTokens ink ramp)
                IPodCapacityBarView(breakdown: breakdown)

                HStack(spacing: SKTokens.space8) {
                    if let plan = currentIPodPlan {
                        Text(ipodPlanSummaryText(plan))
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(plan.hasSufficientSpace ? palette.secondaryInk : SKTokens.cautionColor)
                    } else {
                        Text(breakdown.formattedSummary)
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }

                    Spacer()

                    // Secondary eject action
                    Button("Eject Safely") {
                        if let volume = mountedVolume {
                            ejectIPod(volume)
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(mountedVolume == nil || isSyncingIPod)

                    // ONE primary button on this page
                    Button {
                        if let volume = mountedVolume {
                            syncIPod(volume, deviceName: device.name)
                        }
                    } label: {
                        if isSyncingIPod {
                            HStack(spacing: SKTokens.space8) {
                                ProgressView().controlSize(.small)
                                Text("Syncing...")
                            }
                        } else {
                            Text("Sync Now")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.accent)
                    .disabled(mountedVolume == nil || isSyncingIPod || selectedIPodTracks.isEmpty)
                }
            }
        }

        // Section 2: Contents
        syncSectionCard(title: "Contents") {
            VStack(alignment: .leading, spacing: SKTokens.space8) {
                HStack {
                    Text("Playlists to sync")
                        .font(SKTokens.bodyFont(textSize, weight: .medium))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    Button("Select All") {
                        selectedIPodPlaylistIDs = Set(appState.manualPlaylists.map(\.id))
                    }
                    .buttonStyle(.plain)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .disabled(appState.manualPlaylists.isEmpty)

                    Text("·")
                        .foregroundStyle(palette.tertiaryInk)

                    Button("Clear") {
                        selectedIPodPlaylistIDs.removeAll()
                    }
                    .buttonStyle(.plain)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .disabled(selectedIPodPlaylistIDs.isEmpty)
                }

                if appState.manualPlaylists.isEmpty {
                    Text("No playlists created yet. Sync will include all \(SyncHubFormatters.groupedCount(appState.allTracks.count)) library tracks.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(appState.manualPlaylists.enumerated()), id: \.element.id) { idx, playlist in
                            let isSelected = selectedIPodPlaylistIDs.contains(playlist.id)
                            HStack(spacing: SKTokens.space8) {
                                Toggle(isOn: Binding(
                                    get: { isSelected },
                                    set: { checked in
                                        if checked {
                                            selectedIPodPlaylistIDs.insert(playlist.id)
                                        } else {
                                            selectedIPodPlaylistIDs.remove(playlist.id)
                                        }
                                    }
                                )) {
                                    Text(playlist.name)
                                        .font(SKTokens.bodyFont(textSize))
                                        .foregroundStyle(palette.ink)
                                }
                                .toggleStyle(.checkbox)

                                Spacer()

                                Text("\(playlist.trackIDs.count) tracks")
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                            }
                            .padding(.vertical, SKTokens.space4)

                            if idx < appState.manualPlaylists.count - 1 {
                                hairlineDivider
                            }
                        }
                    }
                }
            }
        }

        // Section 3: Options
        syncSectionCard(title: "Options") {
            VStack(alignment: .leading, spacing: SKTokens.space12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Transcode policy")
                            .font(SKTokens.bodyFont(textSize))
                            .foregroundStyle(palette.ink)
                        Text("Applies to FLAC and other formats unsupported natively by iPod Classic.")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                    Spacer()
                    Picker("Transcode policy", selection: $ipodTranscodePolicy) {
                        ForEach(IPodTranscodePolicy.allCases) { policy in
                            Text(policy.displayName).tag(policy)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 240)
                }

                hairlineDivider

                Toggle("Preserve embedded album artwork", isOn: $ipodPreserveArtwork)
                    .toggleStyle(.checkbox)
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.ink)

                Toggle("Remove unselected tracks from iPod", isOn: $ipodRemoveUnselected)
                    .toggleStyle(.checkbox)
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.ink)

                Toggle("Back up existing iTunesDB before writing", isOn: $ipodBackupDatabase)
                    .toggleStyle(.checkbox)
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.ink)
            }
        }

        // Section 4: Activity
        syncSectionCard(title: "Activity") {
            activitySectionBody(for: .ipodClassic, emptyMessage: "No iPod sync activity recorded yet.")
        }
    }

    // MARK: - 3. Brimdrop Android Page (Status -> Contents -> Options -> Activity)

    @ViewBuilder
    private func brimdropDevicePage(_ device: PairedDeviceDescriptor) -> some View {
        // Section 1: Status
        syncSectionCard(title: "Status") {
            HStack(spacing: SKTokens.space12) {
                VStack(alignment: .leading, spacing: SKTokens.space4) {
                    HStack(spacing: SKTokens.space4) {
                        Image(systemName: brimdropAvailability.isInstalled ? "checkmark" : "arrow.up.forward.app")
                            .font(SKTokens.captionFont(textSize, weight: .semibold))
                            .foregroundStyle(brimdropAvailability.isInstalled ? palette.ink : palette.secondaryInk)
                        Text(brimdropAvailability.isInstalled
                             ? "Brimdrop app installed"
                             : "Brimdrop app not detected (using fallback)")
                            .font(SKTokens.bodyFont(textSize, weight: .medium))
                            .foregroundStyle(palette.ink)
                    }

                    Text("Target device: \(device.name) · \(brimdropTransfers.count) recent transfer(s)")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }

                Spacer()

                Button("Check App") {
                    brimdropAvailability = brimdropService.checkAvailability()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }

        // Section 2: Contents
        syncSectionCard(title: "Contents") {
            HStack(alignment: .center, spacing: SKTokens.space12) {
                VStack(alignment: .leading, spacing: SKTokens.space4) {
                    Text("Send albums via context menu or choose one below")
                        .font(SKTokens.bodyFont(textSize, weight: .medium))
                        .foregroundStyle(palette.ink)
                    Text("From any album in your library, right-click and choose Send Album to ▸ \(device.name). Audio files, cover art, and a relative M3U8 playlist are staged together.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: SKTokens.space12)

                Button("Choose Album to Send...") {
                    showAlbumChooserSheet = true
                }
                .buttonStyle(.bordered)
                .disabled(appState.allTracks.isEmpty)
            }
        }

        // Section 3: Options
        syncSectionCard(title: "Options") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Fallback when Brimdrop app is absent")
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.ink)
                    Text("Controls how staged album packages are handed off if Brimdrop is not installed on this Mac.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                Spacer()
                Picker("Fallback delivery", selection: $brimdropFallback) {
                    Text("Web App & Finder").tag(BrimdropFallbackPreference.webAppAndFinder)
                    Text("macOS Share Sheet").tag(BrimdropFallbackPreference.macOSShareSheet)
                    Text("Finder Reveal Only").tag(BrimdropFallbackPreference.finderRevealOnly)
                }
                .labelsHidden()
                .frame(width: 200)
            }
        }

        // Section 4: Activity
        syncSectionCard(title: "Activity") {
            if brimdropTransfers.isEmpty {
                Text("No recent album transfers to \(device.name).")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(brimdropTransfers.enumerated()), id: \.element.id) { idx, record in
                        HStack(alignment: .center, spacing: SKTokens.space12) {
                            Image(systemName: record.status.symbolName)
                                .font(SKTokens.captionFont(textSize, weight: .semibold))
                                .foregroundStyle(record.status == .failed ? SKTokens.criticalColor : palette.ink)
                                .frame(width: 18)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(record.albumTitle) · \(record.albumArtist)")
                                    .font(SKTokens.bodyFont(textSize, weight: .medium))
                                    .foregroundStyle(palette.ink)
                                    .lineLimit(1)

                                Text(record.formattedSummaryLine())
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(record.status == .failed ? SKTokens.criticalColor : palette.secondaryInk)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: SKTokens.space8)

                            if let dirURL = record.stagingDirectoryURL,
                               FileManager.default.fileExists(atPath: dirURL.path) {
                                Button("Reveal") {
                                    NSWorkspace.shared.activateFileViewerSelecting([dirURL])
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, SKTokens.space8)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(record.albumTitle) by \(record.albumArtist), \(record.formattedSummaryLine())")

                        if idx < brimdropTransfers.count - 1 {
                            hairlineDivider
                        }
                    }
                }
            }
        }
    }

    // MARK: - Shared Subviews

    private func metricBlock(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: textSize.bodyFontSize + 7, weight: .medium).monospacedDigit())
                .foregroundStyle(palette.ink)
            Text(label)
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
        }
    }

    @ViewBuilder
    private func activitySectionBody(for kind: SyncDeviceKind, emptyMessage: String) -> some View {
        let entries = activityLog.filter { $0.deviceKind == kind }
        if entries.isEmpty {
            Text(emptyMessage)
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.tertiaryInk)
        } else {
            VStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                    HStack(alignment: .firstTextBaseline, spacing: SKTokens.space12) {
                        Image(systemName: entry.isError ? "xmark.circle" : "checkmark")
                            .font(SKTokens.captionFont(textSize, weight: .semibold))
                            .foregroundStyle(entry.isError ? SKTokens.criticalColor : palette.ink)
                            .frame(width: 16)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title)
                                .font(SKTokens.bodyFont(textSize, weight: .medium))
                                .foregroundStyle(palette.ink)
                            Text(entry.detail)
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(entry.isError ? SKTokens.criticalColor : palette.secondaryInk)
                        }

                        Spacer(minLength: SKTokens.space8)

                        Text(SyncHubFormatters.relativeTimestamp(entry.timestamp))
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.tertiaryInk)
                    }
                    .padding(.vertical, SKTokens.space8)

                    if idx < entries.count - 1 {
                        hairlineDivider
                    }
                }
            }
        }
    }

    // MARK: - Add Portable Target Sheet (P0-E: strictly live Portable & Folder Sync targets)

    private var addDeviceSheet: some View {
        VStack(alignment: .leading, spacing: SKTokens.space16) {
            Text("Add Portable Sync Target")
                .font(.system(size: textSize.bodyFontSize + 4, weight: .semibold))
                .foregroundStyle(palette.ink)

            Text("Choose a device preset and destination drive or folder. iPhone and Android companion sync are coming soon.")
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: SKTokens.space8) {
                Text("TARGET TYPE")
                    .font(SKTokens.monoCaption(textSize, weight: .semibold))
                    .foregroundStyle(palette.tertiaryInk)

                Picker("Target type", selection: $addTargetKind) {
                    ForEach(PortableDeviceKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .labelsHidden()
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    showAddDeviceSheet = false
                }
                .keyboardShortcut(.cancelAction)

                Button("Choose Drive or Folder…") {
                    let chosenKind = addTargetKind
                    showAddDeviceSheet = false
                    choosePortableSyncFolder(forExistingDevice: nil, presetKind: chosenKind)
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accent)
            }
        }
        .padding(SKTokens.space24)
        .frame(width: 440)
        .background(palette.background)
    }

    private func addDeviceOptionRow(
        kind: SyncDeviceKind,
        title: String,
        subtitle: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: SKTokens.space12) {
                Image(systemName: kind.systemImage)
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.ink)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(SKTokens.bodyFont(textSize, weight: .medium))
                        .foregroundStyle(palette.ink)
                    Text(subtitle)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
            }
            .contentShape(Rectangle())
            .skCard(padding: SKTokens.space12)
        }
        .buttonStyle(.plain)
    }

    private func brimdropAlbumChooserSheet(for device: PairedDeviceDescriptor) -> some View {
        let albums = LibraryDatabase.buildAlbums(from: appState.allTracks)
        return VStack(alignment: .leading, spacing: SKTokens.space16) {
            Text("Send Album to \(device.name)")
                .font(.system(size: textSize.bodyFontSize + 4, weight: .semibold))
                .foregroundStyle(palette.ink)

            if albums.isEmpty {
                Text("No albums available in the library.")
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(albums.prefix(120).enumerated()), id: \.element.id) { idx, album in
                            HStack(spacing: SKTokens.space12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(album.album.isEmpty ? "Unknown Album" : album.album)
                                        .font(SKTokens.bodyFont(textSize, weight: .medium))
                                        .foregroundStyle(palette.ink)
                                        .lineLimit(1)
                                    Text("\(album.albumArtist) · \(album.trackCount) tracks")
                                        .font(SKTokens.captionFont(textSize).monospacedDigit())
                                        .foregroundStyle(palette.secondaryInk)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Button("Send") {
                                    sendAlbumToBrimdrop(album, device: device)
                                    showAlbumChooserSheet = false
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(.vertical, SKTokens.space8)

                            if idx < min(albums.count, 120) - 1 {
                                hairlineDivider
                            }
                        }
                    }
                }
                .frame(maxHeight: 340)
            }

            HStack {
                Spacer()
                Button("Close") {
                    showAlbumChooserSheet = false
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(SKTokens.space24)
        .frame(width: 480)
        .background(palette.background)
    }

    // MARK: - Actions & Engine Wiring

    private func addDevice(_ descriptor: PairedDeviceDescriptor) {
        var updated = activeDevices
        if !updated.contains(where: { $0.id == descriptor.id }) {
            updated.append(descriptor)
        }
        pairedDevices = updated
        selectedDeviceID = descriptor.id
        onPairedDevicesChanged?(updated)
    }

    private func toggleBonjourAdvertising() {
        // P0-13 & P2-9: iPhone Companion local network pairing is Coming Soon; do not open a network listener.
        companionBonjour.stopAll()
        isBonjourAdvertising = false
    }

    private func exportCompanionPackage() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Package"
        panel.message = "Choose a destination folder or USB drive for the Companion sync package."
        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }

        isExportingCompanion = true
        let tracks = appState.allTracks
        let manual = appState.manualPlaylists
        let smart = appState.smartPlaylists
        let options = companionStatus.makeExportOptions(transcodePolicy: companionTranscode.enginePolicy)
        let engine = companionEngine

        Task {
            do {
                let report = try await engine.exportSyncBundle(
                    tracks: tracks,
                    manualPlaylists: manual,
                    smartPlaylists: smart,
                    destinationURL: destinationURL,
                    options: options
                )
                let verification = try engine.verifyExportedBundle(at: destinationURL)
                await MainActor.run {
                    isExportingCompanion = false
                    lastCompanionExportURL = destinationURL
                    companionStatus.manifestVersion = report.manifest.schemaVersion
                    companionStatus.trackCount = report.manifest.tracks.count
                    companionStatus.playlistCount = report.manifest.playlists.count + report.manifest.smartPlaylists.count
                    companionStatus.lastUpdated = report.manifest.generatedAt

                    let detail = "\(report.tracksTransferredCount) exported · \(report.tracksSkippedUnchangedCount) unchanged · \(verification.verifiedArtworkPayloadCount) artworks verified"
                    appendActivity(
                        kind: .iphoneCompanion,
                        title: verification.isValid ? "Sync package exported and verified" : "Sync package exported with warnings",
                        detail: detail,
                        isError: !verification.isValid
                    )
                    appState.showToast("Companion Sync Exported", detail: detail)
                }
            } catch {
                await MainActor.run {
                    isExportingCompanion = false
                    appendActivity(
                        kind: .iphoneCompanion,
                        title: "Export failed",
                        detail: error.localizedDescription,
                        isError: true
                    )
                    appState.showToast("Companion Export Failed", detail: error.localizedDescription, isError: true)
                }
            }
        }
    }

    private func refreshMountedIPods(autoRegister: Bool) {
        let volumes = ipodEngine.detectMountedIPods()
        detectedIPodVolumes = volumes
        if autoRegister, let first = volumes.first,
           !activeDevices.contains(where: { $0.kind == .ipodClassic && $0.mountURL == first.volumeURL }) {
            addDevice(PairedDeviceDescriptor(
                name: first.name,
                kind: .ipodClassic,
                mountURL: first.volumeURL,
                isConnected: true
            ))
        }
        recomputeIPodPlan()
    }

    private func chooseIPodVolumeFolder(for device: PairedDeviceDescriptor) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Select iPod Volume"
        panel.message = "Select the root folder of a mounted iPod Classic containing iPod_Control."
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let bookmark = try? ipodEngine.createSecurityScopedBookmark(for: url)
        if let info = ipodEngine.inspectIPodVolume(at: url, bookmarkData: bookmark) {
            if !detectedIPodVolumes.contains(where: { $0.volumeURL == info.volumeURL }) {
                detectedIPodVolumes.append(info)
            }
            var updated = activeDevices
            if let idx = updated.firstIndex(where: { $0.id == device.id }) {
                updated[idx].mountURL = info.volumeURL
                updated[idx].isConnected = true
                pairedDevices = updated
                onPairedDevicesChanged?(updated)
            }
            recomputeIPodPlan()
        } else {
            appendActivity(
                kind: .ipodClassic,
                title: "Not an iPod Classic volume",
                detail: "Expected iPod_Control/iTunes/iTunesDB inside \(url.lastPathComponent).",
                isError: true
            )
        }
    }

    private func resolvedIPodVolume(for device: PairedDeviceDescriptor) -> IPodVolumeInfo? {
        if let mountURL = device.mountURL,
           let match = detectedIPodVolumes.first(where: { $0.volumeURL == mountURL.standardizedFileURL }) {
            return match
        }
        return detectedIPodVolumes.first
    }

    private var selectedIPodPlaylists: [ManualPlaylist] {
        appState.manualPlaylists.filter { selectedIPodPlaylistIDs.contains($0.id) }
    }

    private var selectedIPodTracks: [Track] {
        if appState.manualPlaylists.isEmpty {
            return appState.allTracks
        }
        let ids = Set(selectedIPodPlaylists.flatMap(\.trackIDs))
        return appState.allTracks.filter { ids.contains($0.id) }
    }

    private func ipodCapacityBreakdown(for volume: IPodVolumeInfo?) -> IPodCapacityBreakdown {
        guard let volume else {
            return IPodCapacityBreakdown(totalBytes: 0, musicBytes: 0, availableBytes: 0)
        }
        let plannedMusicBytes = selectedIPodTracks.reduce(Int64(0)) { $0 + max(0, $1.fileSize) }
        return IPodCapacityBreakdown(
            totalBytes: volume.totalCapacityBytes,
            musicBytes: plannedMusicBytes,
            availableBytes: volume.availableCapacityBytes
        )
    }

    private func recomputeIPodPlan() {
        guard let device = selectedDevice, device.kind == .ipodClassic,
              let volume = resolvedIPodVolume(for: device) else {
            currentIPodPlan = nil
            return
        }
        let tracks = selectedIPodTracks
        let estimatedBytes = tracks.reduce(Int64(0)) { $0 + max(0, $1.fileSize) }
        let targetFormat = ipodTranscodePolicy.resolvedTargetFormat(
            estimatedALACBytes: estimatedBytes,
            availableBytes: volume.availableCapacityBytes
        )
        let options = IPodSyncOptions(
            iPodName: device.name,
            transcodeUnsupportedFormatsTo: targetFormat,
            transcodeAACBitrateKbps: 256,
            preserveEmbeddedArtwork: ipodPreserveArtwork,
            removeUnselectedTracks: ipodRemoveUnselected,
            backupExistingITunesDB: ipodBackupDatabase
        )
        currentIPodPlan = try? ipodEngine.planSync(
            tracks: tracks,
            playlists: selectedIPodPlaylists,
            volumeURL: volume.volumeURL,
            options: options
        )
    }

    private func ipodPlanSummaryText(_ plan: IPodSyncPlan) -> String {
        let base = "Plan: +\(plan.tracksToAdd.count) add · ~\(plan.tracksToUpdateMetadata.count) update · -\(plan.tracksToRemove.count) remove"
        if !plan.hasSufficientSpace {
            return "\(base) · insufficient free space"
        }
        return base
    }

    private func syncIPod(_ volume: IPodVolumeInfo, deviceName: String) {
        let tracks = selectedIPodTracks
        let playlists = selectedIPodPlaylists
        let estimatedBytes = tracks.reduce(Int64(0)) { $0 + max(0, $1.fileSize) }
        let targetFormat = ipodTranscodePolicy.resolvedTargetFormat(
            estimatedALACBytes: estimatedBytes,
            availableBytes: volume.availableCapacityBytes
        )
        let options = IPodSyncOptions(
            iPodName: deviceName,
            transcodeUnsupportedFormatsTo: targetFormat,
            transcodeAACBitrateKbps: 256,
            preserveEmbeddedArtwork: ipodPreserveArtwork,
            removeUnselectedTracks: ipodRemoveUnselected,
            backupExistingITunesDB: ipodBackupDatabase
        )

        isSyncingIPod = true
        let engine = ipodEngine
        Task {
            do {
                let report = try await engine.executeSync(
                    tracks: tracks,
                    playlists: playlists,
                    volumeURL: volume.volumeURL,
                    options: options
                )
                await MainActor.run {
                    isSyncingIPod = false
                    let detail = "\(report.tracksAddedCount) added · \(report.tracksUpdatedCount) updated · \(report.tracksRemovedCount) removed · \(report.totalTracksInDatabase) total on iPod"
                    appendActivity(
                        kind: .ipodClassic,
                        title: "Synced \(deviceName)",
                        detail: detail,
                        isError: false
                    )
                    refreshMountedIPods(autoRegister: false)
                    appState.showToast("iPod Sync Complete", detail: detail)
                }
            } catch {
                await MainActor.run {
                    isSyncingIPod = false
                    appendActivity(
                        kind: .ipodClassic,
                        title: "Sync failed",
                        detail: error.localizedDescription,
                        isError: true
                    )
                    appState.showToast("iPod Sync Failed", detail: error.localizedDescription, isError: true)
                }
            }
        }
    }

    private func ejectIPod(_ volume: IPodVolumeInfo) {
        do {
            try ipodEngine.ejectVolume(at: volume.volumeURL)
            detectedIPodVolumes.removeAll { $0.volumeURL == volume.volumeURL }
            currentIPodPlan = nil
            appendActivity(
                kind: .ipodClassic,
                title: "Ejected \(volume.name)",
                detail: "Safe to disconnect from USB.",
                isError: false
            )
            appState.showToast("Ejected Safely", detail: volume.name)
        } catch {
            appendActivity(
                kind: .ipodClassic,
                title: "Eject failed",
                detail: error.localizedDescription,
                isError: true
            )
            appState.showToast("Eject Failed", detail: error.localizedDescription, isError: true)
        }
    }

    private func sendAlbumToBrimdrop(_ album: AlbumSummary, device: PairedDeviceDescriptor) {
        let idSet = Set(album.trackIDs)
        let tracks = appState.allTracks.filter { idSet.contains($0.id) }
        let record = BrimdropAlbumHandoffHelper.sendAlbum(
            tracks: tracks,
            albumTitle: album.album,
            albumArtist: album.albumArtist,
            toDeviceName: device.name,
            service: brimdropService,
            fallbackPreference: brimdropFallback
        )
        brimdropTransfers.insert(record, at: 0)
        if record.status == .failed {
            appState.showToast("Brimdrop Transfer Failed", detail: record.detail, isError: true)
        } else {
            appState.showToast("Brimdrop Transfer Ready", detail: "\(record.albumTitle) -> \(device.name)")
        }
    }

    private func appendActivity(kind: SyncDeviceKind, title: String, detail: String, isError: Bool) {
        let entry = SyncActivityEntry(
            deviceKind: kind,
            title: title,
            detail: detail,
            timestamp: Date(),
            isError: isError
        )
        activityLog.insert(entry, at: 0)
    }
}

// MARK: - Segmented iPod Capacity Bar (SKTokens Ink Ramp)

/// Segmented Music / Other / Free capacity bar using the 5-step SKTokens ink ramp.
public struct IPodCapacityBarView: View {
    public let breakdown: IPodCapacityBreakdown

    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    public init(breakdown: IPodCapacityBreakdown) {
        self.breakdown = breakdown
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: SKTokens.space8) {
            GeometryReader { geo in
                let totalWidth = max(1, geo.size.width)
                HStack(spacing: 1) {
                    if breakdown.isEmpty {
                        Rectangle()
                            .fill(palette.chartStep(4))
                            .frame(width: totalWidth)
                    } else {
                        if breakdown.musicFraction > 0 {
                            Rectangle()
                                .fill(palette.chartStep(0))
                                .frame(width: max(2, totalWidth * breakdown.musicFraction))
                        }
                        if breakdown.otherFraction > 0 {
                            Rectangle()
                                .fill(palette.chartStep(2))
                                .frame(width: max(2, totalWidth * breakdown.otherFraction))
                        }
                        if breakdown.freeFraction > 0 {
                            Rectangle()
                                .fill(palette.chartStep(4))
                                .frame(minWidth: 0, maxWidth: .infinity)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                        .stroke(
                            palette.hairline,
                            lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                        )
                )
            }
            .frame(height: 12)

            HStack(spacing: SKTokens.space16) {
                legendDot(color: palette.chartStep(0), label: "Music", bytes: breakdown.musicBytes)
                legendDot(color: palette.chartStep(2), label: "Other", bytes: breakdown.otherBytes)
                legendDot(color: palette.chartStep(4), label: "Free", bytes: breakdown.freeBytes)
                Spacer()
                if !breakdown.isEmpty {
                    Text(SyncHubFormatters.bytes(breakdown.totalBytes))
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("iPod storage capacity")
        .accessibilityValue(breakdown.formattedSummary)
    }

    private func legendDot(color: Color, label: String, bytes: Int64) -> some View {
        HStack(spacing: SKTokens.space4) {
            RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                .fill(color)
                .frame(width: SKTokens.space8, height: SKTokens.space8)
                .overlay(
                    RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                        .stroke(
                            palette.hairline,
                            lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                        )
                )
            Text("\(label) \(SyncHubFormatters.bytes(bytes))")
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(palette.secondaryInk)
        }
    }
}
