import SwiftUI
import SonoKeepCore

// MARK: - Unified Settings State & Callbacks

/// Lightweight state snapshot passed into `MobileSettingsView` so Settings stays decoupled from
/// concrete Library, Playback, Import, and Sync controllers while exposing every live setting.
public struct MobileSettingsState: Sendable, Equatable {
    public var entitlement: SupporterEntitlement
    public var loudnessScanStatus: MobileLoudnessScanStatus
    public var activeRouteKind: AudioOutputRouteKind
    public var activeRouteName: String
    public var perRouteEQ: PerRouteEQStore
    public var sleepTimerStatusText: String

    // Import & Library
    public var isImporting: Bool
    public var importProgressText: String?
    public var lastImportSummary: String?
    public var lastRefusalMessage: String?
    public var isWiFiTransferRunning: Bool
    public var wifiTransferURL: String?

    // Mac Sync
    public var syncPhase: MobileSyncPhase
    public var pairedPeers: [SyncPeerRecord]
    public var lastSyncDate: Date?

    // Sample Album state
    public var hasSampleMusicImported: Bool

    // Storage
    public var storageUsage: MobileStorageUsage?

    // App version
    public var appVersion: String

    public init(
        entitlement: SupporterEntitlement = .free,
        loudnessScanStatus: MobileLoudnessScanStatus = .idle,
        activeRouteKind: AudioOutputRouteKind = .speaker,
        activeRouteName: String = "Speaker",
        perRouteEQ: PerRouteEQStore = PerRouteEQStore(),
        sleepTimerStatusText: String = "Off",
        isImporting: Bool = false,
        importProgressText: String? = nil,
        lastImportSummary: String? = nil,
        lastRefusalMessage: String? = nil,
        isWiFiTransferRunning: Bool = false,
        wifiTransferURL: String? = nil,
        syncPhase: MobileSyncPhase = .idle,
        pairedPeers: [SyncPeerRecord] = [],
        lastSyncDate: Date? = nil,
        hasSampleMusicImported: Bool = false,
        storageUsage: MobileStorageUsage? = nil,
        appVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.2.0"
    ) {
        self.entitlement = entitlement
        self.loudnessScanStatus = loudnessScanStatus
        self.activeRouteKind = activeRouteKind
        self.activeRouteName = activeRouteName
        self.perRouteEQ = perRouteEQ
        self.sleepTimerStatusText = sleepTimerStatusText
        self.isImporting = isImporting
        self.importProgressText = importProgressText
        self.lastImportSummary = lastImportSummary
        self.lastRefusalMessage = lastRefusalMessage
        self.isWiFiTransferRunning = isWiFiTransferRunning
        self.wifiTransferURL = wifiTransferURL
        self.syncPhase = syncPhase
        self.pairedPeers = pairedPeers
        self.lastSyncDate = lastSyncDate
        self.hasSampleMusicImported = hasSampleMusicImported
        self.storageUsage = storageUsage
        self.appVersion = appVersion
    }
}

public struct MobileSettingsActions {
    public var onOpenSupporter: () -> Void
    public var onSelectAppIcon: ((AlternateAppIcon) -> Void)?
    public var onStartLoudnessScan: () -> Void
    public var onStopLoudnessScan: () -> Void
    public var onOpenPerRouteEQ: () -> Void
    public var onOpenSleepTimer: () -> Void

    // Library & Import
    public var onOpenAddMusic: () -> Void
    public var onImportFromFiles: () -> Void
    public var onRescanLinkedFolders: () -> Void
    public var onOpenWiFiTransfer: () -> Void
    public var onImportFromAppleMusic: () -> Void
    public var onImportSampleMusic: () -> Void

    // Mac Sync
    public var onOpenMacSync: () -> Void
    public var onSyncNow: () -> Void
    public var onOpenSyncScope: () -> Void
    public var onSyncScopeDidChange: (SyncScopeConfiguration) -> Void

    // Storage
    public var onClearArtworkCache: (() async throws -> Void)?

