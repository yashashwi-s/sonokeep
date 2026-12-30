import SwiftUI
import UIKit
import SonoKeepCore
import SonoKeepIntegrations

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
    public var sleepTimerEndOfSong: Bool

    // Import & Library
    public var isImporting: Bool
    public var importProgressText: String?
    public var lastImportSummary: String?
    public var lastRefusalMessage: String?
    public var isWiFiTransferRunning: Bool
    public var wifiTransferURL: String?
    public var hasLinkedFolders: Bool
    public var canStopImport: Bool
    /// What the last rescan has to say when it brought nothing in.
    public var rescanNote: String?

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
        sleepTimerStatusText: String = String(localized: "Off"),
        sleepTimerEndOfSong: Bool = false,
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
        appVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.1.0",
        hasLinkedFolders: Bool = true,
        canStopImport: Bool = false,
        rescanNote: String? = nil
    ) {
        self.entitlement = entitlement
        self.loudnessScanStatus = loudnessScanStatus
        self.activeRouteKind = activeRouteKind
        self.activeRouteName = activeRouteName
        self.perRouteEQ = perRouteEQ
        self.sleepTimerStatusText = sleepTimerStatusText
        self.sleepTimerEndOfSong = sleepTimerEndOfSong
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
        self.hasLinkedFolders = hasLinkedFolders
        self.canStopImport = canStopImport
        self.rescanNote = rescanNote
    }

    /// The import says itself what it brought in. Nothing new, or a drive that is not plugged in, it leaves unsaid.
    static func rescanNote(saidSomething: Bool, unreachableFolders: [String]) -> String? {
        if !unreachableFolders.isEmpty {
            return String(localized: "Not reachable right now: \(unreachableFolders.formatted(.list(type: .and)))")
        }
        return saidSomething ? nil : String(localized: "Nothing new in your linked folders.")
    }
}

public struct MobileSettingsActions {
    public var onOpenSupporter: () -> Void
    public var onSelectAppIcon: ((AlternateAppIcon) async -> String?)?
    public var onStartLoudnessScan: () -> Void
    public var onStopLoudnessScan: () -> Void
    public var onOpenPerRouteEQ: () -> Void
    public var onOpenSleepTimer: () -> Void

    // Library & Import
    public var onOpenAddMusic: () -> Void
    public var onImportFromFiles: () -> Void
    public var onRescanLinkedFolders: () -> Void
    public var onStopImport: () -> Void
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
        onSelectAppIcon: ((AlternateAppIcon) async -> String?)? = nil,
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
        onClearArtworkCache: (() async throws -> Void)? = nil,
        onStopImport: @escaping () -> Void = {}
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
        self.onStopImport = onStopImport
    }
}

// MARK: - Unified Mobile Settings View

/// Clean grouped native iOS/iPadOS Settings hub connecting Appearance, Playback, Library & Import,
/// Mac Sync, Storage & Privacy, optional Supporter cosmetics, and SonoKeep Charter.
public struct MobileSettingsView: View {
    private static let githubURL = URL(string: "https://github.com/yashashwi-s/sonokeep")
    static let privacyPolicyURL = URL(string: "https://sonokeep.com/privacy")
    static let supportURL = URL(string: "https://sonokeep.com/support")

    @Binding public var cosmetics: CosmeticPreferences
    @Binding public var loudnessLevellingEnabled: Bool
    @Binding public var crossfadeEnabled: Bool
    @Binding public var crossfadeDurationSeconds: Double
    @Binding public var matchUSBDACSampleRate: Bool
    @Binding public var sweetFadesEnabled: Bool
    @Binding public var gesturePreferences: MobileGesturePreferences
    @Binding public var syncScope: SyncScopeConfiguration

    public let state: MobileSettingsState
    public let actions: MobileSettingsActions
    public let syncManager: MobileSyncManager?
    public let playbackClock: MobilePlaybackClock?
    public let albumNotesStore: LocalAlbumNotesStore?

