import AppKit
import SwiftUI
import SonoKeepCore
import SonoKeepAudio

/// Focused 60pt native macOS playback transport bar.
/// High-frequency 5Hz timeline updates are isolated to `TransportTimelineView`
/// so this bar never re-renders on playback timer ticks.
public struct TransportBarView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette

    @State private var cueMarkers: [Double] = []
    @State private var showEQPopover: Bool = false
    @State private var showSleepTimerPopover: Bool = false
    @State private var showQueuePopover: Bool = false
    @AppStorage("sonokeep.sleepTimerFadeSeconds") private var sleepFadeSeconds: Double = 5.0

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            Divider()

            HStack(spacing: 16) {
                leftTrackSection
                    .frame(minWidth: 190, maxWidth: .infinity, alignment: .leading)

                centerTransportSection
                    .frame(minWidth: 320, maxWidth: 520)
                    .layoutPriority(1)

                rightUtilitySection
                    .frame(minWidth: 190, maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, 12)
            .frame(height: MainWindowView.transportHeight)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .onAppear {
            recomputeCueMarkers()
        }
        .onChange(of: appState.currentTrack?.id) { _, _ in
            recomputeCueMarkers()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Playback Transport Bar")
    }

    // MARK: - Left Section (Artwork, Title, Audiophile Format Signature)

    private var leftTrackSection: some View {
        HStack(spacing: 12) {
            Button {
                toggleNowPlaying()
            } label: {
                CachedArtworkView(
                    hash: appState.currentTrack?.artworkHash,
                    fallbackPath: appState.currentTrack?.filePath,
                    size: 44,
                    cornerRadius: 4
                )
            }
            .buttonStyle(.plain)
            .disabled(appState.currentTrack == nil)
            .help(
                appState.currentTrack == nil
                    ? "No track playing"
                    : (appState.isInNowPlaying ? "Close Now Playing (Esc)" : "Open Now Playing")
            )
            .accessibilityLabel(
                appState.currentTrack.map {
                    appState.isInNowPlaying
                        ? "Close Now Playing for \($0.displayTitle)"
                        : "Open Now Playing for \($0.displayTitle)"
                } ?? "No track artwork"
            )

            if let track = appState.currentTrack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Button {
                            revealCurrentTrack()
                        } label: {
                            Text(track.displayTitle)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .layoutPriority(1)
                        .help("Go to Current Track (⌘L)")
                        .accessibilityLabel("Go to \(track.displayTitle) in library")

                        Spacer(minLength: 4)

                        Button {
                            let nextLoved = !track.isLoved
                            Task { await appState.setTrackLoved(trackID: track.id, isLoved: nextLoved) }
                        } label: {
                            Image(systemName: track.isLoved ? "heart.fill" : "heart")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(track.isLoved ? palette.accent : .secondary)
                        }
                        .buttonStyle(.plain)
                        .help(track.isLoved ? "Unlove Track" : "Love Track")
                        .accessibilityLabel(track.isLoved ? "Loved track" : "Love track")
                        .accessibilityValue(track.isLoved ? "Loved" : "Not loved")

                        PlayerStarRatingControl(
                            rating: track.rating,
                            starSize: 9
                        ) { newRating in
                            Task { await appState.setTrackRating(trackID: track.id, rating: newRating) }
                        }
                    }

                    HStack(spacing: 6) {
                        Text(artistAlbumLine(for: track))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Text(formatSignature(for: track))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(-1)
                    }
                }
            } else {
                Text("Not Playing")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Center Section (5 Primary Controls + Hero 22pt Waveform Seekbar)

    private var hasActiveStatusChips: Bool {
        appState.stopAfterCurrent
            || appState.sleepTimer.isActive
            || appState.abLoop.pointASeconds != nil
            || appState.abLoop.pointBSeconds != nil
    }

    private var centerTransportSection: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Spacer(minLength: 0)

                transportControlButtons
                    .fixedSize()
                    .layoutPriority(2)

                if hasActiveStatusChips {
                    Spacer(minLength: 8)

                    transportStatusChips
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                } else {
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity)

            TransportTimelineView(
                progress: appState.playbackProgress,
                isIdle: appState.currentTrack == nil,
                fallbackDurationSeconds: appState.currentTrack?.effectiveDurationSeconds ?? 0,
                cueMarkers: cueMarkers,
                abLoop: appState.abLoop
            ) { targetSeconds in
                appState.seek(to: targetSeconds)
            }
        }
    }

    private var transportControlButtons: some View {
        HStack(spacing: 12) {
            Button {
                cycleShuffleMode()
            } label: {
                Image(systemName: appState.shuffleMode == .albums ? "shuffle.circle" : "shuffle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(appState.shuffleMode == .off ? .secondary : palette.accent)
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(TransportIconButtonStyle())
            .help(shuffleHelpText)
            .accessibilityLabel("Shuffle")
            .accessibilityValue(shuffleAccessibilityValue)

            Button {
                Task { await appState.previousTrack() }
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(appState.currentTrack == nil ? .tertiary : .primary)
                    .frame(width: 26, height: 24)
            }
            .buttonStyle(TransportIconButtonStyle())
            .disabled(appState.currentTrack == nil)
            .help("Previous Track")
            .accessibilityLabel("Previous track")

            Button {
                appState.togglePlayPause()
            } label: {
                Group {
                    if appState.playbackStatus == .loading {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: appState.playbackStatus == .playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                }
                .frame(width: 32, height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(TransportIconButtonStyle())
            .help(appState.playbackStatus == .playing ? "Pause" : "Play")
            .accessibilityLabel(appState.playbackStatus == .playing ? "Pause" : "Play")
            .contextMenu {
                Toggle("Stop After Current Track", isOn: $appState.stopAfterCurrent)
                Divider()
                Menu("Sleep Timer") {
                    ForEach([15, 30, 45, 60], id: \.self) { minutes in
                        Button("\(minutes) Minutes") {
                            appState.playbackEngine.startSleepTimer(
                                minutes: Double(minutes),
                                fadeOutSeconds: sleepFadeSeconds
                            )
                        }
                    }
                    Divider()
                    Button("End of Current Track") {
                        appState.playbackEngine.setSleepTimerEndOfTrack(fadeOutSeconds: sleepFadeSeconds)
                    }
                    Button("End of Current Album") {
                        appState.playbackEngine.setSleepTimerEndOfAlbum(fadeOutSeconds: sleepFadeSeconds)
                    }
                    if appState.sleepTimer.isActive {
                        Divider()
                        Button("Cancel Sleep Timer", role: .destructive) {
                            appState.playbackEngine.cancelSleepTimer()
                        }
                    }
                }
            }

            Button {
                Task { await appState.nextTrack() }
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(appState.currentTrack == nil ? .tertiary : .primary)
                    .frame(width: 26, height: 24)
            }
            .buttonStyle(TransportIconButtonStyle())
            .disabled(appState.currentTrack == nil)
            .help("Next Track")
            .accessibilityLabel("Next track")

            Button {
                cycleRepeatMode()
            } label: {
                Image(systemName: appState.repeatMode == .one ? "repeat.1" : "repeat")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(appState.repeatMode == .off ? .secondary : palette.accent)
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(TransportIconButtonStyle())
            .help(repeatHelpText)
            .accessibilityLabel("Repeat")
            .accessibilityValue(repeatAccessibilityValue)
        }
    }

    private var transportStatusChips: some View {
        HStack(spacing: 6) {
            if appState.stopAfterCurrent {
                Button {
                    appState.stopAfterCurrent = false
                } label: {
                    Text("Stop after")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            Color.primary.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .help("Armed: Stop After Current Track. Click to cancel.")
                .accessibilityLabel("Cancel stop after current track")
            }

            if appState.sleepTimer.isActive {
                Button {
                    showSleepTimerPopover.toggle()
                } label: {
                    SleepTimerButtonLabel(
                        sleepTimer: appState.sleepTimer,
                        remainingSecondsProvider: { appState.playbackEngine.sleepTimerRemainingSeconds }
                    )
                }
                .buttonStyle(.plain)
                .help("Sleep Timer Active")
                .accessibilityLabel("Sleep Timer")
                .accessibilityValue(sleepTimerAccessibilitySummary)
                .popover(isPresented: $showSleepTimerPopover, arrowEdge: .top) {
                    sleepTimerPopover
                }
            }

            if appState.abLoop.pointASeconds != nil || appState.abLoop.pointBSeconds != nil {
                Button {
                    appState.clearABLoop()
                } label: {
                    HStack(spacing: 3) {
                        Text(appState.abLoop.isActive ? "A-B" : "A…")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        Color.primary.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .help(abLoopHelpText)
                .accessibilityLabel("Clear A-B loop")
            }
        }
    }

    // MARK: - Right Utility Section (Strictly 4 Controls: Output, EQ, Queue, Volume)

    private var rightUtilitySection: some View {
        HStack(spacing: 12) {
            // 1. Output (Merged Signal Path + Audio Device Picker — P1-2: show active dot ONLY when playing!)
            let isPlaying = (appState.currentTrack != nil && appState.playbackStatus == .playing)
            let spStyle = SignalQualityStyle.forBadge(isPlaying ? appState.signalPath.badge : nil, accent: palette.accent)
            let deviceIcon = appState.activeOutputDevice.map { PlayerIcons.symbol(for: $0.transportType) } ?? "hifispeaker"
            Button {
                appState.refreshAudioDevices()
                appState.showAudioOutputPopover.toggle()
            } label: {
                HStack(spacing: 4) {
                    if isPlaying {
                        Circle()
                            .fill(spStyle.dotColor)
                            .frame(width: 6, height: 6)
                    }
                    Image(systemName: deviceIcon)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isPlaying && appState.signalPath.isExclusiveMode ? palette.accent : .secondary)
                }
                .frame(height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("\(outputHelpText(style: spStyle, isPlaying: isPlaying)) (⌥⌘O)")
            .accessibilityLabel("Audio Output and AirPlay")
            .accessibilityValue(appState.activeOutputDevice?.name ?? "System Default")
            .popover(isPresented: $appState.showAudioOutputPopover, arrowEdge: .top) {
                AudioOutputPopoverView()
                    .environmentObject(appState)
            }

            // 2. EQ & Audio DSP
            let dspActive = appState.preferences.eqEnabled
                || appState.preferences.activeHeadphoneProfileID != nil
                || appState.preferences.crossfeedPreset != .off
            Button {
                showEQPopover.toggle()
            } label: {
                Image(systemName: "slider.vertical.3")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(dspActive ? palette.accent : .secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help("Equalizer & Effects (⇧⌘E)")
            .accessibilityLabel("Equalizer and Effects")
            .accessibilityValue(dspActive ? "Active" : "Bypassed")
            .popover(isPresented: $showEQPopover, arrowEdge: .top) {
                EQAndDSPView(isPopover: true) {
                    showEQPopover = false
                    appState.destination = .eqAndDSP
                }
                .environmentObject(appState)
            }

            // 3. Up Next Queue
            let upcomingCount = upcomingQueueCount
            Button {
                showQueuePopover.toggle()
            } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(appState.queueTrackIDs.isEmpty ? .secondary : .primary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help("Up Next (\(upcomingCount))")
            .accessibilityLabel("Up Next Queue")
            .accessibilityValue("\(upcomingCount) upcoming \(upcomingCount == 1 ? "track" : "tracks")")
            .popover(isPresented: $showQueuePopover, arrowEdge: .top) {
                QueuePopoverContent(
                    onOpenAutoDJ: {
                        showQueuePopover = false
                        appState.destination = .radio
                    },
                    onOpenFullQueue: {
                        showQueuePopover = false
                        appState.destination = .playQueue
                    }
                )
                .environmentObject(appState)
            }

            // 4. Dedicated In-App Volume (Opus Spec §9.6; lock glyph in exclusive bit-perfect mode)
            TransportAppVolumeControlView(showReadout: false, sliderWidth: 84)
        }
    }

    // MARK: - Merged Output Popover (Signal Path + Audio Device Picker)

    private var mergedOutputPopover: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SignalPathPopoverView(embedded: true)
                    .environmentObject(appState)

                Divider()

                AudioDevicePickerView(embedded: true)
                    .environmentObject(appState)
                    .padding(12)
            }
        }
        .frame(width: 340)
        .frame(maxHeight: 560)
    }

    // MARK: - Sleep Timer Popover

    private var sleepTimerPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Sleep Timer")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if appState.sleepTimer.isActive {
                    SleepTimerPopoverStatusText(
                        sleepTimer: appState.sleepTimer,
                        remainingSecondsProvider: { appState.playbackEngine.sleepTimerRemainingSeconds }
                    )
                }
            }

            Divider()

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                ForEach([15, 30, 45, 60], id: \.self) { minutes in
                    Button {
                        appState.playbackEngine.startSleepTimer(
                            minutes: Double(minutes),
                            fadeOutSeconds: sleepFadeSeconds
                        )
                    } label: {
                        Text("\(minutes) min")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.small)
                }
            }

            VStack(spacing: 6) {
                Button {
                    appState.playbackEngine.setSleepTimerEndOfTrack(fadeOutSeconds: sleepFadeSeconds)
                } label: {
                    HStack {
                        Text("End of Current Track")
                        Spacer()
                        if appState.sleepTimer.mode == .endOfTrack {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .controlSize(.small)

                Button {
                    appState.playbackEngine.setSleepTimerEndOfAlbum(fadeOutSeconds: sleepFadeSeconds)
                } label: {
                    HStack {
                        Text("End of Current Album")
                        Spacer()
                        if appState.sleepTimer.mode == .endOfAlbum {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Fade-Out")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(sleepFadeSeconds.rounded()))s")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $sleepFadeSeconds, in: 1...30, step: 1)
                    .controlSize(.small)
                    .accessibilityLabel("Sleep timer fade-out duration")
                    .accessibilityValue("\(Int(sleepFadeSeconds.rounded())) seconds")
            }

            if appState.sleepTimer.isActive {
                Button(role: .destructive) {
                    appState.playbackEngine.cancelSleepTimer()
                } label: {
                    Text("Cancel Sleep Timer")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 244)
    }

    private var upcomingQueueCount: Int {
        let total = appState.queueTrackIDs.count
        guard total > 0 else { return 0 }
        if let cur = appState.queueCurrentIndex {
            return max(0, total - cur - 1)
        }
        return total
    }

    // MARK: - Helpers

    private func formatSignature(for track: Track) -> String {
        let fmt = track.formatBadge
        switch appState.signalPath.badge {
        case .bitPerfect:
            return "\(fmt) · Bit-perfect"
        case .lossless, .lossy:
            return fmt
        case .enhanced:
            return "\(fmt) · DSP"
        case .resampled:
            return "\(fmt) · Resampled"
        }
    }

    private func outputHelpText(style: SignalQualityStyle, isPlaying: Bool) -> String {
        let deviceName = appState.activeOutputDevice?.name ?? "System Default"
        if isPlaying {
            return "Output: \(deviceName) · Signal Path: \(style.label)"
        }
        return "Audio Output: \(deviceName)"
    }

    private func revealCurrentTrack() {
        guard let track = appState.currentTrack else { return }
        appState.selectedTrackIDs = [track.id]
        NotificationCenter.default.post(
            name: Notification.Name("audio.sonokeep.revealCurrentTrack"),
            object: track.id,
            userInfo: [
                "trackID": track.id,
                "stateID": ObjectIdentifier(appState)
            ]
        )
    }

    private var abLoopHelpText: String {
        let aStr = appState.abLoop.pointASeconds.map { WaveformSeekbarView.formatTimestamp($0) } ?? "Not set"
        let bStr = appState.abLoop.pointBSeconds.map { WaveformSeekbarView.formatTimestamp($0) } ?? "Not set"
        return "A-B Loop (A: \(aStr), B: \(bStr)). Click to clear."
    }

    private func toggleNowPlaying() {
        guard appState.currentTrack != nil else { return }
        if appState.isInNowPlaying {
            appState.exitNowPlaying()
        } else {
            appState.enterNowPlaying()
        }
    }

    private func recomputeCueMarkers() {
        guard let track = appState.currentTrack,
              track.cueStartSeconds == nil,
              track.effectiveDurationSeconds > 0 else {
            cueMarkers = []
            return
        }
        let duration = track.effectiveDurationSeconds
        let path = track.filePath
        var starts: [Double] = []
        for candidate in appState.allTracks {
            if candidate.filePath == path, let start = candidate.cueStartSeconds {
                starts.append(start)
            }
        }
        guard starts.count > 1 else {
            cueMarkers = []
            return
        }
        starts.sort()
        cueMarkers = starts
            .dropFirst()
            .map { $0 / duration }
            .filter { $0 > 0.005 && $0 < 0.995 }
    }

    private func artistAlbumLine(for track: Track) -> String {
        let artist = track.artistDisplay.isEmpty ? "Unknown Artist" : track.artistDisplay
        if track.album.isEmpty { return artist }
        return "\(artist) · \(track.album)"
    }

    private func cycleShuffleMode() {
        switch appState.shuffleMode {
        case .off: appState.shuffleMode = .tracks
        case .tracks: appState.shuffleMode = .albums
        case .albums: appState.shuffleMode = .off
        }
    }

    private func cycleRepeatMode() {
        switch appState.repeatMode {
        case .off: appState.repeatMode = .all
        case .all: appState.repeatMode = .one
        case .one: appState.repeatMode = .off
        }
    }

    private var shuffleHelpText: String {
        switch appState.shuffleMode {
        case .off: return "Shuffle: Off"
        case .tracks: return "Shuffle: Tracks"
        case .albums: return "Shuffle: Albums"
        }
    }

    private var shuffleAccessibilityValue: String {
        switch appState.shuffleMode {
        case .off: return "Off"
        case .tracks: return "Shuffle Tracks"
        case .albums: return "Shuffle Albums"
        }
    }

    private var repeatHelpText: String {
        switch appState.repeatMode {
        case .off: return "Repeat: Off"
        case .all: return "Repeat: All"
        case .one: return "Repeat: Current Track"
        }
    }

    private var repeatAccessibilityValue: String {
        switch appState.repeatMode {
        case .off: return "Off"
        case .all: return "Repeat All"
        case .one: return "Repeat One"
        }
    }

    private var sleepTimerAccessibilitySummary: String {
        switch appState.sleepTimer.mode {
        case .off: return "Off"
        case .countdown:
            if let rem = appState.playbackEngine.sleepTimerRemainingSeconds {
                return WaveformSeekbarView.formatTimestamp(rem)
            }
            return "Active"
        case .endOfTrack: return "End of Track"
        case .endOfAlbum: return "End of Album"
        }
    }

    private var volumeIconName: String {
        if appState.isMuted || appState.volume <= 0.001 {
            return "speaker.slash.fill"
        } else if appState.volume < 0.34 {
            return "speaker.wave.1.fill"
        } else if appState.volume < 0.67 {
            return "speaker.wave.2.fill"
        } else {
            return "speaker.wave.3.fill"
        }
    }

    private var volumeTooltipText: String {
        if appState.isMuted { return "Muted" }
        let pct = Int((appState.volume * 100).rounded())
        return pct >= 100 ? "Volume: 100% (Unity Gain)" : "Volume: \(pct)%"
    }
}

// MARK: - Tactile Borderless Transport Button Style

private struct TransportIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        TransportIconButtonBody(configuration: configuration)
    }

    private struct TransportIconButtonBody: View {
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered: Bool = false
        let configuration: Configuration

        var body: some View {
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(backgroundColor)
                )
                .opacity(isEnabled && configuration.isPressed ? 0.78 : 1.0)
                .scaleEffect(!reduceMotion && isEnabled && configuration.isPressed ? 0.93 : 1.0)
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: configuration.isPressed)
                .onHover { hovering in
                    isHovered = hovering
                }
        }

        private var backgroundColor: Color {
            guard isEnabled else { return .clear }
            if configuration.isPressed {
                return Color.primary.opacity(0.14)
            }
            if isHovered {
                return Color.primary.opacity(0.08)
            }
            return .clear
        }
    }
}

// MARK: - Isolated 5Hz Playback Timeline Subview

private struct TransportTimelineView: View {
    @ObservedObject var progress: PlaybackProgressState
    let isIdle: Bool
    let fallbackDurationSeconds: Double
    let cueMarkers: [Double]
    let abLoop: ABLoopState
    let onSeek: (Double) -> Void

    @AppStorage("transport.showRemainingTime") private var showRemainingTime: Bool = false

    private var effectiveDuration: Double {
        if progress.durationSeconds > 0 { return progress.durationSeconds }
        return fallbackDurationSeconds
    }

    private var trailingTimestampText: String {
        if showRemainingTime && effectiveDuration > 0 {
            let remaining = max(0, effectiveDuration - progress.currentTimeSeconds)
            return "-\(WaveformSeekbarView.formatTimestamp(remaining))"
        }
        return WaveformSeekbarView.formatTimestamp(effectiveDuration)
    }

    var body: some View {
        HStack(spacing: 8) {
            if !isIdle {
                Text(WaveformSeekbarView.formatTimestamp(progress.currentTimeSeconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 46, alignment: .trailing)
            }

            WaveformSeekbarView(
                peaks: progress.currentWaveform,
                currentTime: progress.currentTimeSeconds,
                duration: progress.durationSeconds,
                cueMarkerProgresses: cueMarkers,
                abLoop: abLoop,
                onSeek: onSeek
            )
            .frame(height: 22)
            .opacity(isIdle ? 0.35 : 1.0)
            .allowsHitTesting(!isIdle)

            if !isIdle {
                Button {
                    showRemainingTime.toggle()
                } label: {
                    Text(trailingTimestampText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 50, alignment: .leading)
                }
                .buttonStyle(.plain)
                .help("Click to toggle remaining vs total duration")
                .accessibilityLabel(showRemainingTime ? "Remaining time" : "Total duration")
                .accessibilityValue(trailingTimestampText)
            }
        }
    }
}

// MARK: - Up Next Queue Popover (Selection + Double-Click / Return to Play, Delete to Remove)

private struct QueuePopoverContent: View {
    @EnvironmentObject private var appState: AppState
    let onOpenAutoDJ: () -> Void
    let onOpenFullQueue: () -> Void

    @State private var selectedIndex: Int?
    @FocusState private var isQueueListFocused: Bool

    private var upcomingCount: Int {
        let total = appState.queueTrackIDs.count
        guard total > 0 else { return 0 }
        if let cur = appState.queueCurrentIndex {
            return max(0, total - cur - 1)
        }
        return total
    }

    var body: some View {
        let totalCount = appState.queueTrackIDs.count
        let startIdx = max(0, appState.queueCurrentIndex ?? 0)
        let visibleIndices = totalCount > 0 ? Array(startIdx..<min(totalCount, startIdx + 30)) : []

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Up Next")
                    .font(.subheadline.weight(.semibold))
                Text("(\(upcomingCount))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Auto-DJ…", action: onOpenAutoDJ)
                    .buttonStyle(.link)
                    .font(.caption)

                Button("Full Queue", action: onOpenFullQueue)
                    .buttonStyle(.link)
                    .font(.caption)

                Button("Clear", role: .destructive) {
                    appState.clearQueue()
                }
                .controlSize(.small)
                .disabled(totalCount == 0)
            }

            Divider()

            if visibleIndices.isEmpty {
                Text("Queue is empty.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(visibleIndices, id: \.self) { idx in
                                let tid = appState.queueTrackIDs[idx]
                                let track = appState.queuedTrack(for: tid)
                                let isCurrent = appState.queueCurrentIndex == idx
                                let isSelected = selectedIndex == idx

                                HStack(spacing: 8) {
                                    if isCurrent {
                                        Image(systemName: appState.playbackStatus == .playing ? "speaker.wave.2.fill" : "pause.fill")
                                            .font(.caption2)
                                            .foregroundStyle(isSelected ? Color(nsColor: .alternateSelectedControlTextColor) : Color.accentColor)
                                            .frame(width: 18)
                                    } else {
                                        Text("\(idx + 1)")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(isSelected ? Color(nsColor: .alternateSelectedControlTextColor).opacity(0.8) : .secondary)
                                            .frame(width: 18, alignment: .trailing)
                                    }

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track?.displayTitle ?? "Unknown Track")
                                            .font(.caption.weight(isCurrent ? .semibold : .regular))
                                            .foregroundStyle(
                                                isSelected
                                                    ? Color(nsColor: .alternateSelectedControlTextColor)
                                                    : (isCurrent ? Color.accentColor : .primary)
                                            )
                                            .lineLimit(1)
                                        if let artist = track?.artistDisplay, !artist.isEmpty {
                                            Text(artist)
                                                .font(.caption2)
                                                .foregroundStyle(isSelected ? Color(nsColor: .alternateSelectedControlTextColor).opacity(0.8) : .secondary)
                                                .lineLimit(1)
                                        }
                                    }

                                    Spacer()

                                    if let track {
                                        Text(WaveformSeekbarView.formatTimestamp(track.effectiveDurationSeconds))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(isSelected ? Color(nsColor: .alternateSelectedControlTextColor).opacity(0.8) : .secondary)
                                    }

                                    Button {
                                        appState.removeQueueItem(at: idx)
                                        if selectedIndex == idx { selectedIndex = nil }
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.caption2)
                                            .foregroundStyle(isSelected ? Color(nsColor: .alternateSelectedControlTextColor) : .secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help("Remove from Queue")
                                    .accessibilityLabel("Remove \(track?.displayTitle ?? "track") from queue")
                                }
                                .id(idx)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 5)
                                .background(
                                    isSelected
                                        ? Color(nsColor: .selectedContentBackgroundColor)
                                        : (isCurrent ? Color.accentColor.opacity(0.08) : Color.clear),
                                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                                )
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    isQueueListFocused = true
                                    selectedIndex = idx
                                    if NSApp.currentEvent?.clickCount == 2 {
                                        Task { await appState.jumpToQueueIndex(idx) }
                                    }
                                }
                                Divider()
                            }
                        }
                    }
                    .frame(maxHeight: 260)
                    .focusable()
                    .focused($isQueueListFocused)
                    .focusEffectDisabledIfAvailable()
                    .onAppear {
                        isQueueListFocused = true
                    }
                    .onChange(of: selectedIndex) { _, newIdx in
                        if let newIdx {
                            proxy.scrollTo(newIdx, anchor: .center)
                        }
                    }
                    .onKeyPressIfAvailable(.downArrow) {
                        if let next = SKKeyboardNavigation.stepQueueSelection(
                            current: selectedIndex,
                            visibleIndices: visibleIndices,
                            delta: 1
                        ) {
                            selectedIndex = next
                            return .handled
                        }
                        return .ignored
                    }
                    .onKeyPressIfAvailable(.upArrow) {
                        if let next = SKKeyboardNavigation.stepQueueSelection(
                            current: selectedIndex,
                            visibleIndices: visibleIndices,
                            delta: -1
                        ) {
                            selectedIndex = next
                            return .handled
                        }
                        return .ignored
                    }
                    .onKeyPressIfAvailable(.return) {
                        if let idx = selectedIndex, appState.queueTrackIDs.indices.contains(idx) {
                            Task { await appState.jumpToQueueIndex(idx) }
                            return .handled
                        }
                        return .ignored
                    }
                    .onDeleteCommand {
                        if let idx = selectedIndex, appState.queueTrackIDs.indices.contains(idx) {
                            appState.removeQueueItem(at: idx)
                            let remaining = appState.queueTrackIDs.count
                            selectedIndex = remaining == 0 ? nil : min(idx, remaining - 1)
                        }
                    }
                }

                if totalCount > startIdx + visibleIndices.count {
                    Text("+ \(totalCount - (startIdx + visibleIndices.count)) more in queue")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .padding(12)
        .frame(width: 320)
    }
}

// MARK: - Sleep Timer Labels (Zero Idle Timers When Off)

private struct SleepTimerButtonLabel: View {
    let sleepTimer: SleepTimerState
    let remainingSecondsProvider: () -> Double?

    var body: some View {
        if sleepTimer.mode == .countdown {
            TimelineView(.periodic(from: .now, by: 1.0)) { _ in
                labelContent(countdownText: formattedCountdown(remainingSecondsProvider()))
            }
        } else {
            labelContent(countdownText: staticModeLabel)
        }
    }

    private func labelContent(countdownText: String?) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "moon.zzz.fill")
                .font(.caption)
                .foregroundStyle(Color.accentColor)

            if let text = countdownText {
                Text(text)
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(Color.accentColor)
            }
        }
        .frame(height: 20)
        .contentShape(Rectangle())
    }

    private var staticModeLabel: String? {
        switch sleepTimer.mode {
        case .off, .countdown: return nil
        case .endOfTrack: return "Trk"
        case .endOfAlbum: return "Alb"
        }
    }

    private func formattedCountdown(_ remaining: Double?) -> String? {
        guard let rem = remaining else { return nil }
        if rem < 60 {
            return "\(Int(rem.rounded()))s"
        }
        return "\(Int(ceil(rem / 60.0)))m"
    }
}

