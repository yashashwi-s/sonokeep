import SwiftUI
import SonoKeepCore
import SonoKeepSync

/// Persistent `@MainActor` controller managing an encrypted SKS2 TLS-PSK Studio Link connection
/// to a paired Mac (`SyncClientSession`) with 30 Hz live meter polling, HAL output selection,
/// EQ bypass toggle, and one-tap cross-device queue handoff.
@MainActor
public final class StudioLinkSessionController: ObservableObject {
    public static let shared = StudioLinkSessionController()

    public enum ConnectionState: Equatable {
        case disconnected
        case connecting
        case connected(peerID: String, peerName: String)
        case failed(String)

        public var isConnected: Bool {
            if case .connected = self { return true }
            return false
        }
    }

    @Published public private(set) var connectionState: ConnectionState = .disconnected
    @Published public private(set) var meters: StudioLinkMeterPayload = StudioLinkMeterPayload()
    @Published public private(set) var selectedPeerID: String?
    @Published public private(set) var eqBypassed: Bool = false
    @Published public private(set) var availableOutputDevices: [String] = [
        "System Default",
        "External USB DAC",
        "Studio Monitors",
        "AirPlay Receiver"
    ]
    @Published public private(set) var lastError: String?
    @Published public private(set) var handoffStatus: String?

    private var session: SyncClientSession?
    private var meterPollTask: Task<Void, Never>?
    private var connectionGeneration: UInt64 = 0

    public init() {}

    public func connect(peer: SyncPeerRecord, using syncManager: MobileSyncManager) async {
        disconnect()
        selectedPeerID = peer.peerID
        lastError = nil
        handoffStatus = nil

        guard let newSession = syncManager.makeStudioLinkSession(forPeerID: peer.peerID) else {
            connectionState = .failed("\(peer.displayName) is not in range on local Wi-Fi.")
            lastError = "\(peer.displayName) is not in range on local Wi-Fi."
            return
        }

        connectionState = .connecting
        connectionGeneration &+= 1
        let gen = connectionGeneration

        do {
            try await newSession.connect(timeoutSeconds: 8.0)
            guard connectionGeneration == gen else {
                await newSession.disconnect()
                return
            }
            self.session = newSession
            connectionState = .connected(peerID: peer.peerID, peerName: peer.displayName)

            if let initial = try? await newSession.requestStudioLinkMeters() {
                applyIncomingMeters(initial)
            }
            start30HzMeterPolling(session: newSession, generation: gen)
        } catch {
            guard connectionGeneration == gen else { return }
            let message = UserFacingErrorFormatter.format(
                error,
                fallback: "Could not establish encrypted TLS-PSK link to \(peer.displayName)."
            )
            connectionState = .failed(message)
            lastError = message
        }
    }

    public func disconnect() {
        connectionGeneration &+= 1
        meterPollTask?.cancel()
        meterPollTask = nil
        if let existing = session {
            session = nil
            Task { await existing.disconnect() }
        }
        connectionState = .disconnected
    }

    public func sendControl(_ command: StudioLinkControlCommand) async {
        guard let session else { return }
        do {
            let updated = try await session.sendStudioLinkControl(command)
            applyIncomingMeters(updated)
            if command.action == .toggleEQBypass {
                eqBypassed.toggle()
            }
            lastError = nil
        } catch {
            lastError = UserFacingErrorFormatter.format(error, fallback: "Control command failed.")
        }
    }

