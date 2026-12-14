import SwiftUI
import SonoKeepCore

/// Native iPhone & iPad Remote Control for SonoKeep on macOS ("SonoKeep Remote").
/// Lets you control your Mac's bit-perfect DAC playback, volume, queue, and library search from across the room.
public struct MobileRemoteControlView: View {
    @StateObject private var client = MobileRemoteControlClient()
    @State private var searchText: String = ""
    @State private var draftVolume: Double = 1
    @State private var isDraggingVolume = false
    @State private var volumeCommit: UUID?
    @State private var showsToken = false
    @State private var confirmingForget = false
    @Environment(\.scenePhase) private var scenePhase

    public init() {}

    public var body: some View {
        List {
            if !client.canDisconnect { nearbySection }
            connectionSection

            if client.isConnected {
                nowPlayingSection
                macSearchSection
                if !client.snapshot.queue.isEmpty {
                    Section("Mac Up Next (\(client.snapshot.queue.count))") {
                        ForEach(client.snapshot.queue) { item in
                            Button {
                                Task { await client.send(.init(action: .playTrack, trackID: item.id)) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("\(item.artist) · \(item.album)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if !item.formatBadge.isEmpty {
                                        Text(item.formatBadge)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Mac Remote")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { client.startDiscovery() }
        .onDisappear {
            client.stopDiscovery()
            client.disconnect()
            showsToken = false
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                client.startDiscovery()
            } else {
                showsToken = false
                client.stopDiscovery()
            }
        }
        .onChange(of: client.connectionState) { _, state in
            if state != .connected {
                isDraggingVolume = false
                volumeCommit = nil
            }
            if client.canDisconnect { showsToken = false }
            if !isDraggingVolume, volumeCommit == nil { draftVolume = Double(client.snapshot.volume) }
        }
        .onChange(of: client.snapshot.volume) { _, newVol in
            guard !isDraggingVolume, volumeCommit == nil else { return }
            draftVolume = Double(newVol)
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
                Text(client.discoveryMessage ?? "No Macs found yet. You can also enter an address below.")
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
                    Button { client.disconnect() } label: {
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

                Button("Connect to Mac") { client.connectAndStartPolling() }
                    .disabled(client.hostAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || client.pairingToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let err = client.lastError {
                Text(err).font(.footnote).foregroundStyle(.red)
            }
            if let message = client.storageMessage {
                Text(message).font(.footnote).foregroundStyle(.red)
            }
            if client.canForget {
                Button("Forget Mac", role: .destructive) { confirmingForget = true }
                    .confirmationDialog("Remove the saved Mac and token from this device?",
                                        isPresented: $confirmingForget, titleVisibility: .visible) {
                        Button("Forget Mac", role: .destructive) {
                            client.forgetMac()
                            searchText = ""
                            showsToken = false
                        }
                        Button("Cancel", role: .cancel) {}
                    }
            }
        } header: {
            Text("Local Wi-Fi Connection")
        } footer: {
            if !client.canDisconnect {
                Text("Enable Remote Control in SonoKeep on your Mac under Settings ▸ Integrations. Enter its pairing token here. Use only on trusted Wi-Fi. Remote commands use unencrypted HTTP.")
            }
        }
    }

    private var nowPlayingSection: some View {
        let s = client.snapshot
        return Section("Now Playing on \(s.hostName.isEmpty ? "Mac" : s.hostName)") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.title)
                            .font(.headline)
                            .lineLimit(1)
                        Text(s.album.isEmpty ? s.artist : "\(s.artist) · \(s.album)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if !s.formatBadge.isEmpty {
                        Text(s.formatBadge)
                            .font(.caption2.monospaced().weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.secondary.opacity(0.15), in: Capsule())
                    }
                }

                if s.durationSeconds > 1 {
                    ProgressView(value: min(s.durationSeconds, max(0, s.elapsedSeconds)), total: s.durationSeconds)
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
                                    label: s.isMuted ? "Unmute" : "Mute", value: s.isMuted ? "Muted" : "Sound on")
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
            transportButton(.previous, icon: "backward.fill", label: "Previous track")
            transportButton(.togglePlayPause, icon: s.isPlaying ? "pause.circle.fill" : "play.circle.fill",
                            label: s.isPlaying ? "Pause" : "Play", value: s.isPlaying ? "Playing" : "Paused")
            transportButton(.next, icon: "forward.fill", label: "Next track")
        }
    }

    private func shuffleButton(_ s: RemoteNowPlayingSnapshot) -> some View {
        transportButton(.toggleShuffle, icon: "shuffle", label: "Shuffle",
                        value: s.shuffleEnabled ? "On" : "Off", active: s.shuffleEnabled)
    }

    private func repeatButton(_ s: RemoteNowPlayingSnapshot) -> some View {
        transportButton(.cycleRepeat, icon: s.repeatMode == "one" ? "repeat.1" : "repeat", label: "Repeat",
                        value: s.repeatMode == "one" ? "One track" : (s.repeatMode == "off" ? "Off" : "All tracks"),
                        active: s.repeatMode != "off")
    }

    private func transportButton(_ action: RemoteControlCommandPayload.Action, icon: String,
                                 label: String, value: String = "", active: Bool = false) -> some View {
        let play = action == .togglePlayPause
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
            }

            ForEach(client.searchResults) { item in
                HStack {
                    Button {
                        Task { await client.send(.init(action: .playTrack, trackID: item.id)) }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text("\(item.artist) · \(item.album)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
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
            }
        }
    }
}
