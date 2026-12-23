import AppKit
import Foundation
import SwiftUI
import SonoKeepCore
import SonoKeepIntegrations
import SonoKeepSync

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
        case .portableFolder: return String(localized: "Portable & Folder Sync")
        case .iphoneCompanion: return String(localized: "iPhone & iPad")
        case .ipodClassic: return String(localized: "Rockbox / Portable")
        case .brimdropAndroid: return String(localized: "Android (Coming Soon)")
        }
    }

    public var shortKindLabel: String {
        switch self {
        case .portableFolder: return String(localized: "Portable")
        case .iphoneCompanion: return String(localized: "Wi-Fi Sync")
        case .ipodClassic: return "Rockbox"
        case .brimdropAndroid: return String(localized: "Coming Soon")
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
        self == .brimdropAndroid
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

    public func resolveAccessibleURL() -> (url: URL, needsStopAccess: Bool, refreshedBookmarkData: Data?)? {
        if let bm = bookmarkData {
            var stale = false
            if let resolved = try? URL(
                resolvingBookmarkData: bm,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) {
                let started = resolved.startAccessingSecurityScopedResource()
                var refreshed: Data? = nil
                if stale {
                    refreshed = try? resolved.bookmarkData(
                        options: [.withSecurityScope],
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    )
                }
                return (resolved, started, refreshed)
            }
        }
        if let mountURL {
            return (mountURL, false, nil)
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
        guard !isEmpty else { return String(localized: "Capacity unavailable") }
        let musicText = SyncHubFormatters.bytes(musicBytes)
        let otherText = SyncHubFormatters.bytes(otherBytes)
        let freeText = SyncHubFormatters.bytes(freeBytes)
        return String(localized: "\(musicText) Music · \(otherText) Other · \(freeText) Free")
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
            return String(localized: "Keep ALAC")
        case .aac256WhenFull:
            return String(localized: "AAC 256 when device is full")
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
    public static let artworkSafeExportOptionTitle = String(localized: "Artwork-safe export (embedded JPEG, 600px baseline)")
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
        let updatedText = lastUpdated.map { SyncHubFormatters.relativeTimestamp($0, relativeTo: now) } ?? String(localized: "not yet exported")
        return String(localized: "Manifest v\(manifestVersion) · \(trackText) \(trackWord) · \(playlistText) \(playlistWord) · \(updatedText)")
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
        case .original: return String(localized: "Original files (no transcoding)")
        case .hiResToALAC48: return String(localized: "Hi-Res to ALAC 48 kHz")
        case .hiResToAAC256: return String(localized: "Hi-Res & lossless to AAC 256")
        case .allToAAC256: return String(localized: "All tracks to AAC 256")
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
            case .staged: return String(localized: "Staged")
            case .handedOff: return String(localized: "Handed off")
            case .completed: return String(localized: "Completed")
            case .failed: return String(localized: "Failed")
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
            return String(localized: "just now")
        }
        let minutes = Int(delta / 60.0)
        if minutes < 60 {
            return String(localized: "\(minutes) min ago")
        }
        let hours = Int(delta / 3600.0)
        if hours < 24 {
            return hours == 1 ? String(localized: "1 hr ago") : String(localized: "\(hours) hr ago")
        }
        let days = Int(delta / 86_400.0)
        if days < 7 {
            return days == 1 ? String(localized: "1 day ago") : String(localized: "\(days) days ago")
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
        let resolvedTitle = albumTitle ?? tracks.first?.album ?? String(localized: "Album")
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
                detail = outcome.launched ? String(localized: "Sent to Brimdrop app") : String(localized: "Staged for Brimdrop app")
            case .macOSShareSheet:
                status = .staged
                detail = String(localized: "Staged for macOS Share Sheet")
            case .finderReveal:
                status = .handedOff
                detail = String(localized: "Revealed staged folder in Finder")
            case .webAppFallback:
                status = outcome.launched ? .handedOff : .staged
                detail = String(localized: "Opened Brimdrop web fallback and Finder folder")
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
                detail: UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not stage album for transfer."))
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
    @State private var activeScopedPortableURL: URL?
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
    @State private var pendingPruneSyncDevice: PairedDeviceDescriptor?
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
                                    YourIPhoneSyncPageView(controller: appState.iPhoneSyncController)
                                case .brimdropAndroid:
                                    comingSoonDevicePage(
                                        device: device,
                                        platformTitle: String(localized: "Android Sync"),
                                        description: String(localized: "Direct Android album handoff and companion sync is coming soon. In the meantime, sync any Android SD card or folder with Portable & Folder Sync.")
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
            Task {
                await appState.startIPhoneSyncServerIfPaired()
            }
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
                .skThemedPresentation(appState: appState)
        }
        .alert("Remove Unselected Files from Drive?", isPresented: Binding(
            get: { pendingPruneSyncDevice != nil },
            set: { if !$0 { pendingPruneSyncDevice = nil } }
        ), presenting: pendingPruneSyncDevice) { device in
            Button("Cancel", role: .cancel) {
                pendingPruneSyncDevice = nil
            }
            Button("Sync & Remove Files", role: .destructive) {
                pendingPruneSyncDevice = nil
                runPortableSyncNow(for: device)
            }
        } message: { device in
            let removeCount = currentPortablePlan?.removeCount ?? 0
            Text("This sync will remove \(countText(removeCount, "previously synced file")) from \"\(device.name)\" that are no longer selected. Files not synced by SonoKeep will not be touched.")
        }
        .onDisappear {
            releaseActiveScopedPortableURL()
        }
    }

    // MARK: - Empty State (Opus Spec 12: One Sentence, One Button)

    private var emptyStateView: some View {
        VStack(spacing: SKTokens.space16) {
            Text("Pair your iPhone or iPad over Wi-Fi, or connect a portable player, SD card, USB drive, car drive, or Rockbox iPod.")
                .font(SKTokens.bodyFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)

            HStack(spacing: SKTokens.space12) {
                Button("Pair iPhone or iPad") {
                    openYourIPhoneTarget()
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.regular)

                Button("Choose Sync Folder or Drive…") {
                    choosePortableSyncFolder()
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                Button("Add Device…") {
                    showAddDeviceSheet = true
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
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
            return String(localized: "Portable & Folder Sync")
        case .iphoneCompanion:
            return String(localized: "Wi-Fi Sync")
        case .brimdropAndroid:
            return String(localized: "Android companion sync")
        }
    }

    // MARK: - Live Portable & Folder Sync Page (DAPs, SD Cards, USB, Car, Rockbox iPods)

    @ViewBuilder
    private func portableFolderDevicePage(_ device: PairedDeviceDescriptor) -> some View {
        let targetURL = portableDestinationURL ?? device.mountURL
        let matchedVolume = detectedRemovableVolumes.first(where: { $0.url.path == targetURL?.path })

        // Section 1: Status (Mounted state, .rockbox detection, free space, last sync, target preset)
        syncSectionCard(title: String(localized: "Status")) {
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
                                Text("· \(fileSizeText(free)) free")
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
                            ejectPortableVolume(vol)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isSyncingPortable)
                        .help(isSyncingPortable ? "Wait for sync to finish or cancel before ejecting." : "Safely eject \(vol.name)")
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
        syncSectionCard(title: String(localized: "Contents")) {
            VStack(alignment: .leading, spacing: SKTokens.space12) {
                Toggle("Sync entire library (\(countText(appState.allTracks.count, "track")))", isOn: $portableSyncEntireLibrary)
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
                                        Text(countText(pl.trackIDs.count, "track"))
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
                            Text(plan.removeCount > 0
                                ? "Plan: \(plan.copyCount) to copy · \(plan.transcodeCount) to convert · \(plan.skipCount) unchanged · \(plan.removeCount) to remove"
                                : "Plan: \(plan.copyCount) to copy · \(plan.transcodeCount) to convert · \(plan.skipCount) unchanged")
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(plan.exceedsCapacity ? palette.criticalTextColor : palette.ink)
                                .monospacedDigit()
                            if plan.exceedsCapacity {
                                Text("Not enough free space on destination drive for this selection.")
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(palette.criticalTextColor)
                            } else if let progress = portableProgressText {
                                Text(progress)
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                                    .lineLimit(1)
                            } else {
                                Text("Exports relative .m3u8 playlists and remembers synced files so future syncs only copy changes.")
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
                        if let plan = currentPortablePlan, plan.removeCount > 0 {
                            pendingPruneSyncDevice = device
                        } else {
                            runPortableSyncNow(for: device)
                        }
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
                    .tint(palette.buttonTint)
                    .disabled(
                        isSyncingPortable
                            || targetURL == nil
                            || !targetExistsOnDisk
                            || appState.allTracks.isEmpty
                            || (currentPortablePlan?.exceedsCapacity == true)
                            || (!portableSyncEntireLibrary && selectedPortablePlaylistIDs.isEmpty)
                    )
                    .help(portableSyncDisabledReason(targetURL: targetURL) ?? String(localized: "Start incremental sync to this drive or folder"))
                }
            }
        }

        // Section 3: Options (Per-device target preset, transcoding rule, FAT32 naming, cover art, safe pruning)
        syncSectionCard(title: String(localized: "Options")) {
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
        syncSectionCard(title: String(localized: "Activity")) {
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
                                .foregroundStyle(entry.isError ? palette.criticalTextColor : palette.ink)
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

        // Quick entry to live iPhone & iPad Wi-Fi Sync when not yet added to sidebar
        if !activeDevices.contains(where: { $0.kind == .iphoneCompanion }) {
            HStack(spacing: SKTokens.space8) {
                Image(systemName: "iphone")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.ink)
                Text("iPhone & iPad Wi-Fi Sync is available over local network.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
                Button("Set Up iPhone & iPad") {
                    openYourIPhoneTarget()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .skCard(padding: SKTokens.space12)
        }

        // Honest compact Android roadmap note
        HStack(spacing: SKTokens.space8) {
            Image(systemName: "smartphone")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.tertiaryInk)
            Text("Android companion sync: Coming soon. Sync any Android SD card or folder above today.")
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
        syncSectionCard(title: String(localized: "Status")) {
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

    private func ejectPortableVolume(_ vol: RemovableVolumeInfo) {
        guard !isSyncingPortable else { return }
        do {
            try portableSyncEngine.ejectVolume(at: vol.url)
            refreshRemovableVolumes()
            appendActivity(
                kind: .portableFolder,
                title: String(localized: "Ejected \(vol.name)"),
                detail: String(localized: "Safe to disconnect."),
                isError: false
            )
            appState.showToast(String(localized: "Ejected Safely"), detail: vol.name)
        } catch {
            let formatted = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not eject drive. Make sure no files are in use."))
            appendActivity(
                kind: .portableFolder,
                title: String(localized: "Eject failed"),
                detail: formatted,
                isError: true
            )
            appState.showToast(String(localized: "Eject Failed"), detail: formatted, isError: true)
        }
    }

    private func portableSyncDisabledReason(targetURL: URL?) -> String? {
        if isSyncingPortable { return String(localized: "Sync is already in progress.") }
        if targetURL == nil { return String(localized: "Choose a destination drive or folder first.") }
        if !targetExistsOnDisk { return String(localized: "Destination drive or folder is currently disconnected.") }
        if appState.allTracks.isEmpty { return String(localized: "Add tracks to your library before syncing.") }
        if currentPortablePlan?.exceedsCapacity == true { return String(localized: "Not enough free space on destination drive for this selection.") }
        if !portableSyncEntireLibrary && selectedPortablePlaylistIDs.isEmpty {
            return String(localized: "Select at least one playlist or enable Sync entire library.")
        }
        return nil
    }

    private func releaseActiveScopedPortableURL() {
        if let active = activeScopedPortableURL {
            active.stopAccessingSecurityScopedResource()
            activeScopedPortableURL = nil
        }
    }

    private func persistRefreshedBookmark(_ bookmarkData: Data, for deviceID: UUID) {
        var updatedList = activeDevices
        if let idx = updatedList.firstIndex(where: { $0.id == deviceID }) {
            updatedList[idx].bookmarkData = bookmarkData
            pairedDevices = updatedList
            onPairedDevicesChanged?(updatedList)
        }
    }

    private func hydratePortableProfile(from device: PairedDeviceDescriptor) {
        isHydratingDeviceProfile = true
        defer { isHydratingDeviceProfile = false }

        releaseActiveScopedPortableURL()
        let resolved = device.resolveAccessibleURL()
        if let resolved, resolved.needsStopAccess {
            activeScopedPortableURL = resolved.url
        }
        if let refreshed = resolved?.refreshedBookmarkData {
            persistRefreshedBookmark(refreshed, for: device.id)
        }
        let resolvedURL = resolved?.url ?? device.mountURL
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
        panel.prompt = String(localized: "Select Target")
        panel.message = String(localized: "Choose a portable player, SD card, USB drive, car drive, Rockbox iPod, or sync folder.")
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
        // While a large library reloads, the track list is empty for a moment. A plan made then would treat every
        // file on the device as removed.
        guard !appState.allTracks.isEmpty else {
            appState.showToast(String(localized: "Library Still Loading"), detail: String(localized: "Try the sync again in a moment."), isError: true)
            return
        }
        let profile = currentPortableProfile(for: fallbackURL, id: device.portableProfile?.id ?? device.id)
        let (tracks, playlists) = selectedTracksAndPlaylistsForPortableSync()
        guard appState.beginDeviceSyncOperation() else { return }
        isSyncingPortable = true
        portableProgressText = String(localized: "Preparing sync…")
        let engine = portableSyncEngine

        portableSyncTask?.cancel()
        portableSyncTask = Task {
            defer {
                Task { @MainActor in
                    appState.endDeviceSyncOperation()
                }
            }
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
                        self.appendActivity(kind: .portableFolder, title: String(localized: "Sync skipped"), detail: String(localized: "Not enough free space on destination drive."), isError: true)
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
                    let detail = String(localized: "\(report.copiedCount) copied · \(report.transcodedCount) transcoded · \(report.skippedCount) unchanged · \(countText(report.playlistsWritten, "playlist"))")
                    for warning in report.warnings.prefix(6).reversed() {
                        appendActivity(kind: .portableFolder, title: String(localized: "Details"), detail: warning, isError: report.failedCount > 0)
                    }
                    if report.wasCancelled {
                        appendActivity(kind: .portableFolder, title: String(localized: "Sync cancelled"), detail: detail, isError: false)
                        appState.showToast(String(localized: "Portable Sync Cancelled"), detail: detail)
                    } else if report.failedCount > 0 {
                        let problems = countText(report.failedCount, "problem")
                        appendActivity(kind: .portableFolder, title: String(localized: "Finished with \(problems)"), detail: detail, isError: true)
                        appState.showToast(String(localized: "Portable Sync Finished with \(problems)"), detail: report.warnings.first ?? detail, isError: true)
                    } else {
                        appendActivity(kind: .portableFolder, title: String(localized: "Synced \(url.lastPathComponent)"), detail: detail, isError: false)
                        appState.showToast(String(localized: "Portable Sync Complete"), detail: detail)
                    }
                    schedulePortablePlanRecompute(immediate: true)
                }
            } catch {
                await MainActor.run {
                    isSyncingPortable = false
                    portableProgressText = nil
                    portableSyncTask = nil
                    let formatted = UserFacingErrorFormatter.format(error, fallback: String(localized: "Portable sync failed."))
                    appendActivity(kind: .portableFolder, title: String(localized: "Sync failed"), detail: formatted, isError: true)
                    appState.showToast(String(localized: "Portable Sync Failed"), detail: formatted, isError: true)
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
                            .foregroundStyle(entry.isError ? palette.criticalTextColor : palette.ink)
                            .frame(width: 16)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title)
                                .font(SKTokens.bodyFont(textSize, weight: .medium))
                                .foregroundStyle(palette.ink)
                            Text(entry.detail)
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(entry.isError ? palette.criticalTextColor : palette.secondaryInk)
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

    // MARK: - Add Sync Target Sheet (Your iPhone + Portable & Folder Sync)

    private var addDeviceSheet: some View {
        VStack(alignment: .leading, spacing: SKTokens.space16) {
            Text("Add Sync Target")
                .font(.system(size: textSize.bodyFontSize + 4, weight: .semibold))
                .foregroundStyle(palette.ink)

            Text("Sync directly with SonoKeep on your iPhone or iPad over local Wi-Fi, or choose a portable drive or folder. Android companion sync is coming soon.")
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: SKTokens.space8) {
                Text("WI-FI SYNC")
                    .font(SKTokens.monoCaption(textSize, weight: .semibold))
                    .foregroundStyle(palette.tertiaryInk)

                addDeviceOptionRow(
                    kind: .iphoneCompanion,
                    title: String(localized: "iPhone & iPad"),
                    subtitle: String(localized: "Encrypted local Wi-Fi sync for iPhone and iPad with selective scope and optional AAC 256.")
                ) {
                    showAddDeviceSheet = false
                    openYourIPhoneTarget()
                }
            }

            hairlineDivider

            VStack(alignment: .leading, spacing: SKTokens.space8) {
                Text("PORTABLE DRIVE OR FOLDER")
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
                .tint(palette.buttonTint)
            }
        }
        .padding(SKTokens.space24)
        .frame(width: 460)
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

    // MARK: - Actions & Engine Wiring

    private func openYourIPhoneTarget() {
        if let existing = activeDevices.first(where: { $0.kind == .iphoneCompanion }) {
            selectedDeviceID = existing.id
            appState.destination = .device(existing.id)
            return
        }
        let descriptor = PairedDeviceDescriptor(
            name: String(localized: "iPhone & iPad"),
            kind: .iphoneCompanion,
            mountURL: nil,
            isConnected: true
        )
        addDevice(descriptor)
        appState.destination = .device(descriptor.id)
    }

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
        panel.prompt = String(localized: "Export Package")
        panel.message = String(localized: "Choose a destination folder or USB drive for the Companion sync package.")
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

                    let detail = String(localized: "\(report.tracksTransferredCount) exported · \(report.tracksSkippedUnchangedCount) unchanged · \(verification.verifiedArtworkPayloadCount) artworks verified")
                    appendActivity(
                        kind: .iphoneCompanion,
                        title: verification.isValid ? String(localized: "Sync package exported and verified") : String(localized: "Sync package exported with warnings"),
                        detail: detail,
                        isError: !verification.isValid
                    )
                    appState.showToast(String(localized: "Companion Sync Exported"), detail: detail)
                }
            } catch {
                await MainActor.run {
                    isExportingCompanion = false
                    let formatted = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not export companion sync package."))
                    appendActivity(
                        kind: .iphoneCompanion,
                        title: String(localized: "Export failed"),
                        detail: formatted,
                        isError: true
                    )
                    appState.showToast(String(localized: "Companion Export Failed"), detail: formatted, isError: true)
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
        panel.prompt = String(localized: "Select iPod Volume")
        panel.message = String(localized: "Select the root folder of a mounted iPod Classic containing iPod_Control.")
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
                title: String(localized: "Not an iPod Classic volume"),
                detail: String(localized: "Expected iPod_Control/iTunes/iTunesDB inside \(url.lastPathComponent)."),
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
        let base = String(localized: "Plan: +\(plan.tracksToAdd.count) add · ~\(plan.tracksToUpdateMetadata.count) update · -\(plan.tracksToRemove.count) remove")
        if !plan.hasSufficientSpace {
            return String(localized: "\(base) · insufficient free space")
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

        guard appState.beginDeviceSyncOperation() else { return }
        isSyncingIPod = true
        let engine = ipodEngine
        Task {
            defer {
                Task { @MainActor in
                    appState.endDeviceSyncOperation()
                }
            }
            do {
                let report = try await engine.executeSync(
                    tracks: tracks,
                    playlists: playlists,
                    volumeURL: volume.volumeURL,
                    options: options
                )
                await MainActor.run {
                    isSyncingIPod = false
                    let detail = String(localized: "\(report.tracksAddedCount) added · \(report.tracksUpdatedCount) updated · \(report.tracksRemovedCount) removed · \(report.totalTracksInDatabase) total on iPod")
                    appendActivity(
                        kind: .ipodClassic,
                        title: String(localized: "Synced \(deviceName)"),
                        detail: detail,
                        isError: false
                    )
                    refreshMountedIPods(autoRegister: false)
                    appState.showToast(String(localized: "iPod Sync Complete"), detail: detail)
                }
            } catch {
                await MainActor.run {
                    isSyncingIPod = false
                    let formatted = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not sync iPod."))
                    appendActivity(
                        kind: .ipodClassic,
                        title: String(localized: "Sync failed"),
                        detail: formatted,
                        isError: true
                    )
                    appState.showToast(String(localized: "iPod Sync Failed"), detail: formatted, isError: true)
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
                title: String(localized: "Ejected \(volume.name)"),
                detail: String(localized: "Safe to disconnect from USB."),
                isError: false
            )
            appState.showToast(String(localized: "Ejected Safely"), detail: volume.name)
        } catch {
            let formatted = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not eject iPod."))
            appendActivity(
                kind: .ipodClassic,
                title: String(localized: "Eject failed"),
                detail: formatted,
                isError: true
            )
            appState.showToast(String(localized: "Eject Failed"), detail: formatted, isError: true)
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
            appState.showToast(String(localized: "Brimdrop Transfer Failed"), detail: record.detail, isError: true)
        } else {
            appState.showToast(String(localized: "Brimdrop Transfer Ready"), detail: "\(record.albumTitle) → \(device.name)")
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
                legendDot(color: palette.chartStep(0), label: String(localized: "Music"), bytes: breakdown.musicBytes)
                legendDot(color: palette.chartStep(2), label: String(localized: "Other"), bytes: breakdown.otherBytes)
                legendDot(color: palette.chartStep(4), label: String(localized: "Free"), bytes: breakdown.freeBytes)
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

// MARK: - Your iPhone & iPad Wi-Fi Sync View

private struct YourIPhoneSyncPageView: View {
    private enum ScopeTab: String, CaseIterable, Identifiable {
        case albums = "Albums"
        case artists = "Artists"
        case playlists = "Playlists"
        case smartPlaylists = "Smart Playlists"
        var id: String { rawValue }
    }

    private struct ArtistScopeRow: Identifiable, Hashable {
        let id: String
        let name: String
        let trackCount: Int
    }

    private static let quickCountChoices: [Int] = [25, 50, 100, 250, 500]

    @EnvironmentObject private var appState: AppState
    @ObservedObject var controller: MacIPhoneSyncController

    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var scopeTab: ScopeTab = .albums
    @State private var albumSearch: String = ""
    @State private var artistSearch: String = ""
    @State private var travelVaultAlbumSearch: String = ""
    @State private var travelVaultTracksCache: [Track] = []
    @State private var draftTravelVaultBudgetGB: Double? = nil
    @State private var isDraggingTravelVaultBudget: Bool = false
    @State private var cachedTravelVaultPlan: TravelVaultPlan? = nil
    @State private var groupedAlbums: [GroupedAlbum] = []
    @State private var artistRows: [ArtistScopeRow] = []
    @State private var isLoadingLibraryIndex: Bool = false
    @State private var peerPendingUnpair: SyncPeerRecord?

    var body: some View {
        VStack(alignment: .leading, spacing: SKTokens.space16) {
            pairingAndStatusSection
            pairedDevicesSection
            scopePickerSection
            travelVaultBudgetSection
            activitySection
        }
        .task {
            await controller.activateForYourIPhoneScreen()
            await loadScopeCatalog()
        }
        .onChange(of: appState.libraryDataRevision) { _, _ in
            Task {
                await loadScopeCatalog()
                if let peer = controller.selectedPeer {
                    await controller.refreshScopeSummary(for: peer)
                }
            }
        }
        .onChange(of: controller.selectedPeerID) { _, _ in
            if let peer = controller.selectedPeer {
                Task { await controller.refreshScopeSummary(for: peer) }
            }
        }
        .confirmationDialog(
            "Unpair \(peerPendingUnpair?.displayName ?? "Device")?",
            isPresented: Binding(
                get: { peerPendingUnpair != nil },
                set: { if !$0 { peerPendingUnpair = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let peer = peerPendingUnpair {
                Button("Unpair Device", role: .destructive) {
                    peerPendingUnpair = nil
                    Task { await controller.unpairPeer(peerID: peer.peerID) }
                }
                Button("Cancel", role: .cancel) {
                    peerPendingUnpair = nil
                }
            }
        } message: {
            Text("This removes the pairing key from your Mac Keychain. Music already synced to your device is not deleted.")
        }
    }

    // MARK: - Section 1: Pairing & Status

    private var pairingAndStatusSection: some View {
        sectionCard(title: String(localized: "Pairing")) {
            VStack(alignment: .leading, spacing: SKTokens.space12) {
                HStack(alignment: .center, spacing: SKTokens.space12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: SKTokens.space8) {
                            Image(systemName: controller.isServerRunning ? "checkmark.circle" : "wifi.slash")
                                .font(SKTokens.bodyFont(textSize, weight: .medium))
                                .foregroundStyle(controller.isServerRunning ? palette.ink : palette.secondaryInk)
                            Text(controller.isServerRunning
                                ? "Wi-Fi Sync ready on local network"
                                : (controller.pairedPeers.isEmpty ? "Wi-Fi Sync starts when you pair a device" : "Wi-Fi Sync offline"))
                                .font(SKTokens.bodyFont(textSize, weight: .medium))
                                .foregroundStyle(palette.ink)
                        }
                        Text("Encrypted directly over local Wi-Fi or peer-to-peer Wi-Fi. No cloud account required.")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }

                    Spacer(minLength: SKTokens.space8)

                    if controller.activePairingSession == nil {
                        Button("Pair iPhone or iPad") {
                            Task { await controller.startPairingSession() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.regular)
                    } else {
                        Button("New Code") {
                            Task { await controller.startPairingSession() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("Cancel") {
                            Task { await controller.cancelPairingSession() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                if let session = controller.activePairingSession {
                    hairlineDivider

                    HStack(alignment: .center, spacing: SKTokens.space24) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("SINGLE-USE PAIRING CODE")
                                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                                .foregroundStyle(palette.tertiaryInk)

                            Text(SyncHubFormatters.formattedPIN(session.code))
                                .font(.system(size: 32, weight: .semibold, design: .monospaced))
                                .foregroundStyle(palette.ink)
                                .monospacedDigit()
                                .textSelection(.enabled)
                                .accessibilityLabel("Pairing code \(session.code)")
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Expires in \(formattedCountdown(controller.pairingSecondsRemaining))")
                                .font(SKTokens.monoCaption(textSize, weight: .medium))
                                .foregroundStyle(controller.pairingSecondsRemaining <= 30 ? palette.criticalTextColor : palette.secondaryInk)
                                .monospacedDigit()

                            Text("Open SonoKeep on your iPhone or iPad, choose From Your Mac (or Settings → Mac Sync → Pair with Mac), and enter this code.")
                                .font(SKTokens.bodyFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 0)
                    }
                    .padding(SKTokens.space12)
                    .background(
                        RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                            .fill(palette.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                            .stroke(
                                palette.hairline,
                                lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                            )
                    )
                }

                if let err = controller.statusError, !err.isEmpty {
                    Text(err)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.criticalTextColor)
                }
            }
        }
    }

    // MARK: - Section 2: Paired Devices

    private var pairedDevicesSection: some View {
        sectionCard(title: String(localized: "Paired Devices")) {
            if controller.pairedPeers.isEmpty {
                Text("No paired iPhone or iPad yet. Select Pair iPhone or iPad above to display a single-use 6-digit code.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(controller.pairedPeers.enumerated()), id: \.element.id) { idx, peer in
                        pairedPeerRow(peer)
                        if idx < controller.pairedPeers.count - 1 {
                            hairlineDivider
                        }
                    }
                }
            }
        }
    }

    private func pairedPeerRow(_ peer: SyncPeerRecord) -> some View {
        let isSelected = controller.selectedPeer?.peerID == peer.peerID
        let isSyncingThisPeer = controller.telemetry.isSyncing && controller.telemetry.activePeerID == peer.peerID
        let isInRange = controller.telemetry.connectedPeerIDs.contains(peer.peerID)
        let statusText: String = isSyncingThisPeer ? String(localized: "Syncing") : (isInRange ? String(localized: "In range") : String(localized: "Ready on Wi-Fi"))
        let lastSyncText: String = peer.lastSyncAt.map { String(localized: "Last sync \(SyncHubFormatters.relativeTimestamp($0))") } ?? String(localized: "Not synced yet")
        let symbol = peer.deviceModel.localizedCaseInsensitiveContains("ipad") ? "ipad" : "iphone"

        return VStack(alignment: .leading, spacing: SKTokens.space8) {
            HStack(alignment: .center, spacing: SKTokens.space12) {
                Button {
                    controller.selectedPeerID = peer.peerID
                } label: {
                    HStack(spacing: SKTokens.space12) {
                        Image(systemName: symbol)
                            .font(.system(size: textSize.bodyFontSize + 3, weight: .regular))
                            .foregroundStyle(isSelected ? palette.ink : palette.secondaryInk)
                            .frame(width: 22)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: SKTokens.space8) {
                                Text(peer.displayName)
                                    .font(SKTokens.bodyFont(textSize, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(palette.ink)
                                if !peer.deviceModel.isEmpty {
                                    Text(peer.deviceModel)
                                        .font(SKTokens.monoCaption(textSize))
                                        .foregroundStyle(palette.tertiaryInk)
                                }
                            }
                            HStack(spacing: SKTokens.space8) {
                                Text(statusText)
                                    .font(SKTokens.captionFont(textSize, weight: isInRange || isSyncingThisPeer ? .medium : .regular))
                                    .foregroundStyle(isInRange || isSyncingThisPeer ? palette.ink : palette.secondaryInk)
                                Text("·")
                                    .foregroundStyle(palette.tertiaryInk)
                                Text(lastSyncText)
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: SKTokens.space8)

                if isSyncingThisPeer {
                    Button("Cancel") {
                        Task {
                            await controller.stopServer()
                            await controller.startServerIfNeeded()
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Cancel active Wi-Fi sync transfer")
                }

                Button("Sync Now") {
                    controller.selectedPeerID = peer.peerID
                    Task { await controller.triggerSyncNow(forPeerID: peer.peerID) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isSyncingThisPeer)

                Button("Unpair", role: .destructive) {
                    peerPendingUnpair = peer
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if isSyncingThisPeer {
                VStack(alignment: .leading, spacing: 4) {
                    let total = max(1, controller.telemetry.totalTracks)
                    let completed = min(total, controller.telemetry.completedTracks)
                    ProgressView(value: Double(completed), total: Double(total))
                        .progressViewStyle(.linear)
                        .tint(palette.accent)

                    HStack(spacing: SKTokens.space8) {
                        if let title = controller.telemetry.currentTrackTitle, !title.isEmpty {
                            Text(title)
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                        }
                        Spacer(minLength: SKTokens.space8)
                        Text("\(completed)/\(countText(total, "track"))")
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .monospacedDigit()
                        if controller.telemetry.bytesPerSecond > 0 {
                            let mbps = controller.telemetry.bytesPerSecond / (1024.0 * 1024.0)
                            Text(String(format: "· %.1f MB/s", mbps))
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.ink)
                                .monospacedDigit()
                        }
                    }
                }
                .padding(.leading, 34)
            }

            if controller.telemetry.storageFullPeerID == peer.peerID,
               let notice = controller.telemetry.storageFullNotice {
                Text("Device storage is full. Need \(SyncHubFormatters.bytes(notice.shortfallBytes)) more space or a smaller sync scope.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.criticalTextColor)
                    .padding(.leading, 34)
            }
        }
        .padding(.vertical, SKTokens.space8)
        .padding(.horizontal, SKTokens.space8)
        .background(
            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                .fill(isSelected ? palette.surface : Color.clear)
        )
    }

    // MARK: - Section 3: What to Sync (Scope Picker)

    private var scopePickerSection: some View {
        sectionCard(title: String(localized: "What to Sync")) {
            if let peer = controller.selectedPeer {
                let scopeBinding = Binding<SyncScopeConfiguration>(
                    get: { controller.pairedPeers.first(where: { $0.peerID == peer.peerID })?.scope ?? peer.scope },
                    set: { newScope in controller.updateScope(newScope, forPeerID: peer.peerID) }
                )
                let scope = scopeBinding.wrappedValue
                let summary = controller.scopeSummaryByPeerID[peer.peerID]

                VStack(alignment: .leading, spacing: SKTokens.space12) {
                    HStack(spacing: SKTokens.space8) {
                        Text("Syncing to \(peer.displayName)")
                            .font(SKTokens.bodyFont(textSize, weight: .medium))
                            .foregroundStyle(palette.ink)
                        Spacer()
                        if controller.isEstimatingScope && summary == nil {
                            ProgressView().controlSize(.small)
                        } else if let summary {
                            let trackWord = summary.matchedTrackCount == 1 ? "track" : "tracks"
                            Text("\(SyncHubFormatters.groupedCount(summary.matchedTrackCount)) \(trackWord) · Estimated \(SyncHubFormatters.bytes(summary.estimatedTransferBytes))")
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.secondaryInk)
                                .monospacedDigit()
                        }
                    }

                    if let skippedNote = summary?.skippedUnsupportedSummary {
                        Text(skippedNote)
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }

                    Toggle(
                        "Sync entire library",
                        isOn: Binding(
                            get: { scope.syncEntireLibrary },
                            set: { enabled in
                                var next = scope
                                next.syncEntireLibrary = enabled
                                scopeBinding.wrappedValue = next
                            }
                        )
                    )
                    .toggleStyle(.checkbox)
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.ink)

                    if !scope.syncEntireLibrary {
                        selectiveCatalogPickers(scope: scope, binding: scopeBinding)
                        hairlineDivider
                        smartDynamicCounters(scope: scope, binding: scopeBinding)
                    }

                    hairlineDivider

                    // Space limit picker
                    HStack(alignment: .center, spacing: SKTokens.space12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Space limit")
                                .font(SKTokens.bodyFont(textSize))
                                .foregroundStyle(palette.ink)
                            Text("Caps total synced audio size on this device.")
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                        }
                        Spacer()
                        Picker(
                            "Space limit",
                            selection: Binding<MacSyncSpaceLimitPreset>(
                                get: { MacSyncSpaceLimitPreset.from(bytes: scope.spaceLimitBytes) },
                                set: { preset in
                                    var next = scope
                                    next.spaceLimitBytes = preset.bytes
                                    scopeBinding.wrappedValue = next
                                }
                            )
                        ) {
                            ForEach(MacSyncSpaceLimitPreset.cases(including: scope.spaceLimitBytes)) { preset in
                                Text(preset.displayName).tag(preset)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 160)
                    }

                    hairlineDivider

                    // Save space (AAC 256) toggle
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle(
                            "Convert lossless to AAC 256 for this device",
                            isOn: Binding(
                                get: { scope.saveSpaceTranscodeAAC256 },
                                set: { enabled in
                                    var next = scope
                                    next.saveSpaceTranscodeAAC256 = enabled
                                    scopeBinding.wrappedValue = next
                                }
                            )
                        )
                        .toggleStyle(.checkbox)
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.ink)

                        HStack(alignment: .center, spacing: SKTokens.space8) {
                            Text("Originals on your Mac stay untouched. Converted AAC 256 files are cached for faster future syncs.")
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)

                            Spacer(minLength: SKTokens.space8)

                            if controller.transcodeCacheBytes > 0 {
                                Text("Cache: \(SyncHubFormatters.bytes(controller.transcodeCacheBytes))")
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(palette.tertiaryInk)
                                    .monospacedDigit()
                                Button("Clear Cache") {
                                    Task { await controller.clearTranscodeCache() }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.leading, 20)
                    }

                    hairlineDivider

                    // Honest Tag Write Policy disclosure
                    HStack(spacing: SKTokens.space8) {
                        Image(systemName: appState.preferences.tagWritePolicy == .neverModifyFiles ? "lock" : "pencil.and.outline")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.tertiaryInk)
                        Text(
                            appState.preferences.tagWritePolicy == .neverModifyFiles
                                ? "Library Only is active: tag edits from your iPhone or iPad update SonoKeep only and never modify audio files on disk."
                                : "Safe Tag Writing is active: tag edits from your iPhone or iPad write atomically with undo snapshots."
                        )
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                Text("Pair an iPhone or iPad above to choose albums, artists, playlists, smart playlists, space limits, and AAC 256 options.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func selectiveCatalogPickers(
        scope: SyncScopeConfiguration,
        binding: Binding<SyncScopeConfiguration>
    ) -> some View {
        VStack(alignment: .leading, spacing: SKTokens.space12) {
            Picker("Scope category", selection: $scopeTab) {
                ForEach(ScopeTab.allCases) { tab in
                    Text(scopeTabLabel(tab, scope: scope)).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch scopeTab {
            case .albums:
                albumsSelectorList(scope: scope, binding: binding)
            case .artists:
                artistsSelectorList(scope: scope, binding: binding)
            case .playlists:
                playlistsSelectorList(scope: scope, binding: binding)
            case .smartPlaylists:
                smartPlaylistsSelectorList(scope: scope, binding: binding)
            }
        }
    }

    private func scopeTabLabel(_ tab: ScopeTab, scope: SyncScopeConfiguration) -> String {
        switch tab {
        case .albums:
            return scope.albumKeys.isEmpty ? String(localized: "Albums") : String(localized: "Albums (\(scope.albumKeys.count))")
        case .artists:
            return scope.artistNames.isEmpty ? String(localized: "Artists") : String(localized: "Artists (\(scope.artistNames.count))")
        case .playlists:
            return scope.manualPlaylistIDs.isEmpty ? String(localized: "Playlists") : String(localized: "Playlists (\(scope.manualPlaylistIDs.count))")
        case .smartPlaylists:
            return scope.smartPlaylistIDs.isEmpty ? String(localized: "Smart Playlists") : String(localized: "Smart Playlists (\(scope.smartPlaylistIDs.count))")
        }
    }

    private func albumsSelectorList(
        scope: SyncScopeConfiguration,
        binding: Binding<SyncScopeConfiguration>
    ) -> some View {
        let query = albumSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = query.isEmpty ? groupedAlbums : groupedAlbums.filter {
            $0.title.lowercased().contains(query) || $0.albumArtist.lowercased().contains(query)
        }

        return VStack(alignment: .leading, spacing: SKTokens.space8) {
            HStack(spacing: SKTokens.space8) {
                TextField("Filter albums…", text: $albumSearch)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                if !scope.albumKeys.isEmpty {
                    Button("Clear") {
                        var next = scope
                        next.albumKeys.removeAll()
                        binding.wrappedValue = next
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if isLoadingLibraryIndex && groupedAlbums.isEmpty {
                ProgressView().controlSize(.small)
            } else if filtered.isEmpty {
                Text("No matching albums.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(filtered) { album in
                            let selected = scope.albumKeys.contains(album.id)
                            Toggle(isOn: Binding(
                                get: { selected },
                                set: { checked in
                                    var next = scope
                                    if checked { next.albumKeys.insert(album.id) }
                                    else { next.albumKeys.remove(album.id) }
                                    binding.wrappedValue = next
                                }
                            )) {
                                HStack(spacing: SKTokens.space8) {
                                    Text(album.title)
                                        .font(SKTokens.bodyFont(textSize))
                                        .foregroundStyle(palette.ink)
                                        .lineLimit(1)
                                    Text(album.albumArtist)
                                        .font(SKTokens.captionFont(textSize))
                                        .foregroundStyle(palette.secondaryInk)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(countText(album.trackCount, "track"))
                                        .font(SKTokens.monoCaption(textSize))
                                        .foregroundStyle(palette.tertiaryInk)
                                        .monospacedDigit()
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 190)
            }
        }
    }

    private func artistsSelectorList(
        scope: SyncScopeConfiguration,
        binding: Binding<SyncScopeConfiguration>
    ) -> some View {
        let query = artistSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = query.isEmpty ? artistRows : artistRows.filter {
            $0.name.lowercased().contains(query)
        }

        return VStack(alignment: .leading, spacing: SKTokens.space8) {
            HStack(spacing: SKTokens.space8) {
                TextField("Filter artists…", text: $artistSearch)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                if !scope.artistNames.isEmpty {
                    Button("Clear") {
                        var next = scope
                        next.artistNames.removeAll()
                        binding.wrappedValue = next
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if isLoadingLibraryIndex && artistRows.isEmpty {
                ProgressView().controlSize(.small)
            } else if filtered.isEmpty {
                Text("No matching artists.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(filtered) { row in
                            let selected = scope.artistNames.contains(row.name)
                            Toggle(isOn: Binding(
                                get: { selected },
                                set: { checked in
                                    var next = scope
                                    if checked { next.artistNames.insert(row.name) }
                                    else { next.artistNames.remove(row.name) }
                                    binding.wrappedValue = next
                                }
                            )) {
                                HStack {
                                    Text(row.name)
                                        .font(SKTokens.bodyFont(textSize))
                                        .foregroundStyle(palette.ink)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(countText(row.trackCount, "track"))
                                        .font(SKTokens.monoCaption(textSize))
                                        .foregroundStyle(palette.tertiaryInk)
                                        .monospacedDigit()
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 190)
            }
        }
    }

    private func playlistsSelectorList(
        scope: SyncScopeConfiguration,
        binding: Binding<SyncScopeConfiguration>
    ) -> some View {
        Group {
            if appState.manualPlaylists.isEmpty {
                Text("No playlists created yet.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(appState.manualPlaylists) { playlist in
                            let selected = scope.manualPlaylistIDs.contains(playlist.id)
                            Toggle(isOn: Binding(
                                get: { selected },
                                set: { checked in
                                    var next = scope
                                    if checked { next.manualPlaylistIDs.insert(playlist.id) }
                                    else { next.manualPlaylistIDs.remove(playlist.id) }
                                    binding.wrappedValue = next
                                }
                            )) {
                                HStack {
                                    Text(playlist.name)
                                        .font(SKTokens.bodyFont(textSize))
                                        .foregroundStyle(palette.ink)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(countText(playlist.trackIDs.count, "track"))
                                        .font(SKTokens.monoCaption(textSize))
                                        .foregroundStyle(palette.tertiaryInk)
                                        .monospacedDigit()
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 190)
            }
        }
    }

    private func smartPlaylistsSelectorList(
        scope: SyncScopeConfiguration,
        binding: Binding<SyncScopeConfiguration>
    ) -> some View {
        Group {
            if appState.smartPlaylists.isEmpty {
                Text("No smart playlists created yet.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(appState.smartPlaylists) { sp in
                            let selected = scope.smartPlaylistIDs.contains(sp.id)
                            Toggle(isOn: Binding(
                                get: { selected },
                                set: { checked in
                                    var next = scope
                                    if checked { next.smartPlaylistIDs.insert(sp.id) }
                                    else { next.smartPlaylistIDs.remove(sp.id) }
                                    binding.wrappedValue = next
                                }
                            )) {
                                HStack(spacing: SKTokens.space8) {
                                    Image(systemName: "gearshape")
                                        .font(SKTokens.captionFont(textSize))
                                        .foregroundStyle(palette.tertiaryInk)
                                    Text(sp.name)
                                        .font(SKTokens.bodyFont(textSize))
                                        .foregroundStyle(palette.ink)
                                        .lineLimit(1)
                                    Spacer()
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 190)
            }
        }
    }

    private func smartDynamicCounters(
        scope: SyncScopeConfiguration,
        binding: Binding<SyncScopeConfiguration>
    ) -> some View {
        VStack(alignment: .leading, spacing: SKTokens.space8) {
            HStack {
                Toggle(
                    "Most Played",
                    isOn: Binding(
                        get: { (scope.includeMostPlayedCount ?? 0) > 0 },
                        set: { enabled in
                            var next = scope
                            next.includeMostPlayedCount = enabled ? (scope.includeMostPlayedCount ?? 100) : nil
                            binding.wrappedValue = next
                        }
                    )
                )
                .toggleStyle(.checkbox)
                .font(SKTokens.bodyFont(textSize))
                .foregroundStyle(palette.ink)

                Spacer()

                if (scope.includeMostPlayedCount ?? 0) > 0 {
                    Picker(
                        "Most Played count",
                        selection: Binding<Int>(
                            get: { scope.includeMostPlayedCount ?? 100 },
                            set: { count in
                                var next = scope
                                next.includeMostPlayedCount = count
                                binding.wrappedValue = next
                            }
                        )
                    ) {
                        ForEach(Self.quickCountChoices, id: \.self) { count in
                            Text("Top \(count) tracks").tag(count)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 160)
                }
            }

            HStack {
                Toggle(
                    "Recently Added",
                    isOn: Binding(
                        get: { (scope.includeRecentlyAddedCount ?? 0) > 0 },
                        set: { enabled in
                            var next = scope
                            next.includeRecentlyAddedCount = enabled ? (scope.includeRecentlyAddedCount ?? 100) : nil
                            binding.wrappedValue = next
                        }
                    )
                )
                .toggleStyle(.checkbox)
                .font(SKTokens.bodyFont(textSize))
                .foregroundStyle(palette.ink)

                Spacer()

                if (scope.includeRecentlyAddedCount ?? 0) > 0 {
                    Picker(
                        "Recently Added count",
                        selection: Binding<Int>(
                            get: { scope.includeRecentlyAddedCount ?? 100 },
                            set: { count in
                                var next = scope
                                next.includeRecentlyAddedCount = count
                                binding.wrappedValue = next
                            }
                        )
                    ) {
                        ForEach(Self.quickCountChoices, id: \.self) { count in
                            Text("Latest \(count) tracks").tag(count)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 160)
                }
            }
        }
    }

    // MARK: - Section 3.5: Travel Vault Budget Planner (Wave N)

    private var travelVaultEffectiveTracks: [Track] {
        if !appState.allTracks.isEmpty {
            return appState.allTracks.filter { !$0.isOffline }
        }
        return travelVaultTracksCache
    }

    private var travelVaultBudgetSection: some View {
        let policy = appState.travelVaultPolicy
        let persistedBudgetGB = max(4.0, min(512.0, Double(policy.targetBudgetBytes) / 1_073_741_824.0))
        let budgetGB = draftTravelVaultBudgetGB ?? persistedBudgetGB
        var effectivePolicy = policy
        if let draftGB = draftTravelVaultBudgetGB {
            effectivePolicy.targetBudgetBytes = Int64(draftGB.rounded() * 1_073_741_824.0)
        }
        let plan = cachedTravelVaultPlan ?? TravelVaultPlan(
            pinnedLosslessTrackIDs: [],
            tailTranscodeTrackIDs: [],
            excludedTrackIDs: [],
            pinnedBytes: 0,
            estimatedTailBytes: 0,
            totalEstimatedBytes: 0,
            fitsBudget: true,
            shortfallBytes: 0
        )
        let budgetBytes = max(Int64(1), effectivePolicy.targetBudgetBytes)
        let pinnedFraction = min(1.0, Double(plan.pinnedBytes) / Double(budgetBytes))
        let tailFraction = min(max(0.0, 1.0 - pinnedFraction), Double(plan.estimatedTailBytes) / Double(budgetBytes))
        let isTravelVaultEnabled = policy.isEnabled

        let trimmedAlbumSearch = travelVaultAlbumSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let filteredAlbums: [GroupedAlbum] = {
            let q = trimmedAlbumSearch.lowercased()
            guard !q.isEmpty else { return Array(groupedAlbums.prefix(40)) }
            return groupedAlbums.filter {
                $0.title.lowercased().contains(q) || $0.albumArtist.lowercased().contains(q)
            }
        }()

        let planTaskKey = "\(effectivePolicy.isEnabled)|\(effectivePolicy.targetBudgetBytes)|\(effectivePolicy.tailTranscodeBitrateKbps)|\(effectivePolicy.pinnedAlbumKeys.count)|\(effectivePolicy.pinnedTrackIDs.count)|\(appState.libraryDataRevision)|\(travelVaultTracksCache.count)"

        return sectionCard(title: String(localized: "Travel Vault Budget Planner")) {
            VStack(alignment: .leading, spacing: SKTokens.space12) {
                HStack(alignment: .center, spacing: SKTokens.space12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Lossless Pins + Transcoded Tail")
                            .font(SKTokens.bodyFont(textSize, weight: .medium))
                            .foregroundStyle(palette.ink)
                        Text("Keep favorite albums bit-exact lossless on your portable device and fit the remaining library within a fixed GB cap.")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: SKTokens.space8)
                    Toggle(
                        "Enable Travel Vault Planner",
                        isOn: Binding(
                            get: { policy.isEnabled },
                            set: { enabled in
                                var next = policy
                                next.isEnabled = enabled
                                appState.updateTravelVaultPolicy(next)
                            }
                        )
                    )
                    .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                    .labelsHidden()
                    .accessibilityLabel("Enable Travel Vault Budget Planner")
                }

                hairlineDivider

                VStack(alignment: .leading, spacing: SKTokens.space12) {
                    // Target GB slider + tail bitrate
                    HStack(alignment: .center, spacing: SKTokens.space16) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Target Storage Cap")
                                    .font(SKTokens.captionFont(textSize, weight: .medium))
                                    .foregroundStyle(palette.secondaryInk)
                                Spacer()
                                Text("\(Int(budgetGB.rounded())) GB")
                                    .font(SKTokens.monoCaption(textSize, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(palette.ink)
                            }
                            Slider(
                                value: Binding(
                                    get: { budgetGB },
                                    set: { gb in
                                        let snapped = gb.rounded()
                                        draftTravelVaultBudgetGB = snapped
                                        if !isDraggingTravelVaultBudget {
                                            commitTravelVaultBudgetDraft()
                                        }
                                    }
                                ),
                                in: 4...512,
                                step: 4,
                                onEditingChanged: { editing in
                                    isDraggingTravelVaultBudget = editing
                                    if !editing {
                                        commitTravelVaultBudgetDraft()
                                    }
                                }
                            )
                            .controlSize(.small)
                            .accessibilityLabel("Travel Vault storage budget in gigabytes")
                        }
                        .frame(maxWidth: .infinity)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Tail Bitrate")
                                .font(SKTokens.captionFont(textSize, weight: .medium))
                                .foregroundStyle(palette.secondaryInk)
                            Picker(
                                "Tail Transcode Bitrate",
                                selection: Binding(
                                    get: { policy.tailTranscodeBitrateKbps },
                                    set: { kbps in
                                        var next = policy
                                        next.tailTranscodeBitrateKbps = kbps
                                        appState.updateTravelVaultPolicy(next)
                                    }
                                )
                            ) {
                                Text("128k").tag(128)
                                Text("192k").tag(192)
                                Text("256k").tag(256)
                                Text("320k").tag(320)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 210)
                        }
                    }

                    // Visual storage budget bar
                    VStack(alignment: .leading, spacing: 6) {
                        GeometryReader { geo in
                            let w = max(1, geo.size.width)
                            let pinnedW = w * CGFloat(pinnedFraction)
                            let tailW = w * CGFloat(tailFraction)
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(palette.surface)
                                HStack(spacing: 0) {
                                    if pinnedW > 0 {
                                        Rectangle()
                                            .fill(plan.fitsBudget ? palette.ink : SKTokens.braunSignalOrange)
                                            .frame(width: pinnedW)
                                    }
                                    if tailW > 0 {
                                        Rectangle()
                                            .fill(palette.accent)
                                            .frame(width: tailW)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                            }
                            .overlay(
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .stroke(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
                            )
                        }
                        .frame(height: 10)

                        HStack(spacing: SKTokens.space16) {
                            travelVaultMetric(
                                label: String(localized: "Pinned Lossless"),
                                value: String(localized: "\(plan.pinnedLosslessTrackIDs.count) trk · \(SyncHubFormatters.bytes(plan.pinnedBytes))"),
                                tint: plan.fitsBudget ? palette.ink : SKTokens.braunSignalOrange
                            )
                            travelVaultMetric(
                                label: String(localized: "Transcoded Tail (\(policy.tailTranscodeBitrateKbps)k)"),
                                value: String(localized: "\(plan.tailTranscodeTrackIDs.count) trk · \(SyncHubFormatters.bytes(plan.estimatedTailBytes))"),
                                tint: palette.accentText
                            )
                            travelVaultMetric(
                                label: String(localized: "Excluded"),
                                value: String(localized: "\(plan.excludedTrackIDs.count) trk"),
                                tint: palette.secondaryInk
                            )
                            Spacer()
                            Text(
                                plan.fitsBudget
                                    ? "Fits (\(SyncHubFormatters.bytes(plan.totalEstimatedBytes)) / \(Int(budgetGB.rounded())) GB)"
                                    : "Shortfall \(SyncHubFormatters.bytes(plan.shortfallBytes))"
                            )
                            .font(SKTokens.monoCaption(textSize, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(plan.fitsBudget ? palette.ink : SKTokens.braunSignalOrange)
                        }
                    }

                    hairlineDivider

                    // Quick album pinning checklist
                    VStack(alignment: .leading, spacing: SKTokens.space8) {
                        HStack(spacing: SKTokens.space8) {
                            Text("Pin Lossless Albums (\(policy.pinnedAlbumKeys.count) pinned)")
                                .font(SKTokens.captionFont(textSize, weight: .semibold))
                                .foregroundStyle(palette.secondaryInk)
                            Spacer()
                            TextField("Filter albums to pin…", text: $travelVaultAlbumSearch)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                .frame(width: 200)
                            if !policy.pinnedAlbumKeys.isEmpty || !policy.pinnedTrackIDs.isEmpty {
                                Button("Clear Pins") {
                                    var next = policy
                                    next.pinnedAlbumKeys.removeAll()
                                    next.pinnedTrackIDs.removeAll()
                                    appState.updateTravelVaultPolicy(next)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        if filteredAlbums.isEmpty {
                            Text("No albums available to pin.")
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                        } else {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 4) {
                                    ForEach(filteredAlbums) { album in
                                        let canonicalKey = album.tracks.first.map { TravelVaultPlanner.canonicalAlbumKey(for: $0) }
                                            ?? "\(AlbumGrouper.normalizeGroupingToken(album.albumArtist))|\(AlbumGrouper.normalizeGroupingToken(album.title))"
                                        let isPinned = policy.pinnedAlbumKeys.contains(canonicalKey)
                                        Toggle(isOn: Binding(
                                            get: { isPinned },
                                            set: { checked in
                                                var next = policy
                                                if checked {
                                                    next.pinnedAlbumKeys.insert(canonicalKey)
                                                } else {
                                                    next.pinnedAlbumKeys.remove(canonicalKey)
                                                }
                                                appState.updateTravelVaultPolicy(next)
                                            }
                                        )) {
                                            HStack(spacing: SKTokens.space8) {
                                                Text(album.title)
                                                    .font(SKTokens.captionFont(textSize, weight: isPinned ? .semibold : .regular))
                                                    .foregroundStyle(palette.ink)
                                                    .lineLimit(1)
                                                Text("— \(album.albumArtist)")
                                                    .font(SKTokens.captionFont(textSize))
                                                    .foregroundStyle(palette.secondaryInk)
                                                    .lineLimit(1)
                                                Spacer()
                                                Text("\(album.trackCount) trk")
                                                    .font(SKTokens.monoCaption(textSize))
                                                    .foregroundStyle(palette.tertiaryInk)
                                                    .monospacedDigit()
                                            }
                                        }
                                        .toggleStyle(.checkbox)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                            .frame(maxHeight: 140)

                            if trimmedAlbumSearch.isEmpty && groupedAlbums.count > filteredAlbums.count {
                                Text("Showing \(filteredAlbums.count) of \(groupedAlbums.count) albums — filter to search all.")
                                    .font(.caption2)
                                    .foregroundStyle(palette.tertiaryInk)
                            }
                        }
                    }
                }
                .disabled(!isTravelVaultEnabled)
                .opacity(isTravelVaultEnabled ? 1.0 : 0.55)
            }
        }
        .task(id: policy.isEnabled) {
            if appState.allTracks.isEmpty && travelVaultTracksCache.isEmpty {
                let loaded = (try? await appState.database.fetchAllTracks()) ?? []
                travelVaultTracksCache = loaded.filter { !$0.isOffline }
            }
        }
        .task(id: planTaskKey) {
            if isDraggingTravelVaultBudget {
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard !Task.isCancelled else { return }
            }
            let tracks = travelVaultEffectiveTracks
            let policySnapshot = effectivePolicy
            let computed = await Task.detached(priority: .userInitiated) {
                TravelVaultPlanner.plan(tracks: tracks, policy: policySnapshot)
            }.value
            guard !Task.isCancelled else { return }
            cachedTravelVaultPlan = computed
        }
        .onDisappear {
            commitTravelVaultBudgetDraft()
        }
    }

    private func commitTravelVaultBudgetDraft() {
        guard let draftGB = draftTravelVaultBudgetGB else { return }
        draftTravelVaultBudgetGB = nil
        var next = appState.travelVaultPolicy
        next.targetBudgetBytes = Int64(draftGB.rounded() * 1_073_741_824.0)
        appState.updateTravelVaultPolicy(next)
    }

    private func travelVaultMetric(label: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(palette.tertiaryInk)
            Text(value)
                .font(SKTokens.monoCaption(textSize, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(tint)
        }
    }

    // MARK: - Section 4: Activity

    private var activitySection: some View {
        sectionCard(title: String(localized: "Activity")) {
            if controller.activityLog.isEmpty {
                Text("No Wi-Fi sync activity yet.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(controller.activityLog.prefix(10).enumerated()), id: \.element.id) { idx, entry in
                        HStack(alignment: .firstTextBaseline, spacing: SKTokens.space12) {
                            Image(systemName: entry.isError ? "xmark.circle" : "checkmark")
                                .font(SKTokens.captionFont(textSize, weight: .semibold))
                                .foregroundStyle(entry.isError ? palette.criticalTextColor : palette.ink)
                                .frame(width: 16)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title)
                                    .font(SKTokens.bodyFont(textSize, weight: .medium))
                                    .foregroundStyle(palette.ink)
                                Text(entry.detail)
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(entry.isError ? palette.criticalTextColor : palette.secondaryInk)
                            }

                            Spacer(minLength: SKTokens.space8)

                            Text(SyncHubFormatters.relativeTimestamp(entry.timestamp))
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                        }
                        .padding(.vertical, SKTokens.space8)

                        if idx < min(10, controller.activityLog.count) - 1 {
                            hairlineDivider
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func loadScopeCatalog() async {
        isLoadingLibraryIndex = true
        defer { isLoadingLibraryIndex = false }

        let albums: [GroupedAlbum]
        if !appState.allTracks.isEmpty {
            let snapshot = appState.allTracks.filter { !$0.isOffline }
            albums = await Task.detached(priority: .userInitiated) {
                AlbumGrouper.group(tracks: snapshot)
            }.value
        } else {
            albums = (try? await appState.database.fetchGroupedAlbums(includeOffline: false)) ?? []
        }

        var countsByNorm: [String: (display: String, count: Int)] = [:]
        for album in albums {
            let display = album.albumArtist
            let norm = AlbumGrouper.normalizeGroupingToken(display)
            guard !norm.isEmpty else { continue }
            if let existing = countsByNorm[norm] {
                countsByNorm[norm] = (existing.display, existing.count + album.trackCount)
            } else {
                countsByNorm[norm] = (display, album.trackCount)
            }
        }
        let rows = countsByNorm.values
            .map { ArtistScopeRow(id: AlbumGrouper.normalizeGroupingToken($0.display), name: $0.display, trackCount: $0.count) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        self.groupedAlbums = albums
        self.artistRows = rows
    }

    private func formattedCountdown(_ totalSeconds: Int) -> String {
        let safe = max(0, totalSeconds)
        let mins = safe / 60
        let secs = safe % 60
        return String(format: "%d:%02d", mins, secs)
    }

    private func sectionCard<Content: View>(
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
}
