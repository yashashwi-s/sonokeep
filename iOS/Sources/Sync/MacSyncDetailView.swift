import SwiftUI
import UIKit
import SonoKeepCore
import SonoKeepSync

/// Detail screen for managing paired Macs, live Wi-Fi transfer progress, background resume status,
/// disk-full recovery, explicit-consent removals, keep-awake, overnight charging top-up, and scope.
public struct MacSyncDetailView: View {
    @ObservedObject private var syncManager: MobileSyncManager

    @State private var isShowingPairingSheet = false
    @State private var isChoosingWhatSyncs = false
    @State private var viewerID = UUID()
    @State private var peerPendingUnpair: SyncPeerRecord?
    @State private var pendingRemovalIDs: Set<UUID> = []
    @StateObject private var removal = LibraryChange()
    @State private var refreshStatus = UIApplication.shared.backgroundRefreshStatus
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(syncManager: MobileSyncManager) {
        self.syncManager = syncManager
    }

    public var body: some View {
        MobileList {
            if !syncManager.pairedPeers.isEmpty || isStatusNotable {
                statusSection
            }

            pairedMacsSection

            if !syncManager.pendingDeletions.isEmpty {
                pendingRemovalsSection
            }

            if !syncManager.pairedPeers.isEmpty {
                scopeSection
                optionsSection
            }
        }
        .listStyle(.insetGrouped)
        .mobileGroupedListSurface()
        .mobileReadableFormMargins()
        .navigationTitle("Mac Sync")
        .toolbar {
            if !syncManager.pairedPeers.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isShowingPairingSheet = true
                    } label: {
                        Label("Pair Another Mac", systemImage: "plus")
                    }
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel("Pair another Mac")
                }
            }
        }
        // Not a link inside the status: that goes away when a sync starts, and the open page with its choices with it.
        .navigationDestination(isPresented: $isChoosingWhatSyncs) {
            MobileSyncScopeEditorView(
                syncManager: syncManager,
                isPresentedAsSheet: false,
                peerID: syncManager.selectedScopePeerID
            )
        }
        .sheet(isPresented: $isShowingPairingSheet) {
            MacSyncPairingSheet(syncManager: syncManager)
                .mobileSheetTheme()
        }
        .confirmationDialog(
            "Unpair \(peerPendingUnpair?.displayName ?? "Mac")?",
            isPresented: Binding(
                get: { peerPendingUnpair != nil },
                set: { if !$0 { peerPendingUnpair = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Unpair", role: .destructive) {
                if let peer = peerPendingUnpair {
                    peerPendingUnpair = nil
                    Task { await syncManager.unpair(peerIDString: peer.peerID) }
                }
            }
            Button("Cancel", role: .cancel) {
                peerPendingUnpair = nil
            }
        } message: {
            Text("This device stops syncing with this Mac. The songs already here stay on this device. To sync again, pair with a new code.")
        }
        .libraryChangeFeedback(removal)
        .alert(
            "Remove \(countText(pendingRemovalIDs.count, "Song"))?",
            isPresented: Binding(
                get: { !pendingRemovalIDs.isEmpty },
                set: { if !$0 { pendingRemovalIDs = [] } }
            ),
            presenting: pendingRemovalIDs
        ) { ids in
            Button("Remove from Device", role: .destructive) {
                removal.perform(String(localized: "Couldn’t remove these songs")) {
                    _ = try await syncManager.confirmPendingDeletions(ids)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("These songs are no longer selected for this device. SonoKeep will remove the copies on this device. Your Mac library will stay unchanged.")
        }
        .onAppear {
            syncManager.beginDiscovery(for: viewerID)
        }
        .onDisappear {
            // Automatic sync goes on looking for the paired Mac when this page is closed.
            syncManager.endDiscovery(for: viewerID)
        }
        .task {
            await syncManager.refreshScopeCatalog()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.backgroundRefreshStatusDidChangeNotification)) { _ in
            refreshStatus = UIApplication.shared.backgroundRefreshStatus
        }
    }

    // MARK: - Status Section

    private var statusSection: some View {
        Section("Status") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: phaseSymbolName)
                        .foregroundStyle(phaseTintColor)
                        .accessibilityHidden(true)
                    Text(syncManager.phase.headline)
                        .font(.body.weight(.medium))
                        .monospacedDigit()
                }

                switch syncManager.phase {
                case .syncing(let completed, let total, let bps, let trackTitle):
                    if total > 0 {
                        ProgressView(value: Double(completed), total: Double(max(1, total)))
                            .accessibilityLabel("Sync progress")
                            .accessibilityValue("\(completed) of \(total) songs")
                    } else {
                        ProgressView()
                    }

                    HStack {
                        if let trackTitle, !trackTitle.isEmpty {
                            Text(trackTitle)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        if bps > 0 {
                            Text(transferSpeedText(bps))
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button("Cancel Sync", role: .destructive) {
                        syncManager.cancelSync()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .mobilePointerHover(.highlight)

                case .pausedBackground:
                    Button("Resume Sync") {
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                        Task { await syncManager.syncNow(preferredPeerIDString: syncManager.lastTriedPeerID) }
                    }
                    .buttonStyle(.borderedProminent)
                    .mobileProminentButtonTint()
                    .controlSize(.regular)
                    .mobilePointerHover(.highlight)

                case .storageFull(_, let availableBytes):
                    Text("Available on device: \(formattedByteCount(availableBytes))")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)

                    Button("Choose What Syncs or Save Space") {
                        isChoosingWhatSyncs = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .mobilePointerHover(.highlight)

                case .error:
                    // The sentence above says "Turn it on in Settings."
                    if syncManager.isLocalNetworkOff { openSettingsButton }
                    Button("Try Again") {
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                        Task { await syncManager.syncNow(preferredPeerIDString: syncManager.lastTriedPeerID) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .mobilePointerHover(.highlight)

                default:
                    if case .searching = syncManager.phase, !syncManager.pairedPeers.isEmpty {
                        searchHelp
                    }
                    if let lastSync = syncManager.lastSyncDate {
                        Text("Last synced \(lastSync.formatted(.relative(presentation: .named)))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let receipt = syncManager.lastSyncReceipt {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Sent to \(receipt.peerName): \(receipt.sentSummary)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("Received: \(receipt.receivedSummary)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.top, 2)
                        .accessibilityElement(children: .combine)
                    }
                }

                if let unsupportedNotice = syncManager.skippedUnsupportedSummary {
                    Text(unsupportedNotice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }

                if let failedTransfers = syncManager.failedTransferSummary {
                    Label(failedTransfers, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(palette.cautionColor)
                        .padding(.top, 2)
                }

                if let sidecarWarning = syncManager.sidecarSyncWarning {
                    Label(sidecarWarning, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(palette.cautionColor)
                        .padding(.top, 2)
                }
            }
            .padding(.vertical, 4)
        }
    }

    /// What to do while the paired Mac cannot be found.
    @ViewBuilder
    private var searchHelp: some View {
        if syncManager.isLocalNetworkOff {
            Text(MobileSyncClientError.localNetworkOff.localizedDescription)
                .font(.footnote)
                .foregroundStyle(palette.cautionColor)
            openSettingsButton
        } else {
            Text("Make sure SonoKeep is open on your Mac, both devices are on the same Wi-Fi network, and Local Network access is enabled for SonoKeep.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var openSettingsButton: some View {
        Button("Open Settings") {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .mobilePointerHover(.highlight)
    }

    // MARK: - Paired Macs Section

    private var pairedMacsSection: some View {
        Section("Paired Mac") {
            if syncManager.pairedPeers.isEmpty {
                ContentUnavailableView {
                    Label("No Paired Mac", systemImage: "laptopcomputer.and.iphone")
                } description: {
                    Text("Pair once with a 6-digit code to sync lossless music, playlists, ratings, and play counts directly over Wi-Fi.")
                } actions: {
                    Button("Pair with Mac") {
                        isShowingPairingSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .mobileProminentButtonTint()
                    .controlSize(.regular)
                    .mobilePointerHover(.highlight)
                }
                .listRowBackground(Color.clear)
            } else {
                ForEach(syncManager.pairedPeers) { peer in
                    let inRange = syncManager.isPeerInRange(peer.peerID)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            Image(systemName: "laptopcomputer")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(peer.displayName)
                                    .font(.body.weight(.semibold))
                                HStack(spacing: 6) {
                                    if inRange {
                                        Label("In range", systemImage: "checkmark.circle")
                                            .labelStyle(.titleAndIcon)
                                            .foregroundStyle(palette.primaryInk)
                                    } else {
                                        Text("Not in range")
                                            .foregroundStyle(palette.secondaryInk)
                                    }
                                    if !peer.deviceModel.isEmpty {
                                        Text("· \(peer.deviceModel)")
                                            .foregroundStyle(palette.secondaryInk)
                                    }
                                }
                                .font(.footnote)
                            }

                            Spacer(minLength: 8)
                        }

                        if let lastSync = peer.lastSyncAt {
                            Text("Last synced \(lastSync.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        let actionLayout = typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                            : AnyLayout(HStackLayout(spacing: 12))
                        actionLayout {
                            Button("Sync Now") {
                                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                                Task { await syncManager.syncNow(preferredPeerIDString: peer.peerID) }
                            }
                            .buttonStyle(.borderedProminent)
                            .mobileProminentButtonTint()
                            .controlSize(.regular)
                            .mobilePointerHover(.highlight)
                            .disabled(isCurrentlySyncing)

                            Button("Unpair", role: .destructive) {
                                peerPendingUnpair = peer
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                            .mobilePointerHover(.highlight)
                        }
                        .padding(.top, 2)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    // MARK: - Pending Removals Section (Zero Silent Deletes)

    private var pendingRemovalsSection: some View {
        Section {
            LabeledContent("Size") {
                Text(formattedByteCount(syncManager.pendingDeletions.reduce(0) { $0 + max(0, $1.fileSizeBytes) }))
                    .monospacedDigit()
            }

            let buttons = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                : AnyLayout(HStackLayout(spacing: 12))
            buttons {
                Button("Keep on Device") {
                    let ids = Set(syncManager.pendingDeletions.map(\.trackID))
                    syncManager.dismissPendingDeletions(ids)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .mobilePointerHover(.highlight)

                Button("Remove from Device", role: .destructive) {
                    pendingRemovalIDs = Set(syncManager.pendingDeletions.map(\.trackID))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .mobilePointerHover(.highlight)
            }
            .padding(.vertical, 4)

            ForEach(syncManager.pendingDeletions) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.body)
                    HStack {
                        Text(item.artist)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        if item.fileSizeBytes > 0 {
                            Text(formattedByteCount(item.fileSizeBytes))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    .font(.caption)
                }
            }
        } header: {
            Text("No Longer Selected (\(syncManager.pendingDeletions.count))")
        } footer: {
            Text("SonoKeep never removes songs automatically. Confirm if you want to free space on this device.")
        }
    }

    // MARK: - Scope Summary Section

    private var scopeSection: some View {
        Section("What Syncs") {
            if syncManager.pairedPeers.count > 1 {
                Picker("Mac", selection: Binding(
                    get: { syncManager.selectedScopePeerID ?? syncManager.pairedPeers.first?.peerID ?? "" },
                    set: { syncManager.selectedScopePeerID = $0 }
                )) {
                    ForEach(syncManager.pairedPeers) { peer in
                        Text(peer.displayName).tag(peer.peerID)
                    }
                }
            }

            NavigationLink {
                MobileSyncScopeEditorView(
                    syncManager: syncManager,
                    isPresentedAsSheet: false,
                    peerID: syncManager.selectedScopePeerID
                )
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Sync Scope")
                        .font(.body)
                    Text(scopeSummaryText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
            .mobilePointerHover(.highlight)

            if syncManager.estimatedTransferBytes > 0 || syncManager.matchedTrackCount > 0 {
                LabeledContent("Selected Music") {
                    Text("\(MobileLibraryFormatting.songCountLabel(syncManager.matchedTrackCount)) · \(formattedByteCount(syncManager.estimatedTransferBytes))")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Sync Options Section

    private var optionsSection: some View {
        Section {
            Toggle(
                "Keep Screen Awake While Syncing",
                isOn: Binding(
                    get: { syncManager.scope.keepScreenAwakeWhileSyncing },
                    set: { newValue in
                        var updated = syncManager.scope(forPeerID: syncManager.selectedScopePeerID)
                        updated.keepScreenAwakeWhileSyncing = newValue
                        Task { await syncManager.updateScope(updated, forPeerID: syncManager.selectedScopePeerID) }
                    }
                )
            )

            Toggle(
                "Sync Overnight While Charging",
                isOn: Binding(
                    get: { syncManager.scope.allowOvernightChargingTopUp },
                    set: { newValue in
                        var updated = syncManager.scope(forPeerID: syncManager.selectedScopePeerID)
                        updated.allowOvernightChargingTopUp = newValue
                        Task { await syncManager.updateScope(updated, forPeerID: syncManager.selectedScopePeerID) }
                    }
                )
            )

            if syncManager.scope.allowOvernightChargingTopUp, refreshStatus != .available {
                Label(
                    "Background App Refresh is off, so SonoKeep can’t sync overnight. Turn it on for SonoKeep in the Settings app.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.footnote)
                .foregroundStyle(palette.cautionColor)
            }

            Toggle("Auto-Sync When Mac Is in Range", isOn: $syncManager.autoSyncEnabled)
        } header: {
            Text("Options")
        } footer: {
            Text("Overnight sync runs only while this device is charging and on Wi-Fi. The screen may turn off again as soon as a sync finishes or pauses.")
        }
    }

    // MARK: - Helpers

    private var isCurrentlySyncing: Bool {
        if case .syncing = syncManager.phase { return true }
        return false
    }

    private var isStatusNotable: Bool {
        switch syncManager.phase {
        case .idle:
            return syncManager.lastSyncDate != nil
                || syncManager.skippedUnsupportedSummary != nil
                || syncManager.sidecarSyncWarning != nil
                || syncManager.failedTransferSummary != nil
        default:
            return true
        }
    }

    private var phaseSymbolName: String {
        switch syncManager.phase {
        case .idle: return "checkmark.circle"
        case .searching: return "wifi"
        case .pairing: return "key"
        case .syncing: return "arrow.triangle.2.circlepath"
        case .pausedBackground: return "pause.circle"
        case .storageFull: return "externaldrive.badge.exclamationmark"
        case .error: return "exclamationmark.triangle"
        }
    }

    private var phaseTintColor: Color {
        switch syncManager.phase {
        case .idle: return palette.secondaryInk
        case .searching, .pairing, .syncing: return palette.accentColor
        case .pausedBackground: return palette.cautionColor
        case .storageFull, .error: return palette.criticalColor
        }
    }

    private var scopeSummaryText: String {
        let s = syncManager.scope
        var parts: [String] = []
        if s.syncEntireLibrary {
            parts.append(String(localized: "Entire Library"))
        } else {
            if !s.albumKeys.isEmpty {
                parts.append(countText(s.albumKeys.count, "album"))
            }
            if !s.artistNames.isEmpty {
                parts.append(countText(s.artistNames.count, "artist"))
            }
            let totalPlaylists = s.manualPlaylistIDs.count + s.smartPlaylistIDs.count
            if totalPlaylists > 0 {
                parts.append(countText(totalPlaylists, "playlist"))
            }
            if let mp = s.includeMostPlayedCount, mp > 0 {
                parts.append(String(localized: "Top \(mp) most played"))
            }
            if let ra = s.includeRecentlyAddedCount, ra > 0 {
                parts.append(String(localized: "\(ra) recently added"))
            }
            if parts.isEmpty {
                parts.append(String(localized: "No items selected"))
            }
        }
        if let limit = s.spaceLimitBytes, limit > 0 {
            parts.append(String(localized: "Limit \(formattedByteCount(limit))"))
        }
        if s.saveSpaceTranscodeAAC256 {
            parts.append("AAC 256")
        }
        return parts.joined(separator: " · ")
    }

    private func formattedByteCount(_ bytes: Int64) -> String {
        fileSizeText(bytes)
    }
}