    public init(
        onOpenSupporter: @escaping () -> Void = {},
        onSelectAppIcon: ((AlternateAppIcon) -> Void)? = nil,
        onStartLoudnessScan: @escaping () -> Void = {},
        onStopLoudnessScan: @escaping () -> Void = {},
        onOpenPerRouteEQ: @escaping () -> Void = {},
        onOpenSleepTimer: @escaping () -> Void = {},
        onOpenAddMusic: @escaping () -> Void = {},
        onImportFromFiles: @escaping () -> Void = {},
        onRescanLinkedFolders: @escaping () -> Void = {},
        onOpenWiFiTransfer: @escaping () -> Void = {},
        onImportFromAppleMusic: @escaping () -> Void = {},
        onImportSampleMusic: @escaping () -> Void = {},
        onOpenMacSync: @escaping () -> Void = {},
        onSyncNow: @escaping () -> Void = {},
        onOpenSyncScope: @escaping () -> Void = {},
        onSyncScopeDidChange: @escaping (SyncScopeConfiguration) -> Void = { _ in },
        onClearArtworkCache: (() async throws -> Void)? = nil
    ) {
        self.onOpenSupporter = onOpenSupporter
        self.onSelectAppIcon = onSelectAppIcon
        self.onStartLoudnessScan = onStartLoudnessScan
        self.onStopLoudnessScan = onStopLoudnessScan
        self.onOpenPerRouteEQ = onOpenPerRouteEQ
        self.onOpenSleepTimer = onOpenSleepTimer
        self.onOpenAddMusic = onOpenAddMusic
        self.onImportFromFiles = onImportFromFiles
        self.onRescanLinkedFolders = onRescanLinkedFolders
        self.onOpenWiFiTransfer = onOpenWiFiTransfer
        self.onImportFromAppleMusic = onImportFromAppleMusic
        self.onImportSampleMusic = onImportSampleMusic
        self.onOpenMacSync = onOpenMacSync
        self.onSyncNow = onSyncNow
        self.onOpenSyncScope = onOpenSyncScope
        self.onSyncScopeDidChange = onSyncScopeDidChange
        self.onClearArtworkCache = onClearArtworkCache
    }
}

// MARK: - Unified Mobile Settings View

/// Clean grouped native iOS/iPadOS Settings hub connecting Appearance, Playback, Library & Import,
/// Mac Sync, Storage & Privacy, and optional Supporter cosmetics.
public struct MobileSettingsView: View {
    @Binding public var cosmetics: CosmeticPreferences
    @Binding public var loudnessLevellingEnabled: Bool
    @Binding public var crossfadeEnabled: Bool
    @Binding public var crossfadeDurationSeconds: Double
    @Binding public var syncScope: SyncScopeConfiguration

    public let state: MobileSettingsState
    public let actions: MobileSettingsActions

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    public init(
        cosmetics: Binding<CosmeticPreferences>,
        loudnessLevellingEnabled: Binding<Bool>,
        crossfadeEnabled: Binding<Bool>,
        crossfadeDurationSeconds: Binding<Double>,
        syncScope: Binding<SyncScopeConfiguration>,
        state: MobileSettingsState = MobileSettingsState(),
        actions: MobileSettingsActions = MobileSettingsActions()
    ) {
        self._cosmetics = cosmetics
        self._loudnessLevellingEnabled = loudnessLevellingEnabled
        self._crossfadeEnabled = crossfadeEnabled
        self._crossfadeDurationSeconds = crossfadeDurationSeconds
        self._syncScope = syncScope
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        Form {
            appearanceAndPlaybackSection
            libraryAndImportSection
            macSyncSection
            storageAndPrivacySection
            supporterSection
            aboutSection
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
    }

    // MARK: - Section 1: Appearance & Playback

    private var appearanceAndPlaybackSection: some View {
        Section {
            NavigationLink {
                MobileAppearanceSettingsView(
                    cosmetics: $cosmetics,
                    entitlement: state.entitlement,
                    onOpenSupporter: actions.onOpenSupporter,
                    onSelectAppIcon: actions.onSelectAppIcon
                )
            } label: {
                HStack(spacing: MobileDesignTokens.space12) {
                    Label("Appearance", systemImage: "paintbrush")
                        .foregroundStyle(palette.primaryInk)
                    Spacer()
                    Text(palette.activeAccentDisplayName)
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk)
                }
            }
            .mobilePointerHover(.highlight)
            .accessibilityLabel("Appearance")
            .accessibilityValue("\(palette.activeThemeDisplayName) theme, \(palette.activeAccentDisplayName) accent")

            NavigationLink {
                MobilePlaybackSettingsView(
                    loudnessLevellingEnabled: $loudnessLevellingEnabled,
                    crossfadeEnabled: $crossfadeEnabled,
                    crossfadeDurationSeconds: $crossfadeDurationSeconds,
                    loudnessScanStatus: state.loudnessScanStatus,
                    activeRouteKind: state.activeRouteKind,
                    activeRouteName: state.activeRouteName,
                    perRouteEQ: state.perRouteEQ,
                    sleepTimerStatusText: state.sleepTimerStatusText,
                    onStartLoudnessScan: actions.onStartLoudnessScan,
                    onStopLoudnessScan: actions.onStopLoudnessScan,
                    onOpenPerRouteEQ: actions.onOpenPerRouteEQ,
                    onOpenSleepTimer: actions.onOpenSleepTimer
                )
            } label: {
                HStack(spacing: MobileDesignTokens.space12) {
                    Label("Playback", systemImage: "speaker.wave.2")
                        .foregroundStyle(palette.primaryInk)
                    Spacer()
                    Text(playbackSummary)
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }
            }
            .mobilePointerHover(.highlight)
            .accessibilityLabel("Playback settings")
            .accessibilityValue(playbackSummary)
        } header: {
            Text("General")
        }
    }