    /// Requests the Mac's current queue & playhead over TLS-PSK and continues playback on this device.
    public func handOffFromMac(
        to playback: MobilePlaybackController,
        library: MobileLibraryStore,
        syncManager: MobileSyncManager
    ) async {
        guard let session else { return }
        handoffStatus = "Requesting queue from Mac…"
        lastError = nil
        do {
            _ = try? await session.sendStudioLinkControl(StudioLinkControlCommand(action: .requestHandoff))
            let requestPayload = StudioLinkHandoffPayload(
                originDeviceName: syncManager.localDisplayName,
                queueTrackIDs: [],
                currentIndex: 0,
                positionSeconds: 0,
                isPlaying: false
            )
            let remote = try await session.sendStudioLinkHandoff(requestPayload)
            let resolvedTracks = remote.queueTrackIDs.compactMap { library.track(by: $0) }
            guard !resolvedTracks.isEmpty else {
                handoffStatus = "No matching synced tracks found on this device for Mac's active queue."
                return
            }
            let safeIndex = max(0, min(resolvedTracks.count - 1, remote.currentIndex))
            await playback.play(tracks: resolvedTracks, startingAt: safeIndex)
            if remote.positionSeconds > 0.5 {
                playback.seek(to: remote.positionSeconds)
            }
            if !remote.isPlaying {
                playback.pausePlayback()
            }
            handoffStatus = "Handed off \(resolvedTracks.count) tracks from \(remote.originDeviceName.isEmpty ? "Mac" : remote.originDeviceName)."
        } catch {
            lastError = UserFacingErrorFormatter.format(error, fallback: "Could not complete handoff from Mac.")
            handoffStatus = nil
        }
    }

    /// Sends this device's active queue, playhead, and playback state to the connected Mac over TLS-PSK.
    public func sendQueueToMac(
        from playback: MobilePlaybackController,
        syncManager: MobileSyncManager
    ) async {
        guard let session else { return }
        guard !playback.queue.isEmpty else {
            handoffStatus = "Local queue is empty."
            return
        }
        handoffStatus = "Sending queue to Mac…"
        lastError = nil
        let albumKey = playback.currentTrack.map { AlbumGrouper.canonicalAlbumKey(for: $0) }
        let payload = StudioLinkHandoffPayload(
            originDeviceName: syncManager.localDisplayName,
            queueTrackIDs: playback.queue.map(\.id),
            currentIndex: playback.currentQueueIndex,
            positionSeconds: playback.currentTime,
            isPlaying: playback.isPlaying,
            albumSessionAlbumKey: albumKey,
            capturedAt: Date()
        )
        do {
            _ = try await session.sendStudioLinkHandoff(payload)
            if playback.isPlaying {
                playback.pausePlayback()
            }
            handoffStatus = "Sent \(payload.queueTrackIDs.count) tracks to Mac."
        } catch {
            lastError = UserFacingErrorFormatter.format(error, fallback: "Could not send queue to Mac.")
            handoffStatus = nil
        }
    }

    public func registerCustomOutputDevice(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !availableOutputDevices.contains(trimmed) else { return }
        availableOutputDevices.insert(trimmed, at: 0)
    }

    // MARK: - 30 Hz Polling Loop

    private func start30HzMeterPolling(session: SyncClientSession, generation: UInt64) {
        meterPollTask?.cancel()
        meterPollTask = Task { @MainActor [weak self] in
            var consecutiveErrors = 0
            while !Task.isCancelled {
                guard let self, self.connectionGeneration == generation else { return }
                do {
                    let frame = try await session.requestStudioLinkMeters()
                    guard self.connectionGeneration == generation, !Task.isCancelled else { return }
                    self.applyIncomingMeters(frame)
                    consecutiveErrors = 0
                    try? await Task.sleep(nanoseconds: 33_333_333) // 30 Hz
                } catch {
                    guard self.connectionGeneration == generation, !Task.isCancelled else { return }
                    consecutiveErrors += 1
                    if consecutiveErrors >= 10 {
                        self.connectionState = .failed("Connection to Mac interrupted.")
                        self.lastError = "Connection to Mac interrupted."
                        self.session = nil
                        return
                    }
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
        }
    }

    private func applyIncomingMeters(_ frame: StudioLinkMeterPayload) {
        meters = frame
        let name = frame.outputDeviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty && !availableOutputDevices.contains(name) {
            availableOutputDevices.insert(name, at: 0)
        }
    }
}

/// Wave N2 — Encrypted SKS2 TLS-PSK 30 Hz Live Mac Hi-Fi Console.
/// Displays dual VU/peak meters, Momentary/Short-Term/Integrated LUFS, phase correlation bar,
/// Signal Path & Bit-Perfect status, HAL output switcher, EQ bypass, and one-tap queue handoff.
public struct StudioLinkConsoleView: View {
    @ObservedObject private var console: StudioLinkSessionController
    @Environment(\.mobileSyncManager) private var syncManager
    @Environment(\.mobilePlaybackController) private var playback
    @Environment(\.nowPlayingLibrary) private var library
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isScrubbing = false
    @State private var draftSeekSeconds: Double = 0
    @State private var draftVolume: Double = 0.85
    @State private var customHALDeviceName = ""

    public init(console: StudioLinkSessionController = .shared) {
        self.console = console
    }

    private var palette: WaveKReferencePalette {
        WaveKReferencePalette.resolved(isDark: colorScheme == .dark)
    }

    private var hairline: CGFloat {
        max(0.5, 1.0 / max(1.0, displayScale))
    }

    private var vermilionLED: Color {
        Color(red: 0.85, green: 0.22, blue: 0.12)
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                connectionHeaderCard
                if console.connectionState.isConnected {
                    nowPlayingAndTransportCard
                    liveVUMetersCard
                    loudnessAndPhaseCard
                    signalPathAndHALCard
                    handoffCard
                }
            }
            .padding(16)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .background(palette.instrumentPaper.color.ignoresSafeArea())
        .foregroundStyle(palette.primaryInk.color)
        .navigationTitle("Studio Link Console")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            syncManager?.startDiscovery()
        }
    }

