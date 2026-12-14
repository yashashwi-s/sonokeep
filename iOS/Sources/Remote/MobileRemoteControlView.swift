import SwiftUI
import SonoKeepCore

/// Native iPhone & iPad Remote Control for SonoKeep on macOS ("SonoKeep Remote").
/// Lets you control your Mac's bit-perfect DAC playback, volume, queue, and library search from across the room.
public struct MobileRemoteControlView: View {
    @StateObject private var client = MobileRemoteControlClient()
    @State private var searchText: String = ""
    @State private var draftVolume: Double = 0.8

    public init() {}

    public var body: some View {
        List {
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
        .onDisappear {
            client.stopPolling()
        }
        .onChange(of: client.snapshot.volume) { _, newVol in
            draftVolume = Double(newVol)
        }
    }

    private var connectionSection: some View {
        Section {
            TextField("Mac Hostname or IP (e.g. MacBook.local)", text: $client.hostAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Port (default 45340)", text: $client.portText)
                .keyboardType(.numberPad)
            TextField("Pairing Token (from Mac Settings ▸ Integrations)", text: $client.pairingToken)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .font(.body.monospaced())

            Button(client.isConnected ? "Disconnect" : "Connect to Mac") {
                if client.isConnected {
                    client.stopPolling()
                } else {
                    client.connectAndStartPolling()
                }
            }
            .disabled(client.hostAddress.trimmingCharacters(in: .whitespaces).isEmpty || client.pairingToken.trimmingCharacters(in: .whitespaces).isEmpty)

            if let err = client.lastError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Local Wi-Fi Connection")
        } footer: {
            Text("Enable iPhone & iPad Remote Control in SonoKeep on your Mac (Settings ▸ Integrations) to obtain the pairing token.")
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

                HStack(spacing: 24) {
                    Spacer()
                    Button {
                        Task { await client.send(.init(action: .toggleShuffle)) }
                    } label: {
                        Image(systemName: "shuffle")
                            .foregroundStyle(s.shuffleEnabled ? Color.accentColor : Color.secondary)
                    }
                    .buttonStyle(.plain)

                    Button {
                        Task { await client.send(.init(action: .previous)) }
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.title3)
                    }
                    .buttonStyle(.plain)

                    Button {
                        Task { await client.send(.init(action: .togglePlayPause)) }
                    } label: {
                        Image(systemName: s.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.largeTitle)
                    }
                    .buttonStyle(.plain)

                    Button {
                        Task { await client.send(.init(action: .next)) }
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.title3)
                    }
                    .buttonStyle(.plain)

                    Button {
                        Task { await client.send(.init(action: .cycleRepeat)) }
                    } label: {
                        Image(systemName: s.repeatMode == "one" ? "repeat.1" : "repeat")
                            .foregroundStyle(s.repeatMode == "off" ? Color.secondary : Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                .padding(.vertical, 4)

                HStack(spacing: 10) {
                    Button {
                        Task { await client.send(.init(action: .toggleMute)) }
                    } label: {
                        Image(systemName: s.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    }
                    .buttonStyle(.plain)

                    Slider(value: $draftVolume, in: 0...1) { editing in
                        if !editing {
                            Task { await client.send(.init(action: .setVolume, volume: Float(draftVolume))) }
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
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
                .controlSize(.small)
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
                    Spacer()
                    Button {
                        Task { await client.send(.init(action: .enqueueNext, trackID: item.id)) }
                    } label: {
                        Image(systemName: "text.insert")
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }
}
