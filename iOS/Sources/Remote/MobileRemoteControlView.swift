import SwiftUI
import SonoKeepCore
import SonoKeepSync

/// Native iPhone & iPad Remote Control for SonoKeep on macOS ("SonoKeep Remote" + Studio Link).
/// Supports encrypted SKS2 TLS-PSK Studio Link Console alongside upgraded local Wi-Fi HTTP Remote
/// with interactive playback scrubbing, album artwork, HAL output switching, EQ bypass toggle,
/// and persistent connection lifecycle across tab navigation.
public struct MobileRemoteControlView: View {
    @ObservedObject private var client: MobileRemoteControlClient
    @ObservedObject private var studioLink: StudioLinkSessionController

    @State private var searchText: String = ""
    @State private var draftVolume: Double = 1
    @State private var isDraggingVolume = false
    @State private var volumeCommit: UUID?
    @State private var draftElapsed: Double = 0
    @State private var isScrubbingElapsed = false
    @State private var scrubbedSong: UUID?
    @State private var seekCommitToken: UUID?
    @State private var showsToken = false
    @State private var confirmingForget = false
    @State private var viewerID = UUID()
    @State private var isShown = false

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.nowPlayingLibrary) private var library
    @Environment(\.mobileSyncManager) private var syncManager

    public init(
        client: MobileRemoteControlClient = .shared,
        studioLink: StudioLinkSessionController = .shared
    ) {
        self.client = client
        self.studioLink = studioLink
    }

    public var body: some View {
        MobileList {
            studioLinkEntrySection

            if !client.canDisconnect { nearbySection }
            connectionSection

            // One missed answer must not take the page away and bring it back a moment later.
            if client.keepsMacOnPage {
                nowPlayingSection
                    .disabled(!client.isConnected)
                halAndDSPQuickControlsSection
                macSearchSection
                if !client.snapshot.queue.isEmpty {
                    Section("Mac Up Next (\(client.snapshot.queue.count))") {
                        // The same song can be in the queue twice.
                        ForEach(Array(client.snapshot.queue.enumerated()), id: \.offset) { _, item in
                            Button {
                                Task { await client.send(.init(action: .playTrack, trackID: item.id)) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .foregroundStyle(Color.primary)
                                            .lineLimit(1)
                                        Text("\(item.artist) · \(item.album)")
                                            .font(.caption)
                                            .foregroundStyle(Color.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if !item.formatBadge.isEmpty {
                                        Text(item.formatBadge)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(Color.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .disabled(!client.isConnected)
                }
            }
        }
        .listStyle(.insetGrouped)
        .mobileGroupedListSurface()
        .navigationTitle("Mac Remote")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            isShown = true
            client.beginViewing(viewerID: viewerID)
            syncManager?.beginDiscovery(for: viewerID)
            if !isDraggingVolume, volumeCommit == nil {
                draftVolume = Double(client.snapshot.volume)
            }
            if !isScrubbingElapsed, seekCommitToken == nil {
                draftElapsed = client.snapshot.elapsedSeconds
            }
        }
        .onDisappear {
            // Keep active Mac connection alive across tab navigation; stop Bonjour discovery when off-screen.
            isShown = false
            client.endViewing(viewerID: viewerID, windowIsPutAway: false)
            syncManager?.endDiscovery(for: viewerID)
            showsToken = false
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { showsToken = false }
            guard isShown else { return }
            if phase == .active {
                client.beginViewing(viewerID: viewerID)
            } else {
                client.endViewing(viewerID: viewerID, windowIsPutAway: true)
            }
        }
        .onChange(of: client.connectionState) { _, state in
            if state != .connected {
                isDraggingVolume = false
                isScrubbingElapsed = false
                volumeCommit = nil
                seekCommitToken = nil
            }
            if client.canDisconnect { showsToken = false }
            if !isDraggingVolume, volumeCommit == nil { draftVolume = Double(client.snapshot.volume) }
        }
        .onChange(of: client.snapshot.volume) { _, newVol in
            guard !isDraggingVolume, volumeCommit == nil else { return }
            draftVolume = Double(newVol)
        }
        .onChange(of: client.snapshot.elapsedSeconds) { _, newElapsed in
            guard !isScrubbingElapsed, seekCommitToken == nil else { return }
            draftElapsed = newElapsed
        }
    }

    // MARK: - Encrypted Studio Link Entry

    private var studioLinkEntrySection: some View {
        Section {
            NavigationLink {
                StudioLinkConsoleView(console: studioLink)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "lock.shield.fill")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Studio Link")
                            .font(.headline)
                        Text(studioLink.connectionState.isConnected
                             ? "Connected · Live meters, output choice and handoff"
                             : "See live meters, choose the Mac's output and move your music between devices")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            if studioLink.connectionState.isConnected {
                Button("Disconnect Studio Link", role: .destructive) {
                    studioLink.disconnect()
                }
            }
        } header: {
            Text("Encrypted Studio Link")
        }
    }

    private var nearbySection: some View {
        Section("Nearby Macs") {
            ForEach(client.nearbyMacs) { mac in
                Button {
                    showsToken = false
                    client.select(mac)
                } label: {
                    HStack {
                        Label(mac.name, systemImage: "desktopcomputer")
                            .font(.headline)
                        Spacer()
                        Image(systemName: "chevron.right").accessibilityHidden(true)
                    }
                    .frame(minHeight: MobileDesignTokens.minTapTarget)
                    .contentShape(Rectangle())
                }
                .accessibilityHint("Uses the advertised address and connects if already paired.")
            }
            if client.nearbyMacs.isEmpty {
                Text(client.discoveryMessage ?? String(localized: "No Macs found yet. You can also enter an address below."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var connectionSection: some View {
        Section {
            if client.canDisconnect {
                HStack {
                    switch client.connectionState {
                    case .connected:
                        Label("Connected", systemImage: "checkmark.circle.fill")
                    case .connecting:
                        ProgressView()
                        Text("Connecting…")
                    case .reconnecting:
                        ProgressView()
                        Text("Reconnecting…")
                    default: EmptyView()
                    }
                    Spacer()
                    Button {
                        client.disconnect()
                        if studioLink.connectionState.isConnected {
                            studioLink.disconnect()
                        }
                    } label: {
                        Text("Disconnect")
                            .frame(minHeight: MobileDesignTokens.minTapTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                }
            } else {
                TextField("Mac hostname or IP", text: $client.hostAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Port (default 45340)", text: $client.portText)
                    .keyboardType(.numberPad)
                HStack {
                    Group {
                        if showsToken {
                            TextField("Pairing Token", text: $client.pairingToken)
                        } else {
                            SecureField("Pairing Token", text: $client.pairingToken)
                        }
                    }
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                    .privacySensitive()
                    Button { showsToken.toggle() } label: {
                        Image(systemName: showsToken ? "eye.slash" : "eye")
                            .frame(width: MobileDesignTokens.minTapTarget, height: MobileDesignTokens.minTapTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(showsToken ? "Hide pairing token" : "Show pairing token")
                }

                // A Mac picked in the list fills in its address. Without a token nothing else happens yet.
                if !client.hostAddress.isEmpty, client.pairingToken.isEmpty {
                    Text("Enter the pairing token shown on your Mac.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Button("Connect to Mac") { client.connectAndStartPolling() }
                    .disabled(client.hostAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || client.pairingToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let err = client.lastError {
                Text(err).font(.footnote).foregroundStyle(.criticalInk)
            }
            if let message = client.storageMessage {
                Text(message).font(.footnote).foregroundStyle(.criticalInk)
            }
            if client.canForget {
                Button("Forget Mac", role: .destructive) { confirmingForget = true }
                    .confirmationDialog("Remove the saved Mac and token from this device?",
                                        isPresented: $confirmingForget, titleVisibility: .visible) {
                        Button("Forget Mac", role: .destructive) {
                            client.forgetMac()
                            if studioLink.connectionState.isConnected {
                                studioLink.disconnect()
                            }
                            searchText = ""
                            showsToken = false
                        }
                        Button("Cancel", role: .cancel) {}
                    }
            }
        } header: {
            HStack(spacing: 6) {
                Text("Local Wi-Fi Connection")
                MobileInfoPopoverButton(
                    title: "Local Wi-Fi HTTP Remote",
                    message: "Turn on Remote Control in SonoKeep on your Mac under Settings ▸ Integrations. This connection is not encrypted, so use it only on Wi-Fi you trust, or use Studio Link above. It stays connected until you tap Disconnect."
                )
            }
        } footer: {
            if !client.canDisconnect {
                Text("Not encrypted, so use it only on Wi-Fi you trust. Studio Link above is encrypted.")
            }
        }
    }

    private var nowPlayingSection: some View {
        let s = client.snapshot
        let matchedTrack = s.trackID.flatMap { library?.track(by: $0) }
        let duration = max(1.0, s.durationSeconds)
        let displayedElapsed = (isScrubbingElapsed || seekCommitToken != nil) ? draftElapsed : min(duration, max(0, s.elapsedSeconds))

        return Section("Now Playing on \(s.hostName.isEmpty ? "Mac" : s.hostName)") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    MobileArtworkImage(
                        artworkHash: s.artworkHash ?? matchedTrack?.artworkHash,
                        trackFilePath: matchedTrack?.artworkFallbackFilePath,
                        size: 64,
                        cornerRadius: MobileDesignTokens.artworkCompactRadius,
                        showsBorder: true
                    )
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(s.title)
                            .font(.headline)
                            .lineLimit(1)
                        Text(s.album.isEmpty ? s.artist : "\(s.artist) · \(s.album)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if !s.formatBadge.isEmpty {
                            Text(s.formatBadge)
                                .font(.caption2.monospaced().weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.15), in: Capsule())
                        }
                    }
                    Spacer(minLength: 0)
                }

                if s.durationSeconds > 1 {
                    VStack(spacing: 4) {
                        Slider(
                            value: Binding(
                                get: { displayedElapsed },
                                set: { draftElapsed = $0 }
                            ),
                            in: 0...duration
                        ) { editing in
                            isScrubbingElapsed = editing
                            if editing {
                                seekCommitToken = nil
                                draftElapsed = s.elapsedSeconds
                                scrubbedSong = client.snapshot.trackID
                            } else if let target = StudioTimeline.seekTarget(
                                position: draftElapsed, startedOn: scrubbedSong, nowPlaying: client.snapshot.trackID
                            ) {
                                commitSeek(target)
                            } else {
                                // The Mac went on to the next song under the finger.
                                draftElapsed = client.snapshot.elapsedSeconds
                            }
                        }
                        .accessibilityLabel("Mac playback position")
                        .accessibilityValue("\(MobileLibraryFormatting.trackDuration(displayedElapsed)) of \(MobileLibraryFormatting.trackDuration(duration))")
                        .accessibilityAdjustableAction { direction in
                            let delta: Double = direction == .increment ? 15 : -15
                            let target = min(duration, max(0, displayedElapsed + delta))
                            commitSeek(target)
                        }

                        HStack {
                            Text(MobileLibraryFormatting.trackDuration(displayedElapsed))
                            Spacer()
                            Text("−\(MobileLibraryFormatting.trackDuration(max(0, duration - displayedElapsed)))")
                        }
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) {
                        shuffleButton(s)
                        Spacer(minLength: 0)
                        playbackButtons(s)
                        Spacer(minLength: 0)
                        repeatButton(s)
                    }
                    VStack(spacing: 4) {
                        playbackButtons(s)
                        HStack {
                            shuffleButton(s)
                            repeatButton(s)
                        }
                    }
                }

                HStack(spacing: 10) {
                    transportButton(.toggleMute, icon: s.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                    label: s.isMuted ? String(localized: "Unmute") : String(localized: "Mute"), value: s.isMuted ? String(localized: "Muted") : String(localized: "Sound on"))
                    Slider(value: $draftVolume, in: 0...1) { editing in
                        isDraggingVolume = editing
                        if !editing { commitVolume() }
                    }
                    .disabled(volumeCommit != nil)
                    .accessibilityLabel("Mac volume")
                    .accessibilityValue(draftVolume.formatted(.percent.precision(.fractionLength(0))))
                    .accessibilityAdjustableAction { direction in
                        guard volumeCommit == nil else { return }
                        switch direction {
                        case .increment: draftVolume = min(1, draftVolume + 0.05)
                        case .decrement: draftVolume = max(0, draftVolume - 0.05)
                        @unknown default: return
                        }
                        commitVolume()
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - HAL Output Selector & EQ Bypass (via Paired TLS-PSK Studio Link)

    private var halAndDSPQuickControlsSection: some View {
        Section("Mac Output & DSP") {
            if studioLink.availableOutputDevices.isEmpty {
                HStack {
                    Text("Mac Output")
                    Spacer()
                    if studioLink.connectionState.isConnected {
                        Text("No Mac outputs reported")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if let syncManager, !syncManager.pairedPeers.isEmpty {
                        Button("Load Outputs") {
                            Task { await connectStudioLinkIfNeeded() }
                        }
                        .buttonStyle(.borderless)
                        .disabled(studioLink.connectionState == .connecting)
                    } else {
                        Text("Pair in Mac Sync")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Picker(
                    "Mac Output",
                    selection: Binding<String>(
                        get: {
                            studioLink.currentOutputUID
                                ?? studioLink.availableOutputDevices.first(where: { $0.isActive })?.uid
                                ?? studioLink.availableOutputDevices.first?.uid
                                ?? ""
                        },
                        set: { nextUID in
                            guard !nextUID.isEmpty, nextUID != studioLink.currentOutputUID else { return }
                            Task {
                                await ensureStudioLinkAndSend(
                                    StudioLinkControlCommand(action: .selectOutputDevice, stringValue: nextUID)
                                )
                            }
                        }
                    )
                ) {
                    ForEach(studioLink.availableOutputDevices, id: \.uid) { device in
                        Text(device.name).tag(device.uid)
                    }
                }
            }

            Toggle(
                "Bypass Mac EQ",
                isOn: Binding(
                    get: { studioLink.eqBypassed },
                    set: { desired in
                        Task {
                            await connectStudioLinkIfNeeded()
                            guard studioLink.connectionState.isConnected else { return }
                            // Only send toggle if Mac's confirmed bypass state differs from the requested state.
                            guard studioLink.eqBypassed != desired else { return }
                            _ = await studioLink.sendControl(
                                StudioLinkControlCommand(action: .toggleEQBypass, doubleValue: desired ? 1.0 : 0.0)
                            )
                        }
                    }
                )
            )
            .disabled((syncManager?.pairedPeers.isEmpty ?? true) && !studioLink.connectionState.isConnected)

            if let error = studioLink.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.criticalInk)
            }
        }
    }

    private func connectStudioLinkIfNeeded() async {
        guard !studioLink.connectionState.isConnected,
              let syncManager,
              let peer = syncManager.pairedPeers.first(where: { syncManager.isPeerInRange($0.peerID) })
                ?? syncManager.pairedPeers.first else {
            return
        }
        await studioLink.connect(peer: peer, using: syncManager)
    }

    private func ensureStudioLinkAndSend(_ command: StudioLinkControlCommand) async {
        await connectStudioLinkIfNeeded()
        guard studioLink.connectionState.isConnected else { return }
        _ = await studioLink.sendControl(command)
    }

    private func commitSeek(_ target: Double) {
        guard client.isConnected else { return }
        let token = UUID()
        seekCommitToken = token
        draftElapsed = max(0, target)
        Task {
            await client.send(.init(action: .seek, seconds: draftElapsed))
            guard seekCommitToken == token else { return }
            seekCommitToken = nil
            if !isScrubbingElapsed {
                draftElapsed = client.snapshot.elapsedSeconds
            }
        }
    }

    private func commitVolume() {
        guard client.isConnected, volumeCommit == nil else { return }
        let id = UUID()
        let value = Float(draftVolume)
        volumeCommit = id
        Task {
            await client.send(.init(action: .setVolume, volume: value))
            guard volumeCommit == id else { return }
            volumeCommit = nil
            // Success returns the Mac's actual volume. On failure the last confirmed snapshot remains.
            if !isDraggingVolume { draftVolume = Double(client.snapshot.volume) }
        }
    }

    private func playbackButtons(_ s: RemoteNowPlayingSnapshot) -> some View {
        HStack(spacing: 0) {
            transportButton(.previous, icon: "backward.fill", label: String(localized: "Previous track"))
            transportButton(MobileRemoteControlClient.playPauseAction(isPlaying: s.isPlaying), icon: s.isPlaying ? "pause.circle.fill" : "play.circle.fill",
                            label: s.isPlaying ? String(localized: "Pause") : String(localized: "Play"), value: s.isPlaying ? String(localized: "Playing") : String(localized: "Paused"))
            transportButton(.next, icon: "forward.fill", label: String(localized: "Next track"))
        }
    }

    private func shuffleButton(_ s: RemoteNowPlayingSnapshot) -> some View {
        transportButton(.toggleShuffle, icon: "shuffle", label: String(localized: "Shuffle"),
                        value: s.shuffleEnabled ? String(localized: "On") : String(localized: "Off"), active: s.shuffleEnabled)
    }

    private func repeatButton(_ s: RemoteNowPlayingSnapshot) -> some View {
        transportButton(.cycleRepeat, icon: s.repeatMode == "one" ? "repeat.1" : "repeat", label: String(localized: "Repeat"),
                        value: s.repeatMode == "one" ? String(localized: "One track") : (s.repeatMode == "off" ? String(localized: "Off") : String(localized: "All Tracks")),
                        active: s.repeatMode != "off")
    }

    private func transportButton(_ action: RemoteControlCommandPayload.Action, icon: String,
                                 label: String, value: String = "", active: Bool = false) -> some View {
        let play = action == .play || action == .pause
        let size: CGFloat = play ? 56 : MobileDesignTokens.minTapTarget
        return Button {
            Task { await client.send(.init(action: action)) }
        } label: {
            Image(systemName: icon)
                .font(.system(size: play ? 40 : 19, weight: .semibold))
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .frame(width: size, height: size)
                .background(active ? Color.accentColor.opacity(0.16) : Color.clear, in: Circle())
                .overlay(alignment: .topTrailing) {
                    if active {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.accentColor)
                            .background(.background, in: Circle())
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var macSearchSection: some View {
        Section("Search Mac Library") {
            HStack {
                TextField("Search tracks, artists, albums…", text: $searchText)
                    .submitLabel(.search)
                    .onSubmit {
                        Task { await client.searchMacLibrary(query: searchText) }
                    }
                Button("Search") {
                    Task { await client.searchMacLibrary(query: searchText) }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .disabled(!client.isConnected || searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if client.isSearching {
                ProgressView("Searching…")
            } else if client.searchResults.isEmpty, !client.searchedQuery.isEmpty {
                ContentUnavailableView.search(text: client.searchedQuery)
            }

            ForEach(client.searchResults) { item in
                HStack {
                    Button {
                        Task { await client.send(.init(action: .playTrack, trackID: item.id)) }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .foregroundStyle(Color.primary)
                                .lineLimit(1)
                            Text("\(item.artist) · \(item.album)")
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.borderless)
                    Spacer()
                    Button {
                        Task { await client.send(.init(action: .enqueueNext, trackID: item.id)) }
                    } label: {
                        Image(systemName: "text.insert")
                            .frame(width: MobileDesignTokens.minTapTarget, height: MobileDesignTokens.minTapTarget)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Play \(item.title) next")
                }
                .disabled(!client.isConnected)
            }
        }
    }
}