    // MARK: - Section 2: Library & Import

    private var libraryAndImportSection: some View {
        Section {
            if horizontalSizeClass == .compact {
                Button {
                    actions.onOpenAddMusic()
                } label: {
                    HStack(spacing: MobileDesignTokens.space12) {
                        Label("Add Music", systemImage: "plus.circle")
                            .foregroundStyle(palette.primaryInk)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.tertiaryInk)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mobilePointerHover(.highlight)
            }

            Button {
                actions.onRescanLinkedFolders()
            } label: {
                HStack {
                    Label("Rescan Linked Folders", systemImage: "arrow.clockwise")
                    Spacer()
                    if state.isImporting {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(state.isImporting)
            .mobilePointerHover(.highlight)

            if horizontalSizeClass == .compact {
                Button {
                    actions.onOpenWiFiTransfer()
                } label: {
                    HStack(spacing: MobileDesignTokens.space12) {
                        Label("Browser Wi-Fi Transfer", systemImage: "wifi")
                            .foregroundStyle(palette.primaryInk)
                        Spacer()
                        if state.isWiFiTransferRunning {
                            Text("Active")
                                .font(.subheadline)
                                .foregroundStyle(palette.accentColor)
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.tertiaryInk)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mobilePointerHover(.highlight)
                .accessibilityValue(state.isWiFiTransferRunning ? (state.wifiTransferURL ?? "Active") : "Stopped")
            }
        } header: {
            Text("Library")
        } footer: {
            importFooterView
        }
    }

    @ViewBuilder
    private var importFooterView: some View {
        if let refusal = state.lastRefusalMessage, !refusal.isEmpty {
            Text(refusal)
                .foregroundStyle(palette.criticalColor)
        } else if let progress = state.importProgressText, state.isImporting {
            Text(progress)
        } else if let summary = state.lastImportSummary, !summary.isEmpty {
            Text(summary)
        } else {
            Text("Import local audio files or link folders from Files, transfer over local Wi-Fi, or pull DRM-free tracks from the Music app.")
        }
    }

    // MARK: - Section 3: Mac Sync

    private var macSyncSection: some View {
        let primaryPeer = state.pairedPeers.first
        let isPaired = primaryPeer != nil

        return Section {
            Button {
                actions.onOpenMacSync()
            } label: {
                HStack(spacing: MobileDesignTokens.space12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(primaryPeer?.displayName ?? "Pair with Mac")
                            .foregroundStyle(palette.primaryInk)
                        Text(macSyncSubtitle(primaryPeer: primaryPeer))
                            .font(.caption)
                            .foregroundStyle(syncStatusColor)
                            .lineLimit(2)
                    }

                    Spacer()

                    if case .syncing = state.syncPhase {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.tertiaryInk)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .mobilePointerHover(.highlight)
            .accessibilityLabel("Mac Sync")
            .accessibilityValue(macSyncSubtitle(primaryPeer: primaryPeer))

            if isPaired {
                Button {
                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    actions.onSyncNow()
                } label: {
                    Label("Sync with Mac Now", systemImage: "arrow.triangle.2.circlepath")
                }
                .mobilePointerHover(.highlight)

                Toggle(
                    "Keep screen awake while syncing",
                    isOn: Binding(
                        get: { syncScope.keepScreenAwakeWhileSyncing },
                        set: { newValue in
                            syncScope.keepScreenAwakeWhileSyncing = newValue
                            actions.onSyncScopeDidChange(syncScope)
                        }
                    )
                )

                Toggle(
                    "Overnight charging top-up",
                    isOn: Binding(
                        get: { syncScope.allowOvernightChargingTopUp },
                        set: { newValue in
                            syncScope.allowOvernightChargingTopUp = newValue
                            actions.onSyncScopeDidChange(syncScope)
                        }
                    )
                )

                Button {
                    actions.onOpenSyncScope()
                } label: {
                    HStack(spacing: MobileDesignTokens.space12) {
                        Label("Sync Scope", systemImage: "slider.horizontal.below.rectangle")
                            .foregroundStyle(palette.primaryInk)
                            .lineLimit(1)
                        Spacer()
                        Text(syncScopeSummary)
                            .font(.subheadline)
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.tertiaryInk)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Sync scope and space limit")
                .accessibilityValue(syncScopeSummary)
            }
        } header: {
            Text("Mac Sync")
        } footer: {
            Text("Transfers directly from your Mac over local Wi-Fi. Plays, ratings, and edits merge both ways.")
        }
    }

    // MARK: - Section 4: Storage & Privacy

    private var storageAndPrivacySection: some View {
        Section {
            NavigationLink {
                if let customClear = actions.onClearArtworkCache {
                    MobileStorageAndPrivacyView(
                        initialUsage: state.storageUsage,
                        onClearArtworkCache: customClear
                    )
                } else {
                    MobileStorageAndPrivacyView(initialUsage: state.storageUsage)
                }
            } label: {
                HStack(spacing: MobileDesignTokens.space12) {
                    Label("Storage & Privacy", systemImage: "internaldrive")
                        .foregroundStyle(palette.primaryInk)
                    Spacer()
                    if let usage = state.storageUsage {
                        Text(MobileStorageUsage.formatBytes(usage.totalUsedBytes))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }
                }
            }
            .mobilePointerHover(.highlight)
            .accessibilityLabel("Storage and Privacy")
        } header: {
            Text("Device")
        }
    }

    // MARK: - Section 5: Optional Supporter (Subtle Row, Never a Nag Banner)

    private var supporterSection: some View {
        Section {
            Button {
                actions.onOpenSupporter()
            } label: {
                HStack(spacing: MobileDesignTokens.space12) {
                    Label("SonoKeep Supporter", systemImage: "heart")
                        .foregroundStyle(palette.primaryInk)
                        .lineLimit(1)
                    Spacer()
                    Text(state.entitlement.isSupporter ? "Active" : "Optional")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.tertiaryInk)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .mobilePointerHover(.highlight)
            .accessibilityLabel("SonoKeep Supporter")
            .accessibilityValue(state.entitlement.isSupporter ? "Active" : "Optional cosmetics")
        }
    }

    // MARK: - Section 6: Open Source & About

    private var aboutSection: some View {
        Section {
            if let githubURL = URL(string: "https://github.com/yashashwi-s/sonokeep") {
                Link(destination: githubURL) {
                    HStack {
                        Label("Star on GitHub", systemImage: "star")
                            .foregroundStyle(palette.primaryInk)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.tertiaryInk)
                            .accessibilityHidden(true)
                    }
                }
                .mobilePointerHover(.highlight)
            }

            if let privacyURL = URL(string: "https://sonokeep.audio/privacy") {
                Link(destination: privacyURL) {
                    HStack {
                        Label("Privacy Policy", systemImage: "hand.raised")
                            .foregroundStyle(palette.primaryInk)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.tertiaryInk)
                            .accessibilityHidden(true)
                    }
                }
                .mobilePointerHover(.highlight)
            }

            HStack {
                Text("Version")
                    .foregroundStyle(palette.primaryInk)
                Spacer()
                Text(state.appVersion)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
            }
            .accessibilityElement(children: .combine)
        } header: {
            Text("About")
        }
    }

    // MARK: - Computed Plain Copy Helpers

    private var playbackSummary: String {
        var items: [String] = []
        if loudnessLevellingEnabled { items.append("Loudness On") }
        if crossfadeEnabled { items.append(String(format: "Crossfade %.0fs", crossfadeDurationSeconds)) }
        if state.perRouteEQ.settings(for: state.activeRouteKind).isEnabled { items.append("EQ On") }
        return items.isEmpty ? "Standard" : items.joined(separator: " · ")
    }

    private func macSyncSubtitle(primaryPeer: SyncPeerRecord?) -> String {
        guard primaryPeer != nil else {
            return "Not paired"
        }
        if state.syncPhase != .idle {
            return state.syncPhase.statusLine
        }
        if let lastDate = state.lastSyncDate {
            let formatted = RelativeDateTimeFormatter().localizedString(for: lastDate, relativeTo: Date())
            return "Last synced \(formatted)"
        }
        return state.syncPhase.statusLine
    }

    private var syncStatusColor: Color {
        switch state.syncPhase {
        case .storageFull, .error:
            return palette.criticalColor
        case .pausedBackground:
            return palette.cautionColor
        default:
            return palette.secondaryInk
        }
    }

    private var syncScopeSummary: String {
        var parts: [String] = []
        if syncScope.syncEntireLibrary {
            parts.append("Entire library")
        } else {
            let count = syncScope.albumKeys.count
                + syncScope.artistNames.count
                + syncScope.manualPlaylistIDs.count
                + syncScope.smartPlaylistIDs.count
            parts.append(count == 0 ? "Selected items" : "\(count) selected")
        }
        if let limit = syncScope.spaceLimitBytes, limit > 0 {
            parts.append("Limit \(MobileStorageUsage.formatBytes(limit))")
        }
        return parts.joined(separator: " · ")
    }
}