    @Environment(\.mobilePlaybackController) private var playback
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.iPadSelectSidebarDestination) private var iPadSelectSidebarDestination
    @AppStorage(MobileHapticsPolicy.defaultsKey) private var hapticsPolicyRaw: String = MobileHapticsPolicy.system.rawValue
    @State private var settingsSearchText: String = ""
    @State private var refreshStatus = UIApplication.shared.backgroundRefreshStatus

    public init(
        cosmetics: Binding<CosmeticPreferences>,
        loudnessLevellingEnabled: Binding<Bool>,
        crossfadeEnabled: Binding<Bool>,
        crossfadeDurationSeconds: Binding<Double>,
        syncScope: Binding<SyncScopeConfiguration>,
        matchUSBDACSampleRate: Binding<Bool> = .constant(true),
        sweetFadesEnabled: Binding<Bool> = .constant(false),
        gesturePreferences: Binding<MobileGesturePreferences> = .constant(.default),
        state: MobileSettingsState = MobileSettingsState(),
        actions: MobileSettingsActions = MobileSettingsActions(),
        syncManager: MobileSyncManager? = nil,
        playbackClock: MobilePlaybackClock? = nil,
        albumNotesStore: LocalAlbumNotesStore? = nil
    ) {
        self._cosmetics = cosmetics
        self._loudnessLevellingEnabled = loudnessLevellingEnabled
        self._crossfadeEnabled = crossfadeEnabled
        self._crossfadeDurationSeconds = crossfadeDurationSeconds
        self._syncScope = syncScope
        self._matchUSBDACSampleRate = matchUSBDACSampleRate
        self._sweetFadesEnabled = sweetFadesEnabled
        self._gesturePreferences = gesturePreferences
        self.state = state
        self.actions = actions
        self.syncManager = syncManager
        self.playbackClock = playbackClock
        self.albumNotesStore = albumNotesStore
    }

    private var customRowBackground: MobileRowSurface? {
        palette.usesCustomSurface ? MobileRowSurface(palette.surfaceBackground) : nil
    }

    private var isCurrentlySyncing: Bool {
        if case .syncing = state.syncPhase { return true }
        return false
    }

    private var normalizedSearchQuery: String {
        settingsSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static let studioPassWords = [
        "supporter", "studio pass", "cosmetic", "tip", "icon", "buy", "purchase", "restore Purchases"
    ]

    private func matchesSearch(_ keywords: [String]) -> Bool {
        Self.matches(normalizedSearchQuery, keywords)
    }

    static func matches(_ q: String, _ keywords: [String], words: Bundle = .main) -> Bool {
        guard !q.isEmpty else { return true }
        // English always works; the words also match as the app shows them in its own language. A name of two words is
        // written like "Sweet Fades" there.
        func isShown(as english: String) -> Bool {
            words.localizedString(forKey: english, value: nil, table: nil).lowercased().contains(q)
        }
        return keywords.contains { word in
            word.lowercased().contains(q)
                || isShown(as: word.prefix(1).uppercased() + word.dropFirst())
                || isShown(as: word.capitalized)
        }
    }

    private var hasAnySearchMatch: Bool {
        matchesSearch(["appearance", "theme", "accent", "icon", "app icon", "studio", "skin", "font", "widget", "oled", "playback", "replaygain", "loudness", "equalizer", "eq", "dac", "crossfade", "sweet fades", "silence", "sleep timer", "haptics", "gestures", "bluetooth", "volume", "hearing", "lock screen", "pause fade", "general"])
            || matchesSearch(["navigation", "gestures", "swipe", "tab bar", "leading", "trailing"])
            || matchesSearch(["library", "import", "add music", "rescan", "folders", "wi-fi", "wifi", "transfer"])
            || matchesSearch(["mac", "sync", "pair", "peer", "scope", "remote", "mac remote", "studio link", "handoff", "hal"])
            || matchesSearch(["storage", "privacy", "cache", "artwork", "disk", "notes", "offline"])
            || (playback != nil && matchesSearch(["scrobble", "scrobbling", "last.fm", "listenbrainz"]))
            || (playback != nil && matchesSearch(["lock screen", "widgets", "privacy", "hide", "track title", "dynamic island"]))
            || matchesSearch(Self.studioPassWords)
            || matchesSearch(["charter", "principles", "free", "privacy", "offline"])
            || matchesSearch(["about", "version", "github", "source", "sonokeep", "support", "contact", "help", "license"])
    }

    public var body: some View {
        MobileForm {
            if !hasAnySearchMatch {
                ContentUnavailableView.search(text: settingsSearchText)
                    .listRowBackground(Color.clear)
            } else {
                if matchesSearch(["appearance", "theme", "accent", "icon", "app icon", "studio", "skin", "font", "widget", "oled", "playback", "replaygain", "loudness", "equalizer", "eq", "dac", "crossfade", "sweet fades", "silence", "sleep timer", "haptics", "gestures", "bluetooth", "volume", "hearing", "lock screen", "pause fade", "general"]) {
                    appearanceAndPlaybackSection
                        .listRowBackground(customRowBackground)
                }
                if matchesSearch(["navigation", "gestures", "swipe", "tab bar", "leading", "trailing"]) {
                    NavigationAndGesturesSection()
                        .listRowBackground(customRowBackground)
                }
                if matchesSearch(["library", "import", "add music", "rescan", "folders", "wi-fi", "wifi", "transfer"]) {
                    libraryAndImportSection
                        .listRowBackground(customRowBackground)
                }
                if matchesSearch(["mac", "sync", "pair", "peer", "scope", "remote", "mac remote", "studio link", "handoff", "hal"]) {
                    macSyncSection
                        .listRowBackground(customRowBackground)
                }
                if matchesSearch(["storage", "privacy", "cache", "artwork", "disk", "notes", "offline"]) {
                    storageAndPrivacySection
                        .listRowBackground(customRowBackground)
                }
                if let playback {
                    if matchesSearch(["scrobble", "scrobbling", "last.fm", "listenbrainz"]) {
                        MobileScrobbleSection(playback: playback)
                            .listRowBackground(customRowBackground)
                    }
                    if matchesSearch(["lock screen", "widgets", "privacy", "hide", "track title", "dynamic island"]) {
                        LockScreenPrivacySection(playback: playback)
                            .listRowBackground(customRowBackground)
                    }
                }
                if matchesSearch(Self.studioPassWords) {
                    supporterSection
                        .listRowBackground(customRowBackground)
                }
                if matchesSearch(["charter", "principles", "free", "privacy", "offline"]) {
                    charterSection
                        .listRowBackground(customRowBackground)
                }
                if matchesSearch(["about", "version", "github", "source", "sonokeep", "support", "contact", "help", "license"]) {
                    aboutSection
                        .listRowBackground(customRowBackground)
                }
            }
        }
        .formStyle(.grouped)
        .mobileGroupedListSurface()
        .mobileReadableFormMargins()
        .searchable(text: $settingsSearchText, prompt: "Search settings")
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
                LabeledContent {
                    Text("\(palette.activeThemeDisplayName) · \(palette.activeAccentDisplayName)")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk)
                } label: {
                    Label("Appearance", systemImage: "paintbrush")
                        .foregroundStyle(palette.primaryInk)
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
                    matchUSBDACSampleRate: $matchUSBDACSampleRate,
                    sweetFadesEnabled: $sweetFadesEnabled,
                    gesturePreferences: $gesturePreferences,
                    loudnessScanStatus: state.loudnessScanStatus,
                    activeRouteKind: state.activeRouteKind,
                    activeRouteName: state.activeRouteName,
                    perRouteEQ: state.perRouteEQ,
                    sleepTimerStatusText: state.sleepTimerStatusText,
                    sleepTimerEndOfSong: state.sleepTimerEndOfSong,
                    playbackClock: playbackClock,
                    onStartLoudnessScan: actions.onStartLoudnessScan,
                    onStopLoudnessScan: actions.onStopLoudnessScan,
                    onOpenPerRouteEQ: actions.onOpenPerRouteEQ,
                    onOpenSleepTimer: actions.onOpenSleepTimer
                )
            } label: {
                LabeledContent {
                    Text(playbackSummary)
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk)
                } label: {
                    Label("Playback", systemImage: "speaker.wave.2")
                        .foregroundStyle(palette.primaryInk)
                }
            }
            .mobilePointerHover(.highlight)
            .accessibilityLabel("Playback settings")
            .accessibilityValue(playbackSummary)

            // An iPad cannot vibrate.
            if UIDevice.current.userInterfaceIdiom != .pad { hapticsPicker }
        } header: {
            Text("General")
        }
    }

    private var hapticsPicker: some View {
        Picker(
            selection: Binding(
                get: { MobileHapticsPolicy(rawValue: hapticsPolicyRaw) ?? .system },
                set: { newPolicy in
                    hapticsPolicyRaw = newPolicy.rawValue
                    MobileHaptics.policy = newPolicy
                    MobileHaptics.selectionConfirmed()
                }
            )
        ) {
            Text("System").tag(MobileHapticsPolicy.system)
            Text("Reduced").tag(MobileHapticsPolicy.reduced)
            Text("Off").tag(MobileHapticsPolicy.off)
        } label: {
            Label("Haptic Feedback", systemImage: "iphone.radiowaves.left.and.right")
                .foregroundStyle(palette.primaryInk)
        }
        .accessibilityLabel("Haptic feedback")
    }

    // MARK: - Section 2: Library & Import

    private var libraryAndImportSection: some View {
        Section {
            if horizontalSizeClass == .compact {
                Button {
                    actions.onOpenAddMusic()
                } label: {
                    Label("Add Music", systemImage: "plus.circle")
                        .foregroundStyle(palette.primaryInk)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .mobilePointerHover(.highlight)
            }

            rescanRow

            if horizontalSizeClass == .compact {
                Button {
                    actions.onOpenWiFiTransfer()
                } label: {
                    LabeledContent {
                        if state.isWiFiTransferRunning {
                            Text("Active")
                                .font(.subheadline)
                                .foregroundStyle(palette.accentColor)
                        }
                    } label: {
                        Label("Transfer from Web Browser", systemImage: "wifi")
                            .foregroundStyle(palette.primaryInk)
                    }
                    .contentShape(Rectangle())
                }
                .mobilePointerHover(.highlight)
                .accessibilityValue(state.isWiFiTransferRunning ? (state.wifiTransferURL ?? String(localized: "Active")) : String(localized: "Stopped"))
            }
        } header: {
            Text("Library")
        } footer: {
            importFooterView
        }
    }

    private var rescanRow: some View {
        HStack {
            Button {
                actions.onRescanLinkedFolders()
            } label: {
                Label("Rescan Linked Folders", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                    .padding(.vertical, -10) // the target stays 44 points high, the row does not grow
            }
            .buttonStyle(.borderless) // two buttons in one row each need their own touch area
            .disabled(state.isImporting || !state.hasLinkedFolders)
            .mobilePointerHover(.highlight)

            if state.isImporting {
                ProgressView()
                    .controlSize(.small)
                if state.canStopImport {
                    Button("Stop") { actions.onStopImport() }
                        .buttonStyle(.bordered)
                        .mobilePointerHover(.highlight)
                }
            }
        }
    }

    @ViewBuilder
    private var importFooterView: some View {
        if let progress = state.importProgressText, state.isImporting {
            Text(progress)
        } else if let note = state.rescanNote {
            Text(note)
        } else if let refusal = state.lastRefusalMessage, !refusal.isEmpty {
            Text(refusal)
                .foregroundStyle(palette.criticalColor)
        } else if !state.hasLinkedFolders && (state.lastImportSummary ?? "").isEmpty {
            Text("No linked folders yet. Link one in Add Music, then you can rescan it here.")
        } else if let summary = state.lastImportSummary, !summary.isEmpty {
            Text(summary)
        } else if horizontalSizeClass == .regular {
            Text("Rescan linked folders from Files or external drives. Use Add Music in the sidebar to import new folders or start Wi-Fi transfer.")
        } else {
            Text("Import audio files, link folders from Files, send music from a computer over Wi-Fi, or add songs without copy protection from the Music app.")
        }
    }

    // MARK: - Section 3: Mac Sync

    private var macSyncSection: some View {
        let primaryPeer = state.pairedPeers.first
        let isPaired = primaryPeer != nil
        let peerTitle: String = {
            guard let primaryPeer else { return String(localized: "Pair with Mac") }
            if state.pairedPeers.count > 1 {
                return "\(primaryPeer.displayName) +\(state.pairedPeers.count - 1)"
            }
            return primaryPeer.displayName
        }()

        return Section {
            if horizontalSizeClass == .regular {
                Button {
                    if let selectSidebar = iPadSelectSidebarDestination {
                        selectSidebar(.macSync)
                    } else {
                        actions.onOpenMacSync()
                    }
                } label: {
                    macSyncHeaderRow(title: peerTitle, primaryPeer: primaryPeer)
                }
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Mac Sync")
                .accessibilityValue(macSyncSubtitle(primaryPeer: primaryPeer))
            } else if isPaired, let syncManager {
                NavigationLink {
                    MacSyncDetailView(syncManager: syncManager)
                } label: {
                    macSyncHeaderRow(title: peerTitle, primaryPeer: primaryPeer)
                }
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Mac Sync")
                .accessibilityValue(macSyncSubtitle(primaryPeer: primaryPeer))
            } else {
                Button {
                    actions.onOpenMacSync()
                } label: {
                    macSyncHeaderRow(title: peerTitle, primaryPeer: primaryPeer)
                }
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Mac Sync")
                .accessibilityValue(macSyncSubtitle(primaryPeer: primaryPeer))
            }

            if isPaired {
                Button {
                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    actions.onSyncNow()
                } label: {
                    Label("Sync with Mac Now", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(isCurrentlySyncing)
                .mobilePointerHover(.highlight)

                Toggle(
                    "Keep Screen Awake While Syncing",
                    isOn: Binding(
                        get: { syncScope.keepScreenAwakeWhileSyncing },
                        set: { newValue in
                            syncScope.keepScreenAwakeWhileSyncing = newValue
                            actions.onSyncScopeDidChange(syncScope)
                        }
                    )
                )

                Toggle(
                    "Sync Overnight While Charging",
                    isOn: Binding(
                        get: { syncScope.allowOvernightChargingTopUp },
                        set: { newValue in
                            syncScope.allowOvernightChargingTopUp = newValue
                            actions.onSyncScopeDidChange(syncScope)
                        }
                    )
                )
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.backgroundRefreshStatusDidChangeNotification)) { _ in
                    refreshStatus = UIApplication.shared.backgroundRefreshStatus
                }

                if syncScope.allowOvernightChargingTopUp, refreshStatus != .available {
                    Label(
                        "Background App Refresh is off, so SonoKeep can’t sync overnight. Turn it on for SonoKeep in the Settings app.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.footnote)
                    .foregroundStyle(palette.cautionColor)
                }

                if let syncManager {
                    NavigationLink {
                        MobileSyncScopeEditorView(syncManager: syncManager, isPresentedAsSheet: false)
                    } label: {
                        LabeledContent {
                            Text(syncScopeSummary)
                                .font(.subheadline)
                                .foregroundStyle(palette.secondaryInk)
                        } label: {
                            Label("Sync Scope", systemImage: "slider.horizontal.below.rectangle")
                                .foregroundStyle(palette.primaryInk)
                        }
                    }
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel("Sync scope and space limit")
                    .accessibilityValue(syncScopeSummary)
                } else {
                    Button {
                        actions.onOpenSyncScope()
                    } label: {
                        LabeledContent {
                            Text(syncScopeSummary)
                                .font(.subheadline)
                                .foregroundStyle(palette.secondaryInk)
                        } label: {
                            Label("Sync Scope", systemImage: "slider.horizontal.below.rectangle")
                                .foregroundStyle(palette.primaryInk)
                        }
                        .contentShape(Rectangle())
                    }
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel("Sync scope and space limit")
                    .accessibilityValue(syncScopeSummary)
                }
            }

            NavigationLink {
                MobileRemoteControlView()
            } label: {
                Label("Mac Remote Control", systemImage: "av.remote")
                    .foregroundStyle(palette.primaryInk)
            }
            .mobilePointerHover(.highlight)
        } header: {
            Text("Mac Sync")
        } footer: {
            Text("Transfers directly from your Mac over local Wi-Fi. Plays, ratings, and edits merge both ways.")
        }
    }

    private func macSyncHeaderRow(title: String, primaryPeer: SyncPeerRecord?) -> some View {
        HStack(spacing: MobileDesignTokens.space12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(palette.primaryInk)
                Text(macSyncSubtitle(primaryPeer: primaryPeer))
                    .font(.caption)
                    .foregroundStyle(syncStatusColor)
                    .lineLimit(2)
            }

            Spacer()

            if isCurrentlySyncing {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .contentShape(Rectangle())
    }

    // MARK: - Section 4: Storage & Privacy

    private var storageAndPrivacySection: some View {
        Section {
            NavigationLink {
                if let customClear = actions.onClearArtworkCache {
                    MobileStorageAndPrivacyView(
                        initialUsage: state.storageUsage,
                        albumNotesStore: albumNotesStore,
                        onClearArtworkCache: customClear
                    )
                } else {
                    MobileStorageAndPrivacyView(
                        initialUsage: state.storageUsage,
                        albumNotesStore: albumNotesStore
                    )
                }
            } label: {
                LabeledContent {
                    if let usage = state.storageUsage {
                        Text(MobileStorageUsage.formatBytes(usage.totalUsedBytes))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }
                } label: {
                    Label("Storage & Privacy", systemImage: "internaldrive")
                        .foregroundStyle(palette.primaryInk)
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
                LabeledContent {
                    Text(state.entitlement.isSupporter ? "Active" : "Optional")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk)
                } label: {
                    Label("Studio Pass", systemImage: "heart")
                        .foregroundStyle(palette.primaryInk)
                }
                .contentShape(Rectangle())
            }
            .mobilePointerHover(.highlight)
            .accessibilityLabel("Studio Pass")
            .accessibilityValue(state.entitlement.isSupporter ? "Active" : "Optional cosmetics")
        }
    }

    // MARK: - Section 6: SonoKeep Charter

    private var charterSection: some View {
        Section {
            VStack(alignment: .leading, spacing: MobileDesignTokens.space8) {
                Text("Your music stays on your devices with no accounts, no ads, and no cloud lock-in.")
                    .font(.subheadline)
                    .foregroundStyle(palette.primaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Lossless playback, per-output EQ, tag editing, smart playlists, album notes, and direct Wi-Fi sync with your Mac are included at no cost.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, MobileDesignTokens.space4)
            .accessibilityElement(children: .combine)
        } header: {
            Text("Your Music Stays Yours")
        }
    }

    // MARK: - Section 7: Open Source & About

    private var aboutSection: some View {
        Section {
            if let githubURL = Self.githubURL {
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

            if let supportURL = Self.supportURL {
                Link(destination: supportURL) {
                    HStack {
                        Label("Contact Support…", systemImage: "envelope")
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

            if let privacyURL = Self.privacyPolicyURL {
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

            NavigationLink {
                ScrollView {
                    Text(verbatim: ThirdPartyNotices.autoEq)
                        .font(.footnote)
                        .foregroundStyle(palette.primaryInk)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .background(palette.canvasBackground)
                .navigationTitle("Open Source")
            } label: {
                Label("Open Source", systemImage: "doc.text")
                    .foregroundStyle(palette.primaryInk)
            }
            .mobilePointerHover(.highlight)

            LabeledContent {
                Text(state.appVersion)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
            } label: {
                Text("Version")
                    .foregroundStyle(palette.primaryInk)
            }
            .accessibilityElement(children: .combine)
        } header: {
            Text("About")
        }
    }

    // MARK: - Computed Plain Copy Helpers

    private var playbackSummary: String {
        var items: [String] = []
        if loudnessLevellingEnabled { items.append(String(localized: "Loudness On")) }
        if let transition = Self.transitionSummary(
            sweetFades: sweetFadesEnabled, crossfade: crossfadeEnabled, seconds: crossfadeDurationSeconds
        ) { items.append(transition) }
        let resolvedDeviceName = playback?.telemetry.outputRouteName ?? state.activeRouteName
        let activeEQ = state.perRouteEQ.settings(for: state.activeRouteKind, deviceName: resolvedDeviceName)
        if activeEQ.isEnabled || activeEQ.headphoneProfileID != nil || activeEQ.crossfeedPreset != .off {
            items.append(String(localized: "EQ On"))
        }
        return items.isEmpty ? String(localized: "Standard") : items.joined(separator: " · ")
    }

    /// What is heard between two songs: the player leaves out the fixed crossfade while Sweet Fades is on.
    static func transitionSummary(sweetFades: Bool, crossfade: Bool, seconds: Double) -> String? {
        if sweetFades { return String(localized: "Sweet Fades") }
        return crossfade ? String(localized: "Crossfade \(crossfadeSeconds(seconds)) s") : nil
    }

    /// The slider moves in half seconds, so 3.5 must not read as 4.
    static func crossfadeSeconds(_ seconds: Double) -> String {
        seconds.formatted(.number.precision(.fractionLength(0...1)))
    }

    private func macSyncSubtitle(primaryPeer: SyncPeerRecord?) -> String {
        guard primaryPeer != nil else {
            return String(localized: "Not paired")
        }
        if state.syncPhase != .idle {
            return state.syncPhase.statusLine
        }
        if let lastDate = state.lastSyncDate {
            let formatted = lastDate.formatted(.relative(presentation: .named))
            return String(localized: "Last synced \(formatted)")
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
            parts.append(String(localized: "Entire Library"))
        } else {
            let count = syncScope.albumKeys.count
                + syncScope.artistNames.count
                + syncScope.manualPlaylistIDs.count
                + syncScope.smartPlaylistIDs.count
            parts.append(count == 0 ? String(localized: "Selected items") : String(localized: "\(count) selected"))
        }
        if let limit = syncScope.spaceLimitBytes, limit > 0 {
            parts.append(String(localized: "Limit \(MobileStorageUsage.formatBytes(limit))"))
        }
        return parts.joined(separator: " · ")
    }
}

private struct LockScreenPrivacySection: View {
    @ObservedObject var playback: MobilePlaybackController

    var body: some View {
        Section {
            Toggle("Hide Track Title on Lock Screen", isOn: $playback.hideTrackTitleOnLockScreen)
        } header: {
            Text("Lock Screen & Widgets")
        } footer: {
            Text("Hide song titles, artists, and artwork in Live Activities, the Dynamic Island, and Lock Screen widgets.")
        }
    }
}

// MARK: - Navigation & Gestures

private struct NavigationAndGesturesSection: View {
    @Environment(\.layoutDirection) private var direction
    @AppStorage(MobileSongSwipeAction.leadingKey) private var leading = MobileSongSwipeAction.defaultLeading
    @AppStorage(MobileSongSwipeAction.trailingKey) private var trailing = MobileSongSwipeAction.defaultTrailing

    var body: some View {
        Section {
            if UIDevice.current.userInterfaceIdiom != .pad {
                NavigationLink {
                    MobileTabBarSettings()
                } label: {
                    Label("iPhone Tab Bar", systemImage: "rectangle.bottomthird.inset.filled")
                }
            }
            swipePicker(String(localized: "Swipe Right"), selection: $leading, fromLeft: direction == .leftToRight)
            swipePicker(String(localized: "Swipe Left"), selection: $trailing, fromLeft: direction != .leftToRight)
        } header: {
            Text("Navigation & Gestures")
        } footer: {
            Text("Choose what happens when you swipe a song in a list. In your own playlists, swiping left removes the song from the playlist. On iPad, songs in wide tables and on artist and genre pages have no swipes: use the menu beside the song there. You can also use these actions with VoiceOver.")
        }
    }

    // Four whole sentences, because "left" and "right" change form in other languages.
    private func swipeExplanation(_ action: MobileSongSwipeAction, fromLeft: Bool) -> Text {
        if action == .none {
            return fromLeft ? Text("Swiping from the left edge is off.") : Text("Swiping from the right edge is off.")
        }
        return fromLeft
            ? Text("Swipe from the left edge for \(action.title).")
            : Text("Swipe from the right edge for \(action.title).")
    }

    private func swipePicker(_ title: String, selection: Binding<MobileSongSwipeAction>, fromLeft: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Picker(title, selection: selection) {
                ForEach(MobileSongSwipeAction.allCases) { action in
                    Text(action.title).tag(action)
                }
            }
            .pickerStyle(.menu)
            .frame(minHeight: 44)
            swipeExplanation(selection.wrappedValue, fromLeft: fromLeft)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct MobileTabBarSettings: View {
    @AppStorage(MobileTabConfiguration.defaultsKey) private var configuration = MobileTabConfiguration()

    var body: some View {
        MobileList {
            Section {
                ForEach(configuration.tabs) { tab in
                    if tab.isRequired {
                        HStack {
                            Label(tab.title, systemImage: tab.systemImage)
                            Spacer()
                            Image(systemName: "lock.fill").foregroundStyle(.secondary)
                                .accessibilityLabel("Required")
                        }
                        .frame(minHeight: 44)
                        .accessibilityElement(children: .combine)
                    } else {
                        toggle(tab, enabled: true)
                    }
                }
                .onMove { offsets, destination in
                    var tabs = configuration.tabs
                    tabs.move(fromOffsets: offsets, toOffset: destination)
                    configuration = MobileTabConfiguration(tabs: tabs)
                }
            } header: {
                Text("Tab Bar · \(configuration.tabs.count) of 5")
            } footer: {
                Text("Choose 3 to 5 tabs. Drag to reorder them. Library and Search stay available so you can always find your music.")
            }
            Section {
                ForEach(MobileRootTab.allCases.filter { !configuration.tabs.contains($0) }) { tab in
                    toggle(tab, enabled: false)
                }
            } header: {
                Text("Available Tabs")
            } footer: {
                if configuration.tabs.count == MobileTabConfiguration.allowedCount.upperBound {
                    Text("Turn off a tab above to make room for another.")
                } else if configuration.tabs.count == MobileTabConfiguration.allowedCount.lowerBound {
                    Text("To replace a tab, turn on another one first.")
                }
            }
            Button("Reset Default Tabs") { configuration.resetToDefaults() }
                .frame(minHeight: 44)
        }
        .environment(\.editMode, .constant(.active))
        .mobileGroupedListSurface()
        .navigationTitle("iPhone Tab Bar")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func toggle(_ tab: MobileRootTab, enabled: Bool) -> some View {
        let nextCount = configuration.tabs.count + (enabled ? -1 : 1)
        return Toggle(isOn: Binding(
            get: { configuration.tabs.contains(tab) },
            set: { isOn in
                var tabs = configuration.tabs.filter { $0 != tab }
                if isOn { tabs.append(tab) }
                guard MobileTabConfiguration.allowedCount.contains(tabs.count) else { return }
                configuration = MobileTabConfiguration(tabs: tabs)
            }
        )) {
            Label(tab.title, systemImage: tab.systemImage)
        }
        .frame(minHeight: 44)
        .disabled(!MobileTabConfiguration.allowedCount.contains(nextCount))
    }
}


private struct MobileScrobbleSection: View {
    @ObservedObject var playback: MobilePlaybackController

    var body: some View {
        Section {
            NavigationLink {
                MobileScrobblePreferences(playback: playback)
            } label: {
                LabeledContent("Last.fm & ListenBrainz", value: playback.scrobbleStatusSummary)
            }
            if playback.pendingScrobbleCount > 0 {
                LabeledContent("Pending scrobbles", value: playback.pendingScrobbleCount.formatted())
            }
        } header: {
            Text("Scrobbling (Optional)").textCase(nil)
        } footer: {
            Text("Off by default. Nothing is sent unless you turn it on.")
        }
    }
}

private struct MobileScrobblePreferences: View {
    @ObservedObject var playback: MobilePlaybackController
    @State private var draft: MobileScrobbleSettings
    @State private var message: String?
    @State private var confirmsTurningOff = false
    @Environment(\.dismiss) private var dismiss

    private var hasChanges: Bool { draft != playback.scrobbleSettings }

    init(playback: MobilePlaybackController) {
        self.playback = playback
        _draft = State(initialValue: playback.unsavedScrobbleSettings ?? playback.scrobbleSettings)
    }

    var body: some View {
        MobileForm {
            Section {
                LabeledContent("Active services", value: playback.scrobbleStatusSummary)
            } header: {
                HStack(spacing: 6) {
                    Text("Status")
                    MobileInfoPopoverButton(
                        title: String(localized: "Scrobbling Privacy"),
                        message: String(localized: "Off by default. When you turn on a service and save, it receives your song titles, artists, albums and listening times, including plays that are still waiting to be sent.")
                    )
                }
            } footer: {
                Text("Off by default. Nothing is sent unless you turn it on.")
            }

            Section {
                Toggle("ListenBrainz", isOn: $draft.configuration.listenBrainzEnabled)
                if draft.configuration.listenBrainzEnabled {
                    TextField("HTTPS server URL", text: $draft.listenBrainzServer)
                        .keyboardType(.URL)
                        .onChange(of: draft.listenBrainzServer) { _, _ in
                            // Never carry a saved token to a different server.
                            if draft.listenBrainzServer != playback.scrobbleSettings.listenBrainzServer {
                                draft.configuration.listenBrainzToken = ""
                            }
                        }
                    SecureField("User token", text: $draft.configuration.listenBrainzToken)
                }
            } footer: {
                Text("If you use your own ListenBrainz server, enter its address (https://…) before your token.")
            }

            Section {
                Toggle("Last.fm", isOn: $draft.configuration.lastFMEnabled)
                if draft.configuration.lastFMEnabled {
                    SecureField("API key", text: $draft.configuration.lastFMAPIKey)
                    SecureField("API secret", text: $draft.configuration.lastFMAPISecret)
                    SecureField("Session key", text: $draft.configuration.lastFMSessionKey)
                }
            } footer: {
                Text("Last.fm accepts your plays only with all three keys. They stay in this device’s Keychain.")
            }

            Section {
                Button("Save Scrobbling Settings") { save(draft) }
                    .disabled(draft == playback.scrobbleSettings)
                if !playback.scrobbleSettings.activeServices.isEmpty {
                    Button("Turn Off All Scrobbling", role: .destructive) { confirmsTurningOff = true }
                        .confirmationDialog(
                            "Turn off all scrobbling?", isPresented: $confirmsTurningOff, titleVisibility: .visible
                        ) {
                            Button("Turn Off All Scrobbling", role: .destructive) { save(MobileScrobbleSettings()) }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("Your saved tokens and keys are deleted from this device. Pending listens are kept.")
                        }
                }
                if let message { Text(message).font(.footnote) }
            } footer: {
                Text("Changes take effect when you save. Turning off a service deletes its keys from this device. Plays that were not sent yet are kept.")
            }

            Section("Offline Queue") {
                LabeledContent("Pending", value: playback.pendingScrobbleCount.formatted())
                Button {
                    Task { await playback.flushPendingScrobblesNow() }
                } label: {
                    Label(playback.syncingScrobbles ? "Syncing…" : "Sync Pending Scrobbles",
                          systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(playback.syncingScrobbles || draft != playback.scrobbleSettings ||
                          !playback.pendingScrobbles.contains { playback.scrobbleSettings.activeServices.contains($0.service) })
                if let status = playback.scrobbleMessage {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(playback.pendingScrobbles) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(.headline)
                        Text("\(item.artist) · \(item.service == .lastFM ? "Last.fm" : "ListenBrainz")")
                        Text(item.playedAt, format: .dateTime.month().day().hour().minute())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .mobileGroupedListSurface()
        .navigationTitle("Scrobbling")
        // Going back would throw typed keys away without a word. Cancel and Save say what happens.
        .navigationBarBackButtonHidden(hasChanges)
        .interactiveDismissDisabled(hasChanges)
        .toolbar {
            if hasChanges {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        draft = playback.scrobbleSettings
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(draft) }
                }
            }
        }
        // The sidebar of the iPad leads to another page without asking. What was typed is there again on the way back.
        .onDisappear {
            let unsaved = hasChanges ? draft : nil
            if playback.unsavedScrobbleSettings != unsaved { playback.unsavedScrobbleSettings = unsaved }
        }
    }

    private func save(_ settings: MobileScrobbleSettings) {
        do {
            try playback.updateScrobbleConfiguration(settings.configuration, listenBrainzServer: settings.listenBrainzServer)
            draft = playback.scrobbleSettings
            message = String(localized: "Saved. Scrobbling is \(playback.scrobbleStatusSummary).")
        } catch {
            message = error.plainText
        }
    }
}