    // MARK: - TLS-PSK Connection Card

    private var connectionHeaderCard: some View {
        consoleCard(
            title: "STUDIO LINK · TLS 1.2 PSK",
            trailing: console.connectionState.isConnected ? "ENCRYPTED · 30 Hz" : "STANDBY"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if let syncManager {
                    if syncManager.pairedPeers.isEmpty {
                        Text("Pair with SonoKeep on your Mac in Mac Sync to unlock encrypted TLS-PSK remote control, 30 Hz live meters, HAL output switching, and one-tap handoff.")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk.color)
                    } else {
                        ForEach(syncManager.pairedPeers) { peer in
                            let inRange = syncManager.isPeerInRange(peer.peerID)
                            let isActivePeer: Bool = {
                                if case .connected(let id, _) = console.connectionState {
                                    return id == peer.peerID
                                }
                                return false
                            }()
                            HStack(spacing: 10) {
                                Image(systemName: isActivePeer ? "lock.shield.fill" : "laptopcomputer")
                                    .foregroundStyle(isActivePeer ? palette.celadonHigh.color : palette.secondaryInk.color)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(peer.displayName)
                                        .font(.subheadline.weight(.semibold))
                                    Text(isActivePeer ? "Encrypted TLS-PSK active" : (inRange ? "In range on Wi-Fi" : "Not discovered yet"))
                                        .font(.caption2)
                                        .foregroundStyle(palette.secondaryInk.color)
                                }
                                Spacer()
                                if isActivePeer {
                                    Button("Disconnect") {
                                        console.disconnect()
                                    }
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 40)
                                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.oxblood.color.opacity(0.6), lineWidth: hairline))
                                    .buttonStyle(.plain)
                                } else {
                                    Button("Connect") {
                                        Task { await console.connect(peer: peer, using: syncManager) }
                                    }
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.instrumentPaper.color)
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 40)
                                    .background(palette.primaryInk.color, in: RoundedRectangle(cornerRadius: 4))
                                    .buttonStyle(.plain)
                                    .disabled(console.connectionState == .connecting)
                                }
                            }
                        }
                    }
                } else {
                    Text("Mac Sync service unavailable in this view context.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk.color)
                }

                if let error = console.lastError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(palette.oxblood.color)
                }
            }
        }
    }

    // MARK: - Now Playing & Interactive Transport

    private var nowPlayingAndTransportCard: some View {
        let m = console.meters
        let duration = max(1.0, m.durationSeconds)
        let displayedTime = isScrubbing ? draftSeekSeconds : min(duration, max(0, m.currentTimeSeconds))

        return consoleCard(
            title: "MAC TRANSPORT",
            trailing: m.isPlaying ? "PLAYING" : "PAUSED"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(m.trackTitle.isEmpty ? "Not Playing" : m.trackTitle)
                        .font(.headline)
                        .lineLimit(1)
                    Text(m.albumName.isEmpty ? m.artistName : "\(m.artistName) · \(m.albumName)")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk.color)
                        .lineLimit(1)
                }

                if m.durationSeconds > 1 {
                    VStack(spacing: 4) {
                        Slider(
                            value: Binding(
                                get: { displayedTime },
                                set: { draftSeekSeconds = $0 }
                            ),
                            in: 0...duration
                        ) { editing in
                            isScrubbing = editing
                            if editing {
                                draftSeekSeconds = m.currentTimeSeconds
                            } else {
                                let target = draftSeekSeconds
                                Task {
                                    await console.sendControl(StudioLinkControlCommand(action: .seek, doubleValue: target))
                                }
                            }
                        }
                        .tint(palette.primaryInk.color)
                        .accessibilityLabel("Mac playback position")

                        HStack {
                            Text(MobileLibraryFormatting.trackDuration(displayedTime))
                            Spacer()
                            Text("−\(MobileLibraryFormatting.trackDuration(max(0, duration - displayedTime)))")
                        }
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(palette.secondaryInk.color)
                    }
                }

                HStack(spacing: 14) {
                    transportButton(icon: "backward.fill", label: "Previous") {
                        await console.sendControl(StudioLinkControlCommand(action: .previous))
                    }
                    transportButton(icon: m.isPlaying ? "pause.fill" : "play.fill", label: m.isPlaying ? "Pause" : "Play", prominent: true) {
                        await console.sendControl(StudioLinkControlCommand(action: .togglePlayPause))
                    }
                    transportButton(icon: "forward.fill", label: "Next") {
                        await console.sendControl(StudioLinkControlCommand(action: .next))
                    }
                    transportButton(icon: "stop.fill", label: "Stop") {
                        await console.sendControl(StudioLinkControlCommand(action: .stop))
                    }
                }
                .frame(maxWidth: .infinity)

                HStack(spacing: 10) {
                    Image(systemName: "speaker.wave.2")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk.color)
                    Slider(value: $draftVolume, in: 0...1) { editing in
                        if !editing {
                            let v = draftVolume
                            Task { await console.sendControl(StudioLinkControlCommand(action: .setVolume, doubleValue: v)) }
                        }
                    }
                    .tint(palette.steelReference.color)
                    .accessibilityLabel("Mac master volume")
                    Text("\(Int((draftVolume * 100).rounded()))%")
                        .font(.system(.caption2, design: .monospaced))
                        .frame(width: 38, alignment: .trailing)
                }
            }
        }
    }

    // MARK: - 30 Hz Dual VU & Peak Bars

    private var liveVUMetersCard: some View {
        let m = console.meters
        return consoleCard(
            title: "LIVE VU & PEAK METERS (30 Hz)",
            trailing: m.clippedSampleCount > 0 ? "CLIP \(m.clippedSampleCount)" : "HEADROOM OK"
        ) {
            VStack(alignment: .leading, spacing: 10) {
                channelMeterBar(label: "L", rmsDB: m.leftRMSdBFS, peakDB: m.leftPeakdBFS)
                channelMeterBar(label: "R", rmsDB: m.rightRMSdBFS, peakDB: m.rightPeakdBFS)

                HStack {
                    Text("−48")
                    Spacer()
                    Text("−24")
                    Spacer()
                    Text("−12")
                    Spacer()
                    Text("−6")
                    Spacer()
                    Text("0 dBFS")
                }
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(palette.secondaryInk.color)
            }
        }
    }

    private func channelMeterBar(label: String, rmsDB: Double, peakDB: Double) -> some View {
        let rmsFrac = normalizedDB(rmsDB)
        let peakFrac = normalizedDB(peakDB)
        let hot = peakDB >= -0.5

        return HStack(spacing: 8) {
            Text(label)
                .font(.system(.caption, design: .monospaced, weight: .bold))
                .frame(width: 14)

            Canvas { ctx, size in
                let trackRect = CGRect(origin: .zero, size: size)
                ctx.fill(Path(roundedRect: trackRect, cornerRadius: 2), with: .color(palette.steelReference.color.opacity(0.18)))

                let fillW = size.width * rmsFrac
                if fillW > 0 {
                    let fillRect = CGRect(x: 0, y: 0, width: fillW, height: size.height)
                    ctx.fill(Path(roundedRect: fillRect, cornerRadius: 2), with: .color(hot ? vermilionLED : palette.celadonHigh.color))
                }

                let peakX = min(size.width - 2, max(0, size.width * peakFrac))
                let peakRect = CGRect(x: peakX, y: 0, width: 2.5, height: size.height)
                ctx.fill(Path(peakRect), with: .color(hot ? vermilionLED : palette.primaryInk.color))
            }
            .frame(height: 14)

            Text(peakDB > -95 ? String(format: "%+.1f", peakDB) : "−∞")
                .font(.system(.caption2, design: .monospaced))
                .monospacedDigit()
                .frame(width: 44, alignment: .trailing)
                .foregroundStyle(hot ? vermilionLED : palette.secondaryInk.color)
        }
    }

    // MARK: - LUFS & Stereo Phase Correlation

    private var loudnessAndPhaseCard: some View {
        let m = console.meters
        let corr = max(-1.0, min(1.0, m.correlation.isFinite ? m.correlation : 0.0))

        return consoleCard(
            title: "EBU R128 LOUDNESS & CORRELATION",
            trailing: String(format: "Φ %+.2f", corr)
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    lufsCell("MOMENTARY", value: m.momentaryLUFS)
                    lufsCell("SHORT-TERM", value: m.shortTermLUFS)
                    lufsCell("INTEGRATED", value: m.integratedLUFS)
                }

                VStack(alignment: .leading, spacing: 4) {
                    GeometryReader { geo in
                        let w = max(1, geo.size.width)
                        let mid = w * 0.5
                        let pos = w * ((corr + 1.0) * 0.5)
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(palette.steelReference.color.opacity(0.18))
                            Rectangle()
                                .fill(palette.steelReference.color.opacity(0.5))
                                .frame(width: 1)
                                .offset(x: mid)
                            Rectangle()
                                .fill(corr < 0 ? palette.oxblood.color : palette.celadonHigh.color)
                                .frame(width: max(3, abs(pos - mid)), height: 10)
                                .offset(x: min(mid, pos))
                        }
                    }
                    .frame(height: 10)

                    HStack {
                        Text("−1 Out of Phase")
                        Spacer()
                        Text("0")
                        Spacer()
                        Text("+1 Mono")
                    }
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(palette.secondaryInk.color)
                }
            }
        }
    }

    // MARK: - Signal Path, HAL Output Switcher & EQ Bypass

    private var signalPathAndHALCard: some View {
        let m = console.meters
        let rateStr = m.sampleRateHz >= 1_000
            ? String(format: "%.1f kHz", m.sampleRateHz / 1_000.0)
            : "\(Int(m.sampleRateHz)) Hz"

        return consoleCard(
            title: "SIGNAL PATH & HAL OUTPUT",
            trailing: m.isBitPerfect ? "BIT-PERFECT" : "DSP ACTIVE"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(m.isBitPerfect ? palette.celadonHigh.color : palette.terracottaLow.color)
                        .frame(width: 8, height: 8)
                    Text("\(m.bitDepth)-bit / \(rateStr) · \(m.outputDeviceName.isEmpty ? "Mac Output" : m.outputDeviceName)")
                        .font(.system(.caption, design: .monospaced, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                }

                // HAL Device Switcher
                Menu {
                    ForEach(console.availableOutputDevices, id: \.self) { device in
                        Button {
                            Task {
                                await console.sendControl(
                                    StudioLinkControlCommand(action: .selectOutputDevice, stringValue: device)
                                )
                            }
                            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                        } label: {
                            Label(device, systemImage: device == m.outputDeviceName ? "checkmark" : "hifispeaker")
                        }
                    }
                } label: {
                    HStack {
                        Label("HAL Output Device", systemImage: "hifispeaker.2")
                            .font(.subheadline)
                        Spacer()
                        Text(m.outputDeviceName.isEmpty ? "Select Output" : m.outputDeviceName)
                            .font(.caption.monospaced())
                            .foregroundStyle(palette.secondaryInk.color)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryInk.color)
                    }
                    .padding(10)
                    .frame(minHeight: 44)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.5), lineWidth: hairline))
                }
                .buttonStyle(.plain)

                HStack(spacing: 8) {
                    TextField("Switch to exact HAL device name…", text: $customHALDeviceName)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                    Button("Switch") {
                        let name = customHALDeviceName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty else { return }
                        console.registerCustomOutputDevice(name)
                        customHALDeviceName = ""
                        Task {
                            await console.sendControl(
                                StudioLinkControlCommand(action: .selectOutputDevice, stringValue: name)
                            )
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 38)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.primaryInk.color.opacity(0.6), lineWidth: hairline))
                    .buttonStyle(.plain)
                    .disabled(customHALDeviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Button {
                    Task {
                        await console.sendControl(StudioLinkControlCommand(action: .toggleEQBypass))
                    }
                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                } label: {
                    HStack {
                        Label(console.eqBypassed ? "Mac EQ Bypassed" : "Toggle Mac EQ Bypass", systemImage: "slider.horizontal.3")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text(console.eqBypassed ? "BYPASSED" : "ACTIVE")
                            .font(.system(.caption2, design: .monospaced, weight: .bold))
                            .foregroundStyle(console.eqBypassed ? palette.terracottaLow.color : palette.celadonHigh.color)
                    }
                    .padding(10)
                    .frame(minHeight: 44)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.5), lineWidth: hairline))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - One-Tap Handoff Card

    private var handoffCard: some View {
        consoleCard(
            title: "SEAMLESS PLAYBACK HANDOFF",
            trailing: "QUEUE + PLAYHEAD"
        ) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Button {
                        guard let playback, let library, let syncManager else { return }
                        Task {
                            await console.handOffFromMac(to: playback, library: library, syncManager: syncManager)
                        }
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } label: {
                        Label("Hand Off to This Device", systemImage: "iphone.and.arrow.forward")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.instrumentPaper.color)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(palette.primaryInk.color, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .disabled(playback == nil || library == nil || syncManager == nil)

                    Button {
                        guard let playback, let syncManager else { return }
                        Task {
                            await console.sendQueueToMac(from: playback, syncManager: syncManager)
                        }
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } label: {
                        Label("Send Queue to Mac", systemImage: "laptopcomputer")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(palette.primaryInk.color, lineWidth: hairline))
                    }
                    .buttonStyle(.plain)
                    .disabled(playback == nil || syncManager == nil || (playback?.queue.isEmpty ?? true))
                }

                if let handoffStatus = console.handoffStatus {
                    Text(handoffStatus)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk.color)
                }
            }
        }
    }

    // MARK: - Helpers

    private func transportButton(
        icon: String,
        label: String,
        prominent: Bool = false,
        action: @escaping () async -> Void
    ) -> some View {
        Button {
            Task { await action() }
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        } label: {
            Image(systemName: icon)
                .font(.system(size: prominent ? 22 : 17, weight: .semibold))
                .foregroundStyle(prominent ? palette.instrumentPaper.color : palette.primaryInk.color)
                .frame(width: prominent ? 56 : 48, height: 48)
                .background(prominent ? palette.primaryInk.color : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(palette.steelReference.color.opacity(prominent ? 0 : 0.5), lineWidth: hairline)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func lufsCell(_ label: String, value: Double) -> some View {
        let valid = value.isFinite && value > -69.5
        return VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.secondaryInk.color)
            Text(valid ? String(format: "%.1f LUFS", value) : "— LUFS")
                .font(.system(.caption, design: .monospaced, weight: .bold))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(palette.steelReference.color.opacity(0.28), lineWidth: hairline))
    }

    private func normalizedDB(_ db: Double) -> CGFloat {
        guard db.isFinite else { return 0 }
        let clamped = max(-48.0, min(0.0, db))
        return CGFloat((clamped + 48.0) / 48.0)
    }

    private func consoleCard<Content: View>(
        title: String,
        trailing: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(palette.secondaryInk.color)
                Spacer()
                Text(trailing)
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .monospacedDigit()
            }
            Rectangle()
                .fill(palette.steelReference.color.opacity(0.35))
                .frame(height: hairline)
            content()
        }
        .padding(14)
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(palette.steelReference.color.opacity(0.45), lineWidth: hairline)
        )
    }
}