private struct SleepTimerPopoverStatusText: View {
    let sleepTimer: SleepTimerState
    let remainingSecondsProvider: () -> Double?

    var body: some View {
        if sleepTimer.mode == .countdown {
            TimelineView(.periodic(from: .now, by: 1.0)) { _ in
                Text(remainingSecondsProvider().map { WaveformSeekbarView.formatTimestamp($0) } ?? "Active")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color.accentColor)
            }
        } else {
            Text(sleepTimer.mode == .endOfTrack ? "End of Track" : "End of Album")
                .font(.caption)
                .foregroundStyle(Color.accentColor)
        }
    }
}

// MARK: - Compact Monochrome 5-Star Rating Control

internal struct PlayerStarRatingControl: View {
    let rating: Int // 0...100 where 20 = 1 star
    var starSize: CGFloat = 10
    let onRate: (Int) -> Void

    private var filledStars: Int {
        Int((Double(max(0, min(100, rating))) / 20.0).rounded())
    }

    var body: some View {
        HStack(spacing: 1) {
            ForEach(1...5, id: \.self) { star in
                Button {
                    let target = (star == filledStars) ? 0 : star * 20
                    onRate(target)
                } label: {
                    Image(systemName: star <= filledStars ? "star.fill" : "star")
                        .font(.system(size: starSize, weight: .regular))
                        .foregroundStyle(star <= filledStars ? Color.primary.opacity(0.85) : Color.secondary.opacity(0.4))
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Track rating")
        .accessibilityValue("\(filledStars) of 5 stars")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                onRate(min(100, (filledStars + 1) * 20))
            case .decrement:
                onRate(max(0, (filledStars - 1) * 20))
            @unknown default:
                break
            }
        }
    }
}
