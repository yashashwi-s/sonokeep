import SwiftUI
import SonoKeepCore
import SonoKeepSync

/// Detail screen for managing paired Macs, live Wi-Fi transfer progress, background resume status,
/// disk-full recovery, explicit-consent removals, keep-awake, overnight charging top-up, and scope.
public struct MacSyncDetailView: View {
    @ObservedObject private var syncManager: MobileSyncManager

    @State private var isShowingPairingSheet = false
    @State private var peerPendingUnpair: SyncPeerRecord?
    @State private var isShowingConfirmRemovalAlert = false
    @State private var removalErrorMessage: String?

    public init(syncManager: MobileSyncManager) {
        self.syncManager = syncManager
    }

    public var body: some View {
        List {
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
        .navigationTitle("Mac Sync")
        .toolbar {
            if !syncManager.pairedPeers.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isShowingPairingSheet = true
                    } label: {
                        Label("Pair Another Mac", systemImage: "plus")
                    }
                    .accessibilityLabel("Pair another Mac")
                }
            }
        }
        .sheet(isPresented: $isShowingPairingSheet) {
            MacSyncPairingSheet(syncManager: syncManager)
        }
        .confirmationDialog(
            "Unpair \(peerPendingUnpair?.displayName ?? "Mac")",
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
            Text("Unpairing removes this device's sync key. Your downloaded songs remain on this device.")
        }
        .alert(
            "Remove \(syncManager.pendingDeletions.count) \(syncManager.pendingDeletions.count == 1 ? "Song" : "Songs")",
            isPresented: $isShowingConfirmRemovalAlert
        ) {
            Button("Remove from Device", role: .destructive) {
                let ids = Set(syncManager.pendingDeletions.map(\.trackID))
                Task {
                    do {
                        _ = try await syncManager.confirmPendingDeletions(ids)
                    } catch {
                        removalErrorMessage = error.localizedDescription
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("These songs left your Mac sync scope. Removing them deletes the copies on this device while leaving your Mac library untouched.")
        }
        .alert(
            "Removal Failed",
            isPresented: Binding(
                get: { removalErrorMessage != nil },
                set: { if !$0 { removalErrorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { removalErrorMessage = nil }
        } message: {
            Text(removalErrorMessage ?? "")
        }
        .onAppear {
            syncManager.startDiscovery()
        }
        .task {
            await syncManager.refreshScopeCatalog()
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
                    Text(syncManager.phase.statusLine)
                        .font(.body.weight(.medium))
                        .monospacedDigit()
                }

                switch syncManager.phase {
                case .syncing(let completed, let total, let bps, let trackTitle):
                    if total > 0 {
                        ProgressView(value: Double(completed), total: Double(max(1, total)))
                            .accessibilityLabel("Sync progress")
                            .accessibilityValue("\(completed) of \(total) tracks")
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
                            Text(String(format: "%.1f MB/s", bps / 1_048_576.0))
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button("Cancel Sync", role: .destructive) {
                        syncManager.cancelSync()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                case .pausedBackground:
                    Button("Resume Sync") {
                        Task { await syncManager.syncNow() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                case .storageFull(_, let availableBytes):
                    Text("Available on device: \(formattedByteCount(availableBytes))")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)

                    NavigationLink("Adjust Sync Scope or Save Space") {
                        MobileSyncScopeEditorView(syncManager: syncManager)
                    }
                    .font(.footnote.weight(.medium))

                case .error:
                    Button("Try Again") {
                        Task { await syncManager.syncNow() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                default:
                    if let lastSync = syncManager.lastSyncDate {
                        Text("Last synced \(lastSync.formatted(.relative(presentation: .named)))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if let unsupportedNotice = syncManager.skippedUnsupportedSummary {
                    Text(unsupportedNotice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
            }
            .padding(.vertical, 4)
        }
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
                                    Text(inRange ? "In range" : "Not in range")
                                        .foregroundStyle(inRange ? .green : .secondary)
                                    if !peer.deviceModel.isEmpty {
                                        Text("· \(peer.deviceModel)")
                                            .foregroundStyle(.secondary)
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

                        HStack(spacing: 12) {
                            Button("Sync Now") {
                                Task { await syncManager.syncNow() }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(isCurrentlySyncing)

                            Button("Unpair", role: .destructive) {
                                peerPendingUnpair = peer
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isCurrentlySyncing)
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

            HStack(spacing: 12) {
                Button("Keep on Device") {
                    let ids = Set(syncManager.pendingDeletions.map(\.trackID))
                    syncManager.dismissPendingDeletions(ids)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Remove from Device", role: .destructive) {
                    isShowingConfirmRemovalAlert = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.vertical, 4)
        } header: {
            Text("Removed from Mac Scope (\(syncManager.pendingDeletions.count))")
        } footer: {
            Text("SonoKeep never removes songs automatically. Confirm if you want to free space on this device.")
        }
    }

    // MARK: - Scope Summary Section

    private var scopeSection: some View {
        Section("What Syncs") {
            NavigationLink {
                MobileSyncScopeEditorView(syncManager: syncManager)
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

            if syncManager.estimatedTransferBytes > 0 || syncManager.matchedTrackCount > 0 {
                LabeledContent("Estimated Scope") {
                    Text("\(syncManager.matchedTrackCount) songs · \(formattedByteCount(syncManager.estimatedTransferBytes))")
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
                "Keep screen awake while syncing",
                isOn: Binding(
                    get: { syncManager.scope.keepScreenAwakeWhileSyncing },
                    set: { newValue in
                        var updated = syncManager.scope
                        updated.keepScreenAwakeWhileSyncing = newValue
                        Task { await syncManager.updateScope(updated) }
                    }
                )
            )

            Toggle(
                "Overnight charging top-up",
                isOn: Binding(
                    get: { syncManager.scope.allowOvernightChargingTopUp },
                    set: { newValue in
                        var updated = syncManager.scope
                        updated.allowOvernightChargingTopUp = newValue
                        Task { await syncManager.updateScope(updated) }
                    }
                )
            )

            Toggle("Auto-sync when Mac is in range", isOn: $syncManager.autoSyncEnabled)
        } header: {
            Text("Options")
        } footer: {
            Text("Overnight top-up runs only while connected to power and Wi-Fi. Screen keep-awake turns off automatically when sync finishes or pauses.")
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
            return syncManager.lastSyncDate != nil || syncManager.skippedUnsupportedSummary != nil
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
        case .idle: return .secondary
        case .searching, .pairing, .syncing: return .accentColor
        case .pausedBackground: return .orange
        case .storageFull, .error: return .red
        }
    }

    private var scopeSummaryText: String {
        let s = syncManager.scope
        var parts: [String] = []
        if s.syncEntireLibrary {
            parts.append("Entire Library")
        } else {
            if !s.albumKeys.isEmpty {
                parts.append("\(s.albumKeys.count) \(s.albumKeys.count == 1 ? "album" : "albums")")
            }
            if !s.artistNames.isEmpty {
                parts.append("\(s.artistNames.count) \(s.artistNames.count == 1 ? "artist" : "artists")")
            }
            let totalPlaylists = s.manualPlaylistIDs.count + s.smartPlaylistIDs.count
            if totalPlaylists > 0 {
                parts.append("\(totalPlaylists) \(totalPlaylists == 1 ? "playlist" : "playlists")")
            }
            if let mp = s.includeMostPlayedCount, mp > 0 {
                parts.append("Top \(mp) most played")
            }
            if let ra = s.includeRecentlyAddedCount, ra > 0 {
                parts.append("\(ra) recently added")
            }
            if parts.isEmpty {
                parts.append("No items selected")
            }
        }
        if let limit = s.spaceLimitBytes, limit > 0 {
            parts.append("Limit \(formattedByteCount(limit))")
        }
        if s.saveSpaceTranscodeAAC256 {
            parts.append("AAC 256")
        }
        return parts.joined(separator: " · ")
    }

    private func formattedByteCount(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }
}
