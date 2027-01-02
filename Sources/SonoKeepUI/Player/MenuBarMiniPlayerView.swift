import AppKit
import Combine
import SwiftUI
import SonoKeepCore
import SonoKeepAudio

/// Sleek 280pt native macOS monochrome menu-bar mini player popover.
/// High-frequency timeline updates are isolated to `MiniPlayerTimelineView`.
public struct MenuBarMiniPlayerView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale
    public let showOpenWindowButton: Bool
    public let onOpenMainWindow: (() -> Void)?

    public init(showOpenWindowButton: Bool = true, onOpenMainWindow: (() -> Void)? = nil) {
        self.showOpenWindowButton = showOpenWindowButton
        self.onOpenMainWindow = onOpenMainWindow
    }

    private var playPauseAccessibilityLabel: String {
        switch appState.playbackStatus {
        case .loading: return String(localized: "Loading track")
        case .playing: return String(localized: "Pause")
        case .paused, .stopped: return String(localized: "Play")
        }
    }

    private var playPauseAccessibilityValue: String {
        switch appState.playbackStatus {
        case .loading: return String(localized: "Loading")
        case .playing: return String(localized: "Playing")
        case .paused: return String(localized: "Paused")
        case .stopped: return String(localized: "Stopped")
        }
    }

    private var liveRadio: Bool {
        let radio = appState.internetRadioPlayer
        return !appState.isABXBlindSessionActive && radio.activeStation != nil && (radio.isPlaying || radio.isBuffering)
    }

    private var visibleTrack: Track? {
        appState.isABXBlindSessionActive || liveRadio ? nil : appState.currentTrack
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Artwork + Track Info + Signal Status
            HStack(alignment: .center, spacing: 8) {
                StudioFramedArtwork(
                    style: appState.studioArtworkFrame,
                    size: 48,
                    cleanCornerRadius: palette.coverRadius,
                    artworkPrimaryColor: visibleTrack == nil ? nil : appState.activeArtworkSeed?.primary
                ) {
                    CachedArtworkView(
                        hash: visibleTrack?.artworkHash,
                        fallbackPath: visibleTrack?.filePath,
                        size: 48,
                        cornerRadius: palette.coverRadius,
                        isRawFrameContent: true
                    )
                }

                VStack(alignment: .leading, spacing: 4) {
                    let radio = appState.internetRadioPlayer
                    let radioTitle = radio.liveTitle.isEmpty ? radio.activeStation?.name ?? String(localized: "Radio") : radio.liveTitle
                    let title = liveRadio ? radioTitle : visibleTrack?.displayTitle ?? "SonoKeep"
                    let artist = liveRadio ? (radio.liveArtist.isEmpty ? String(localized: "Live Radio") : radio.liveArtist)
                        : visibleTrack.map(artistAlbumLine) ?? String(localized: "Not Playing")
                    Text(appState.isABXBlindSessionActive ? String(localized: "Double-Blind ABX") : title)
                        .font(palette.headingFont(size: textSize.bodyFontSize + 1))
                        .foregroundStyle(palette.ink)
                    Text(appState.isABXBlindSessionActive ? String(localized: "Private Listening") : artist)
                        .font(palette.bodyFont(size: textSize.bodyFontSize - 1))
                        .foregroundStyle(palette.secondaryInk)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let track = visibleTrack {
                MiniPlayerFormatReadoutView(
                    track: track,
                    progress: appState.playbackProgress,
                    harmonicReadout: harmonicMicroReadout(for: track),
                    activeSideLabel: appState.activeAlbumSessionSideLabel
                )
            }

            // Isolated 5Hz Timeline Scrubber
            MiniPlayerTimelineView(
                progress: appState.playbackProgress,
                isIdle: appState.currentTrack == nil || liveRadio || appState.isABXBlindSessionActive,
                fallbackDurationSeconds: appState.currentTrack?.effectiveDurationSeconds ?? 0
            ) { targetSeconds in
                appState.seek(to: targetSeconds)
            }

            // Transport Controls
            let skipDisabled = appState.currentTrack == nil || liveRadio || appState.isABXBlindSessionActive
            let isEmptyUnplayable = !liveRadio && !appState.isABXBlindSessionActive
                && appState.currentTrack == nil && appState.queueTrackIDs.isEmpty && appState.shouldShowEmptyLibrary
            HStack(alignment: .center, spacing: 16) {
                Spacer()

                Button {
                    Task { await appState.previousTrack() }
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(skipDisabled ? palette.tertiaryInk : palette.ink)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .disabled(skipDisabled)
                .help("Previous Track")
                .accessibilityLabel("Previous track")

                Button {
                    if liveRadio { appState.stopInternetRadio() } else { appState.togglePlayPause() }
                } label: {
                    Group {
                        if liveRadio {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(palette.playerAccent)
                        } else if appState.playbackStatus == .loading {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: appState.playbackStatus == .playing ? "pause.fill" : "play.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(isEmptyUnplayable ? palette.tertiaryInk : palette.ink)
                                .offset(x: appState.playbackStatus == .playing ? 0 : 1)
                        }
                    }
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isEmptyUnplayable)
                .help(liveRadio ? String(localized: "Stop Internet Radio") : (isEmptyUnplayable ? String(localized: "Add music to play") : playPauseAccessibilityLabel))
                .accessibilityLabel(liveRadio ? String(localized: "Stop Internet Radio") : (isEmptyUnplayable ? String(localized: "Add music to play") : playPauseAccessibilityLabel))
                .accessibilityValue(liveRadio ? String(localized: "LIVE") : playPauseAccessibilityValue)

                Button {
                    Task { await appState.nextTrack() }
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(skipDisabled ? palette.tertiaryInk : palette.ink)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .disabled(skipDisabled)
                .help("Next Track")
                .accessibilityLabel("Next track")

                Spacer()
            }

            // Rating & Love Row
            if let track = visibleTrack {
                HStack {
                    Button {
                        appState.stopAfterCurrent.toggle()
                    } label: {
                        Image(systemName: appState.stopAfterCurrent ? "stop.circle.fill" : "stop.circle")
                            .font(SKTokens.bodyFont(textSize, weight: .medium))
                            .foregroundStyle(appState.stopAfterCurrent ? palette.playerAccent : palette.secondaryInk)
                            .frame(width: 22, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help("Stop After Current Track")
                    .accessibilityLabel("Stop after current track")
                    .accessibilityValue(appState.stopAfterCurrent ? "On" : "Off")
                    PlayerStarRatingControl(rating: track.rating, isSkippedInAutomation: track.isSkippedInAutomation, starSize: 10.5, takesKeyboardByItself: false) { newRating in
                        Task { await appState.setTrackRating(trackID: track.id, rating: newRating) }
                    }

                    Spacer()

                    Button {
                        let nextLoved = !track.isLoved
                        Task { await appState.setTrackLoved(trackID: track.id, isLoved: nextLoved) }
                    } label: {
                        Image(systemName: track.isLoved ? "heart.fill" : "heart")
                            .font(SKTokens.bodyFont(textSize, weight: .medium))
                            .foregroundStyle(track.isLoved ? palette.playerAccent : palette.secondaryInk)
                    }
                    .buttonStyle(.plain)
                    .help(track.isLoved ? "Unlove Track" : "Love Track")
                    .accessibilityLabel(track.isLoved ? Track.lovedWord : String(localized: "Love track"))
                }
            }

            // Dedicated In-App Volume (honors Exclusive Mode hardware lock + accurate muted VoiceOver)
            TransportAppVolumeControlView(showReadout: false, sliderWidth: 210)

            if showOpenWindowButton {
                Rectangle()
                    .fill(palette.hairline)
                    .frame(height: SKTokens.hairlineWidth(displayScale: displayScale, increaseContrast: contrast == .increased))

                // Quick Output Device Menu + Open Window Button
                HStack(spacing: 8) {
                    Menu {
                        if let track = visibleTrack {
                            let style = SignalQualityStyle.forBadge(appState.signalPath.badge, accent: palette.playerAccent)
                            Text(PlayerIcons.compactFormatSummary(for: track))
                            Text("Signal Path · \(style.label)")
                            Divider()
                        }
                        if appState.outputDevices.isEmpty {
                            Text("No output devices")
                        } else {
                            Picker(
                                "Output Device",
                                selection: Binding<String?>(
                                    get: { appState.activeOutputDevice?.uid },
                                    set: { uid in
                                        if let uid, let dev = appState.outputDevices.first(where: { $0.uid == uid }) {
                                            appState.selectOutputDevice(dev)
                                        }
                                    }
                                )
                            ) {
                                ForEach(appState.outputDevices) { device in
                                    Text(device.name).tag(Optional(device.uid))
                                }
                            }
                            .pickerStyle(.inline)
                            .labelsHidden()
                        }
                        Divider()
                        Button("Refresh Output Devices") {
                            appState.refreshAudioDevices()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: appState.activeOutputDevice.map { PlayerIcons.symbol(for: $0.transportType) } ?? "hifispeaker")
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                            Text(appState.activeOutputDevice?.name ?? String(localized: "System Output"))
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.ink)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .frame(maxWidth: 132, alignment: .leading)
                    }
                    .menuStyle(.borderlessButton)
                    .accessibilityLabel("Quick output device menu")

                    Spacer(minLength: 4)

                    Button("Open Window") {
                        if let onOpenMainWindow {
                            onOpenMainWindow()
                        } else {
                            NSApp.activateAppCompat()
                        }
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, showOpenWindowButton ? 12 : 10)
        .frame(width: 280)
        .background(palette.background)
    }

    private func artistAlbumLine(for track: Track) -> String {
        let artist = track.artistDisplay.isEmpty ? String(localized: "Unknown Artist") : track.artistDisplay
        if track.album.isEmpty { return artist }
        return "\(artist) · \(track.album)"
    }

    private func harmonicMicroReadout(for track: Track) -> String? {
        var parts: [String] = []
        if let key = appState.resolvedHarmonicKey(for: track) {
            parts.append(key.camelotCode)
        }
        if let bpm = appState.resolvedBPM(for: track), bpm > 0 {
            parts.append("\(Int(clamped: bpm.rounded())) BPM")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private struct MiniPlayerFormatReadoutView: View {
    let track: Track
    @ObservedObject var progress: PlaybackProgressState
    let harmonicReadout: String?
    let activeSideLabel: String?
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    private var albumSessionSideProgressLine: String? {
        guard let side = activeSideLabel else { return nil }
        if let rem = progress.albumSessionSideRemainingSeconds {
            return String(localized: "\(side) · \(HeardInFullIndexEntry.formatDuration(rem)) left")
        }
        return side
    }

    var body: some View {
        let full = [albumSessionSideProgressLine, harmonicReadout].compactMap { $0 }.joined(separator: " · ")
        let short = [activeSideLabel, harmonicReadout].compactMap { $0 }.joined(separator: " · ")
        let format = PlayerIcons.compactFormatSummary(for: track)
        ViewThatFits(in: .horizontal) {
            Text(full.isEmpty ? format : full).fixedSize()
            Text(short.isEmpty ? format : short)
        }
        .font(SKTokens.monoCaption(textSize))
        .foregroundStyle(palette.secondaryInk)
        .monospacedDigit()
        .lineLimit(1)
        .help(full.isEmpty ? format : full)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(full.isEmpty ? format : full)
    }
}

// MARK: - Isolated 5Hz Mini Player Timeline

struct FloatingPlayerView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var p
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var unlock = false
    var openLibrary: () -> Void
    private var mode: StudioListeningPreferences { state.studioListening }

    private var liveRadio: Bool {
        let radio = state.internetRadioPlayer
        return !state.isABXBlindSessionActive && radio.activeStation != nil && (radio.isPlaying || radio.isBuffering)
    }

    private var visibleTrack: Track? {
        (state.isABXBlindSessionActive || liveRadio) ? nil : state.currentTrack
    }

    private var skipDisabled: Bool {
        state.currentTrack == nil || liveRadio || state.isABXBlindSessionActive
    }

    private var isEmptyUnplayable: Bool {
        !liveRadio && !state.isABXBlindSessionActive
            && state.currentTrack == nil && state.queueTrackIDs.isEmpty && state.shouldShowEmptyLibrary
    }

    private var displayTitle: String {
        if state.isABXBlindSessionActive { return String(localized: "Double-Blind ABX") }
        if liveRadio {
            let radio = state.internetRadioPlayer
            return radio.liveTitle.isEmpty ? (radio.activeStation?.name ?? String(localized: "Live Radio")) : radio.liveTitle
        }
        return visibleTrack?.displayTitle ?? "SonoKeep"
    }

    private var displaySubtitle: String {
        if state.isABXBlindSessionActive { return String(localized: "Private Listening") }
        if liveRadio {
            let radio = state.internetRadioPlayer
            return radio.liveArtist.isEmpty ? (radio.activeStation?.name ?? String(localized: "Live Radio")) : radio.liveArtist
        }
        return visibleTrack?.artistDisplay ?? String(localized: "Not Playing")
    }

    var body: some View {
        VStack(spacing: 0) {
            if mode.miniPlayerDock != .floating {
                dockedStrip
            } else {
                switch mode.miniPlayerStyle {
                case .standard:
                    VStack(spacing: 0) {
                        MenuBarMiniPlayerView(showOpenWindowButton: false, onOpenMainWindow: openLibrary)
                            .padding(.top, 4)
                        Spacer(minLength: 0)
                        Rectangle()
                            .fill(p.hairline)
                            .frame(height: SKTokens.hairlineWidth(displayScale: displayScale, increaseContrast: contrast == .increased))
                        HStack(spacing: 8) {
                            pin
                            outputDeviceMenu(compactIconOnly: true)
                            Spacer()
                            Button("Show Library", action: openLibrary)
                                .font(.caption.weight(.medium))
                            more
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                    }
                    .frame(width: 280, height: 304)
                case .microStrip:
                    GeometryReader { geo in
                        HStack(spacing: 9) {
                            cover(40)
                            Text(displayTitle).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            if geo.size.width >= 292 {
                                StudioTransport(compact: false)
                            } else {
                                let playing = state.playbackStatus == .playing
                                Button(
                                    liveRadio ? "Stop Internet Radio" : (playing ? "Pause" : "Play"),
                                    systemImage: liveRadio ? "stop.fill" : (playing ? "pause.fill" : "play.fill")
                                ) {
                                    if liveRadio { state.stopInternetRadio() } else { state.togglePlayPause() }
                                }
                                .labelStyle(.iconOnly)
                                .foregroundStyle(liveRadio ? p.playerAccent : (isEmptyUnplayable ? p.tertiaryInk : p.ink))
                                .disabled(isEmptyUnplayable)
                            }
                            Button("Expand", systemImage: "arrow.up.left.and.arrow.down.right") {
                                state.listeningBinding(\.miniPlayerStyle).wrappedValue = .compactDeck
                            }.labelStyle(.iconOnly)
                            more
                        }.padding(8)
                    }
                    .frame(minWidth: 260, maxWidth: 480, minHeight: 56, maxHeight: 56)
                case .compactDeck:
                    deck
                    if mode.miniPlayerShowQueue {
                        Divider()
                        ScrollView { StudioUpNext().padding(14) }
                            .frame(minHeight: 119, maxHeight: .infinity)
                    }
                }
            }
            if state.studioLocked && (mode.miniPlayerStyle.isStudioPass || mode.miniPlayerDock.isStudioPass) && mode.miniPlayerDock == .floating {
                HStack {
                    Text("Preview")
                    Spacer()
                    Button("Unlock") { unlock = true }
                    Button("Revert") { state.revertStudioPreview() }
                }.padding(.horizontal, 12).frame(height: 28).background(p.surface)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .foregroundStyle(p.ink).buttonStyle(.plain).background(p.background)
        .sheet(isPresented: $unlock) {
            StudioPassSheet()
                .skThemedPresentation(appState: state)
        }
    }

    /// 52 pt full-width desktop-edge docked strip (Studio Pass A7).
    private var dockedStrip: some View {
        HStack(spacing: 12) {
            cover(36)
            VStack(alignment: .leading, spacing: 1) {
                Text(displayTitle)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(p.ink)
                    .lineLimit(1)
                Text(displaySubtitle)
                    .font(.caption)
                    .foregroundStyle(p.secondaryInk)
                    .lineLimit(1)
            }
            .frame(minWidth: 130, maxWidth: 240, alignment: .leading)

            StudioTransport(compact: false)

            MiniPlayerTimelineView(
                progress: state.playbackProgress,
                isIdle: visibleTrack == nil,
                fallbackDurationSeconds: visibleTrack?.effectiveDurationSeconds ?? 0
            ) { targetSeconds in
                state.seek(to: targetSeconds)
            }
            .frame(minWidth: 160, maxWidth: 380)

            Spacer(minLength: 4)

            if state.studioLocked && mode.miniPlayerDock.isStudioPass {
                Button("Unlock") { unlock = true }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(p.accentText)
                Button("Revert") { state.revertStudioPreview() }
                    .font(.caption)
                    .foregroundStyle(p.secondaryInk)
            }

            TransportAppVolumeControlView(showReadout: false, sliderWidth: 74)

            Button("Float", systemImage: "macwindow") {
                state.listeningBinding(\.miniPlayerDock).wrappedValue = .floating
            }
            .labelStyle(.iconOnly)
            .help("Undock to Floating Window")
            .accessibilityLabel("Float Mini Player")

            more
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
        .background(p.surface)
        .overlay(alignment: mode.miniPlayerDock == .topEdge ? .bottom : .top) {
            Rectangle().fill(p.hairline).frame(height: SKTokens.hairlineWidth(displayScale: displayScale, increaseContrast: contrast == .increased))
        }
    }
    private func cover(_ size: CGFloat) -> some View {
        StudioFramedArtwork(
            style: state.studioArtworkFrame,
            size: size,
            cleanCornerRadius: p.coverRadius,
            artworkPrimaryColor: visibleTrack == nil ? nil : state.activeArtworkSeed?.primary
        ) {
            if state.isABXBlindSessionActive {
                RoundedRectangle(cornerRadius: p.coverRadius, style: .continuous)
                    .fill(p.surface)
                    .frame(width: size, height: size)
                    .overlay(
                        Image(systemName: "ear.and.waveform")
                            .font(.system(size: max(12, size * 0.34)))
                            .foregroundStyle(p.playerAccent)
                    )
            } else if liveRadio {
                RoundedRectangle(cornerRadius: p.coverRadius, style: .continuous)
                    .fill(p.playerAccent.opacity(0.14))
                    .frame(width: size, height: size)
                    .overlay(
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: max(12, size * 0.34)))
                            .foregroundStyle(p.playerAccent)
                    )
            } else {
                CachedArtworkView(
                    hash: visibleTrack?.artworkHash,
                    fallbackPath: visibleTrack?.filePath,
                    size: size,
                    cornerRadius: p.coverRadius,
                    isRawFrameContent: true
                )
            }
        }
    }
    private var pin: some View {
        Button("Always on Top", systemImage: mode.miniPlayerAlwaysOnTop ? "pin.fill" : "pin") { state.togglePin() }
            .labelStyle(.iconOnly).help("Always on Top")
    }
    private func outputDeviceMenu(compactIconOnly: Bool) -> some View {
        Menu {
            if state.outputDevices.isEmpty {
                Text("No output devices")
            } else {
                Picker(
                    "Output Device",
                    selection: Binding<String?>(
                        get: { state.activeOutputDevice?.uid },
                        set: { uid in
                            if let uid, let dev = state.outputDevices.first(where: { $0.uid == uid }) {
                                state.selectOutputDevice(dev)
                            }
                        }
                    )
                ) {
                    ForEach(state.outputDevices) { device in
                        Text(device.name).tag(Optional(device.uid))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Divider()
            Button("Refresh Output Devices") {
                state.refreshAudioDevices()
            }
        } label: {
            if compactIconOnly {
                Image(systemName: state.activeOutputDevice.map { PlayerIcons.symbol(for: $0.transportType) } ?? "hifispeaker")
                    .font(.caption)
                    .foregroundStyle(p.secondaryInk)
            } else {
                Text(state.activeOutputDevice?.name ?? String(localized: "System Output"))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 165, alignment: .leading)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: compactIconOnly, vertical: true)
        .help("Audio Output: \(state.activeOutputDevice?.name ?? String(localized: "System Output"))")
        .accessibilityLabel("Output device menu")
    }
    private var more: some View {
        Menu {
            Button("Show Library", action: openLibrary)
            Button("Next") { Task { await state.nextTrack() } }
                .disabled(skipDisabled)
            Toggle("Always on Top", isOn: state.listeningBinding(\.miniPlayerAlwaysOnTop))
            Picker(String(localized: "miniPlayer.style", defaultValue: "Style"), selection: state.listeningBinding(\.miniPlayerStyle)) {
                ForEach(StudioMiniPlayerStyle.allCases) { Text($0.displayName).tag($0) }
            }
            Picker("Position", selection: state.listeningBinding(\.miniPlayerDock)) {
                ForEach(StudioMiniPlayerDock.allCases) { Text($0.displayName).tag($0) }
            }
            if state.studioLocked { Button("Unlock Studio Pass") { unlock = true } }
            Button("Close Mini Player") { state.toggleMiniPlayer() }
        } label: { Label("More", systemImage: "ellipsis.circle").labelStyle(.iconOnly) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }
    private var deck: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                cover(90)
                VStack(alignment: .leading, spacing: 6) {
                    Text(displayTitle).font(.headline)
                    Text(displaySubtitle).foregroundStyle(p.secondaryInk)
                    if let track = visibleTrack {
                        HStack {
                            PlayerStarRatingControl(rating: track.rating, isSkippedInAutomation: track.isSkippedInAutomation, starSize: 11, takesKeyboardByItself: false) { value in
                                Task { await state.setTrackRating(trackID: track.id, rating: value) }
                            }
                            Spacer()
                            Button("Love", systemImage: track.isLoved ? "heart.fill" : "heart") {
                                Task { await state.setTrackLoved(trackID: track.id, isLoved: !track.isLoved) }
                            }
                            .labelStyle(.iconOnly)
                            .foregroundStyle(track.isLoved ? p.playerAccent : p.secondaryInk)
                        }
                    }
                }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }
            MiniPlayerTimelineView(progress: state.playbackProgress, isIdle: visibleTrack == nil,
                                   fallbackDurationSeconds: visibleTrack?.effectiveDurationSeconds ?? 0, onSeek: { state.seek(to: $0) })
            HStack {
                pin
                Spacer()
                StudioTransport()
                Spacer()
                Button("Up Next", systemImage: "list.bullet") { state.listeningBinding(\.miniPlayerShowQueue).wrappedValue.toggle() }
                    .labelStyle(.iconOnly).foregroundStyle(mode.miniPlayerShowQueue ? p.playerAccent : p.ink)
            }
            HStack {
                outputDeviceMenu(compactIconOnly: false)
                Spacer()
                Button("Show Library", action: openLibrary).fixedSize()
                more
            }.font(.caption)
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .frame(width: 320, height: 232)
    }
}

private struct MiniPlayerTimelineView: View {
    @State private var cueMarkers: [Double] = []
    @EnvironmentObject private var state: AppState
    @ObservedObject var progress: PlaybackProgressState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    let isIdle: Bool
    let fallbackDurationSeconds: Double
    let onSeek: (Double) -> Void

    private var effectiveDuration: Double {
        if progress.durationSeconds > 0 { return progress.durationSeconds }
        return fallbackDurationSeconds
    }

    var body: some View {
        VStack(spacing: 2) {
            let envelope = progress.spectralWaveformEnvelope
            WaveformSeekbarView(
                peaks: envelope?.peaks ?? progress.currentWaveform,
                rms: envelope?.rms ?? [],
                spectralBins: envelope?.spectralBins,
                presentation: state.studioAppearance.waveformPresentation,
                archivalPreset: state.studioAppearance.waveformInkPreset,
                songID: state.currentTrack?.id,
                currentTime: progress.currentTimeSeconds,
                duration: effectiveDuration,
                cueMarkerProgresses: cueMarkers,
                bookmarks: state.currentTrackBookmarks,
                abLoop: state.abLoop,
                onSeek: onSeek,
                onSelectBookmark: { bookmark in Task { await state.jumpToBookmark(bookmark) } }
            )
            .frame(height: 18)
            .onChange(of: state.currentTrack?.id, initial: true) { _, _ in
                cueMarkers = state.waveformCueMarkers()
            }
            .opacity(isIdle ? 0.35 : 1.0)
            .disabled(isIdle)
            .allowsHitTesting(!isIdle)
            .accessibilityHidden(isIdle)

            HStack {
                Text(WaveformSeekbarView.formatTimestamp(progress.currentTimeSeconds))
                Spacer()
                Text(WaveformSeekbarView.formatTimestamp(effectiveDuration))
            }
            .font(SKTokens.monoCaption(textSize))
            .monospacedDigit()
            .foregroundStyle(palette.secondaryInk)
            // As in the main window: these are the times of the song that waits, not of the radio.
            .opacity(isIdle ? 0 : 1)
            .accessibilityHidden(isIdle)
        }
    }
}

// MARK: - Menu-Bar Status Item & Popover Controller

/// Manages the native macOS `NSStatusItem` and `NSPopover` hosting `MenuBarMiniPlayerView`.
@MainActor
public final class MenuBarMiniPlayerController: NSObject, NSMenuDelegate, NSPopoverDelegate {
    private let appState: AppState
    private var statusItem: NSStatusItem?
    private let popover: NSPopover
    private var cancellables: Set<AnyCancellable> = []

    public private(set) var isEnabled: Bool = false
    public var onOpenMainWindow: (() -> Void)?

    internal var popoverForTesting: NSPopover { popover }
    internal var hasAttachedPopoverContentForTesting: Bool { popover.contentViewController != nil }

    public init(appState: AppState) {
        self.appState = appState
        self.popover = NSPopover()
        super.init()

        self.popover.behavior = .transient
        self.popover.animates = true
        self.popover.delegate = self

        observePlaybackState()
    }

    internal func ensurePopoverContentLoadedForTesting() {
        ensurePopoverContentLoaded()
    }

    private func ensurePopoverContentLoaded() {
        guard popover.contentViewController == nil else { return }
        let hosting = NSHostingController(
            rootView: MenuBarMiniPlayerView(onOpenMainWindow: { [weak self] in
                self?.closePopover()
                self?.onOpenMainWindow?()
                NSApp.activateAppCompat()
            })
            .skThemedPresentation(appState: appState)
        )
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting
    }

    private func syncPopoverAppearance() {
        guard popover.isShown || popover.contentViewController != nil else { return }
        let palette = SKTokens.palette(
            appearance: appState.studioAppearance,
            dark: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
            seed: appState.activeArtworkSeed
        )
        popover.appearance = SKTokens.nsAppearance(for: palette.preferredColorScheme)
    }

    private var isLiveRadioActive: Bool {
        let radio = appState.internetRadioPlayer
        return !appState.isABXBlindSessionActive
            && radio.activeStation != nil
            && (radio.isPlaying || radio.isBuffering)
    }

    /// Shows or removes the macOS menu-bar status item cleanly.
    public func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled

        if enabled {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            if let button = item.button {
                button.target = self
                button.action = #selector(statusItemClicked(_:))
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
                button.setAccessibilityLabel(String(localized: "SonoKeep Mini Player"))
            }
            self.statusItem = item
            updateStatusItemAppearance()
        } else {
            closePopover()
            if let item = statusItem {
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
            }
        }
    }

    /// Toggles visibility of the mini-player popover anchored to the menu-bar icon.
    public func togglePopover() {
        if popover.isShown {
            closePopover()
            return
        }
        if !isEnabled {
            setEnabled(true)
        }
        guard let button = statusItem?.button else { return }
        ensurePopoverContentLoaded()
        syncPopoverAppearance()
        appState.refreshAudioDevices()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    /// Closes the mini-player popover if visible.
    public func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    public func popoverDidClose(_ notification: Notification) {
        guard !popover.isShown else { return }
        popover.contentViewController = nil
    }

    @objc private func statusItemClicked(_ sender: AnyObject?) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)
        if isRightClick {
            showStatusItemContextMenu()
        } else {
            togglePopover()
        }
    }

    private func showStatusItemContextMenu() {
        guard let item = statusItem, let button = item.button else { return }
        closePopover()

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        let liveRadio = isLiveRadioActive
        let isPlaying = (appState.playbackStatus == .playing)
        let canSkip = appState.currentTrack != nil && !liveRadio && !appState.isABXBlindSessionActive
        let isEmptyUnplayable = !liveRadio && !appState.isABXBlindSessionActive
            && appState.currentTrack == nil && appState.queueTrackIDs.isEmpty && appState.shouldShowEmptyLibrary

        let playPauseTitle = liveRadio ? String(localized: "Stop Internet Radio") : (isPlaying ? String(localized: "Pause") : String(localized: "Play"))
        let playPauseItem = NSMenuItem(
            title: playPauseTitle,
            action: #selector(menuTogglePlayPause(_:)),
            keyEquivalent: ""
        )
        playPauseItem.target = self
        playPauseItem.isEnabled = !isEmptyUnplayable
        menu.addItem(playPauseItem)

        let nextItem = NSMenuItem(
            title: String(localized: "Next Track"),
            action: #selector(menuNextTrack(_:)),
            keyEquivalent: ""
        )
        nextItem.target = self
        nextItem.isEnabled = canSkip
        menu.addItem(nextItem)

        let previousItem = NSMenuItem(
            title: String(localized: "Previous Track"),
            action: #selector(menuPreviousTrack(_:)),
            keyEquivalent: ""
        )
        previousItem.target = self
        previousItem.isEnabled = canSkip
        menu.addItem(previousItem)

        menu.addItem(.separator())

        let openItem = NSMenuItem(
            title: String(localized: "Open SonoKeep"),
            action: #selector(menuOpenMainWindow(_:)),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: String(localized: "Quit SonoKeep"),
            action: #selector(menuQuitApp(_:)),
            keyEquivalent: ""
        )
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        button.performClick(nil)
        item.menu = nil
    }

    public func menuDidClose(_ menu: NSMenu) {
        statusItem?.menu = nil
    }

    @objc private func menuTogglePlayPause(_ sender: AnyObject?) {
        if isLiveRadioActive {
            appState.stopInternetRadio()
        } else {
            appState.togglePlayPause()
        }
    }

    @objc private func menuNextTrack(_ sender: AnyObject?) {
        Task { await appState.nextTrack() }
    }

    @objc private func menuPreviousTrack(_ sender: AnyObject?) {
        Task { await appState.previousTrack() }
    }

    @objc private func menuOpenMainWindow(_ sender: AnyObject?) {
        closePopover()
        onOpenMainWindow?()
        NSApp.activateAppCompat()
    }

    @objc private func menuQuitApp(_ sender: AnyObject?) {
        NSApp.terminate(nil)
    }

    // MARK: - Live Status Item Icon & Tooltip Sync

    private func observePlaybackState() {
        Publishers.CombineLatest4(
            appState.$playbackStatus,
            appState.$currentTrack,
            appState.$isABXBlindSessionActive,
            appState.internetRadioPlayer.$isPlaying
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _, _ in
            self?.updateStatusItemAppearance()
        }
        .store(in: &cancellables)

        Publishers.CombineLatest3(
            appState.internetRadioPlayer.$activeStation,
            appState.internetRadioPlayer.$isBuffering,
            appState.internetRadioPlayer.$liveTitle
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _ in
            self?.updateStatusItemAppearance()
        }
        .store(in: &cancellables)

        appState.$preferences
            .map(\.menuBarMiniPlayerEnabled)
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in
                self?.setEnabled(enabled)
            }
            .store(in: &cancellables)

        appState.$preferences
            .map(\.effectiveStudioAppearance)
            .removeDuplicates()
            .map { _ in () }
            .merge(
                with: appState.$studioPreviewPatch.map { _ in () },
                appState.$activeArtworkSeed.map { _ in () }
            )
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncPopoverAppearance()
            }
            .store(in: &cancellables)
    }

    private func updateStatusItemAppearance() {
        guard let button = statusItem?.button else { return }

        let liveRadio = isLiveRadioActive
        let isPlaying = (appState.playbackStatus == .playing) || liveRadio
        let tooltip: String
        if appState.isABXBlindSessionActive {
            tooltip = String(localized: "SonoKeep · Double-Blind ABX")
        } else if liveRadio {
            let radio = appState.internetRadioPlayer
            let name = radio.liveTitle.isEmpty ? (radio.activeStation?.name ?? String(localized: "Internet Radio")) : radio.liveTitle
            tooltip = radio.isBuffering ? String(localized: "SonoKeep (Buffering Radio): \(name)") : String(localized: "SonoKeep (Live Radio): \(name)")
        } else {
            switch appState.playbackStatus {
            case .playing:
                if let track = appState.currentTrack {
                    let artist = track.artistDisplay.isEmpty ? "" : " · \(track.artistDisplay)"
                    tooltip = String(localized: "SonoKeep (Playing): \(track.displayTitle)\(artist)")
                } else {
                    tooltip = String(localized: "SonoKeep · Playing")
                }
            case .paused:
                if let track = appState.currentTrack {
                    let artist = track.artistDisplay.isEmpty ? "" : " · \(track.artistDisplay)"
                    tooltip = String(localized: "SonoKeep (Paused): \(track.displayTitle)\(artist)")
                } else {
                    tooltip = String(localized: "SonoKeep · Paused")
                }
            case .loading:
                tooltip = String(localized: "SonoKeep · Loading Track…")
            case .stopped:
                tooltip = "SonoKeep"
            }
        }

        button.image = isPlaying ? Self.playingStatusIcon : Self.idleStatusIcon
        button.setAccessibilityLabel(tooltip)
        button.toolTip = tooltip
    }

    private static let idleStatusIcon: NSImage = makeSonoKeepStatusIcon(isPlaying: false)
    private static let playingStatusIcon: NSImage = makeSonoKeepStatusIcon(isPlaying: true)

    /// Bespoke pixel-aligned 18×18pt macOS menu bar template icon echoing the SonoKeep
    /// archival sleeve + emerging master disc silhouette (never generic SF Symbols).
    private static func makeSonoKeepStatusIcon(isPlaying: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            // Use opaque black (alpha = 1.0) so AppKit template compositing matches native
            // system status bar icons (Bluetooth, Wi-Fi) at full contrast in Light and Dark mode.
            NSColor.black.setFill()

            let sx = rect.width / 18.0
            let sy = rect.height / 18.0

            // Left archival sleeve ("Keep") with negative-space top catalog pill
            let sleevePath = NSBezierPath()
            sleevePath.windingRule = .evenOdd
            sleevePath.appendRoundedRect(
                NSRect(x: rect.minX + 1.5 * sx, y: rect.minY + 2.5 * sy, width: 7.8 * sx, height: 13.0 * sy),
                xRadius: 1.5 * sx,
                yRadius: 1.5 * sy
            )
            sleevePath.appendRoundedRect(
                NSRect(x: rect.minX + 3.6 * sx, y: rect.minY + 11.8 * sy, width: 3.6 * sx, height: 1.35 * sy),
                xRadius: 0.65 * sx,
                yRadius: 0.65 * sy
            )
            if isPlaying {
                sleevePath.appendRoundedRect(
                    NSRect(x: rect.minX + 3.6 * sx, y: rect.minY + 4.8 * sy, width: 3.8 * sx, height: 1.15 * sy),
                    xRadius: 0.55 * sx,
                    yRadius: 0.55 * sy
                )
            }
            sleevePath.fill()

            // Right emerging master disc ("Sono") with 1pt separation & negative-space spindle cutout
            let discPath = NSBezierPath()
            discPath.windingRule = .evenOdd
            let cx = rect.minX + 10.3 * sx
            let cy = rect.minY + 9.0 * sy
            let outerR = 6.0 * sx
            let innerR = 2.0 * sx

            discPath.move(to: CGPoint(x: cx, y: cy - outerR))
            discPath.appendArc(withCenter: CGPoint(x: cx, y: cy), radius: outerR, startAngle: -90, endAngle: 90, clockwise: false)
            discPath.close()

            discPath.move(to: CGPoint(x: cx, y: cy - innerR))
            discPath.appendArc(withCenter: CGPoint(x: cx, y: cy), radius: innerR, startAngle: -90, endAngle: 90, clockwise: false)
            discPath.close()
            discPath.fill()

            if isPlaying {
                let indicator = NSBezierPath(
                    ovalIn: NSRect(x: rect.minX + 15.2 * sx, y: rect.minY + 13.8 * sy, width: 2.0 * sx, height: 2.0 * sy)
                )
                indicator.fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

// MARK: - Floating Mini Player Panel Controller (⌘⌥M)

/// `NSPanel` subclass whose `minSize`/`maxSize` cannot be wiped back to `(0, 0)..(∞, ∞)` by SwiftUI's
/// `NSHostingController` on macOS 15–26 layout passes.
private final class ConstrainedMiniPlayerPanel: NSPanel {
    var lockedContentMinSize: NSSize?
    var lockedContentMaxSize: NSSize?
    var onSpace: (() -> Void)?

    /// Only keys that nothing in the panel has used come here, such as Space without a button chosen with the keyboard.
    override func keyDown(with event: NSEvent) {
        guard event.keyCode == 49, let onSpace,
              event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) else { return super.keyDown(with: event) }
        if !event.isARepeat { onSpace() }
    }

    override var minSize: NSSize {
        get {
            if let locked = lockedContentMinSize {
                return frameRect(forContentRect: NSRect(origin: .zero, size: locked)).size
            }
            return super.minSize
        }
        set { super.minSize = newValue }
    }

    override var maxSize: NSSize {
        get {
            if let locked = lockedContentMaxSize {
                return frameRect(forContentRect: NSRect(origin: .zero, size: locked)).size
            }
            return super.maxSize
        }
        set { super.maxSize = newValue }
    }
}

/// Always-on-top non-activating floating NSPanel hosting `MenuBarMiniPlayerView`.
@MainActor
public final class FloatingMiniPlayerController: NSObject, NSWindowDelegate {
    private let appState: AppState
    private var panel: ConstrainedMiniPlayerPanel?
    private var cancellables: Set<AnyCancellable> = []
    public var onOpenMainWindow: (() -> Void)?
    private static let floatingFrameKey = "SonoKeepFloatingMiniPlayer.floatingFrame.v2"
    private var isProgrammaticFrameUpdate = false
    private var activeMinContentSize = NSSize(width: 280, height: 304)
    private var activeMaxContentSize = NSSize(width: 280, height: 304)

    public init(appState: AppState) {
        self.appState = appState
        super.init()

        appState.$preferences.map(\.effectiveStudioListening).removeDuplicates().map { _ in () }
            .merge(with: appState.$studioPreviewPatch.map { _ in () }, appState.$hasStudioPassEntitlement.map { _ in () },
                   NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification).map { _ in () })
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.resizePanel() }
            .store(in: &cancellables)

        appState.$preferences
            .map(\.effectiveStudioAppearance)
            .removeDuplicates()
            .map { _ in () }
            .merge(
                with: appState.$studioPreviewPatch.map { _ in () },
                appState.$activeArtworkSeed.map { _ in () }
            )
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncPanelAppearance() }
            .store(in: &cancellables)
    }

    private var previousStyle: StudioMiniPlayerStyle?
    private var previousDock: StudioMiniPlayerDock = .floating
    /// The displays when the panel was docked. macOS moves it itself when one is added, removed or changed.
    internal var displaysWhenDocked: [NSRect] = []
    private var lastFloatingFrame: NSRect?
    private var savedPanelFrameOnDetach: NSRect?

    internal var panelForTesting: NSPanel? { panel }
    internal var hasAttachedContentForTesting: Bool { panel?.contentViewController != nil }
    internal func syncPanelAppearanceForTesting() { syncPanelAppearance() }
    internal func resizePanelForTesting() { resizePanel() }

    private func loadPersistedFloatingFrame() -> NSRect? { Self.savedFloatingFrame(in: .standard) }

    /// Version 1.0 let AppKit save the place, as eight numbers: the window's frame and that of its screen.
    internal static func savedFloatingFrame(in defaults: UserDefaults) -> NSRect? {
        let rect: NSRect
        if let raw = defaults.string(forKey: floatingFrameKey) {
            rect = NSRectFromString(raw)
        } else {
            let numbers = (defaults.string(forKey: "NSWindow Frame SonoKeepFloatingMiniPlayer") ?? "")
                .split(separator: " ").compactMap { Double($0) }
            guard numbers.count >= 4 else { return nil }
            rect = NSRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        }
        return (rect.width >= 240 && rect.height >= 48) ? rect : nil
    }

    private func persistFloatingFrame(_ frame: NSRect) {
        guard frame.width >= 240 && frame.height >= 48 else { return }
        lastFloatingFrame = frame
        UserDefaults.standard.set(NSStringFromRect(frame), forKey: Self.floatingFrameKey)
    }

    public func windowDidMove(_ notification: Notification) {
        guard !isProgrammaticFrameUpdate, let panel else { return }
        let dock = appState.studioListening.miniPlayerDock
        if dock == .floating {
            persistFloatingFrame(panel.frame)
            return
        }
        // `resizePanel` docks it again as soon as macOS has reported the change.
        guard displaysWhenDocked == NSScreen.screens.map(\.frame) else { return }
        // Drag-away undocking (A7): dragging > 24 pt away from the docked screen edge restores Floating mode.
        let visible = (panel.screen ?? NSScreen.main)?.visibleFrame ?? panel.frame
        let dockedY = dock == .topEdge ? (visible.maxY - 52) : visible.minY
        if abs(panel.frame.origin.y - dockedY) > 24 {
            appState.listeningBinding(\.miniPlayerDock).wrappedValue = .floating
        }
    }

    public func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard !isProgrammaticFrameUpdate else { return frameSize }
        let minFrame = sender.frameRect(forContentRect: NSRect(origin: .zero, size: activeMinContentSize)).size
        let maxFrame = sender.frameRect(forContentRect: NSRect(origin: .zero, size: activeMaxContentSize)).size
        return NSSize(
            width: min(maxFrame.width, max(minFrame.width, frameSize.width)),
            height: min(maxFrame.height, max(minFrame.height, frameSize.height))
        )
    }

    public func windowDidEndLiveResize(_ notification: Notification) {
        guard !isProgrammaticFrameUpdate, let panel, appState.studioListening.miniPlayerDock == .floating else { return }
        persistFloatingFrame(panel.frame)
    }

    public func windowWillClose(_ notification: Notification) {
        detachContentPreservingFrame()
    }

        /// Converts a saved outer floating window frame through `contentRect` and `frameRect` consistently so
        /// titlebar chrome height never drifts across repeated dock -> undock cycles (M10).
        internal static func restoredFloatingFrame(
            savedOuterFrame: NSRect,
            for panel: NSPanel,
            minContentSize: NSSize,
            maxContentSize: NSSize,
            visibleScreenFrame: NSRect
        ) -> NSRect {
            let savedContent = panel.contentRect(forFrameRect: savedOuterFrame)
            let clampedContentSize = NSSize(
                width: min(maxContentSize.width, max(minContentSize.width, savedContent.width)),
                height: min(maxContentSize.height, max(minContentSize.height, savedContent.height))
            )
            var frame = panel.frameRect(forContentRect: NSRect(origin: savedContent.origin, size: clampedContentSize))
            frame.origin.x = max(visibleScreenFrame.minX, min(savedOuterFrame.minX, visibleScreenFrame.maxX - frame.width))
            frame.origin.y = max(visibleScreenFrame.minY, min(savedOuterFrame.maxY, visibleScreenFrame.maxY) - frame.height)
            return frame
        }

        private func computeFloatingFrame(
            panel: NSPanel,
            undocking: Bool,
            savedFloating: NSRect?,
            sameStyle: Bool,
            strip: Bool,
            drawer: Bool,
            width: CGFloat,
            height: CGFloat,
            minSize: NSSize,
            maxSize: NSSize,
            visible: NSRect
        ) -> NSRect {
            if undocking, let restored = savedFloating, sameStyle {
                return Self.restoredFloatingFrame(
                    savedOuterFrame: restored,
                    for: panel,
                    minContentSize: minSize,
                    maxContentSize: maxSize,
                    visibleScreenFrame: visible
                )
            }
            let original = (undocking ? savedFloating : nil) ?? panel.frame
            let savedContent = savedFloating.map { panel.contentRect(forFrameRect: $0) }
            let baseWidth = undocking ? (savedContent?.width ?? width) : panel.contentLayoutRect.width
            let baseHeight = undocking ? (savedContent?.height ?? height) : panel.contentLayoutRect.height
            let requested = NSSize(
                width: strip && sameStyle ? min(maxSize.width, max(minSize.width, baseWidth)) : width,
                height: height + (drawer ? min(320, max(120, baseHeight - height)) : 0)
            )
            var frame = panel.frameRect(forContentRect: NSRect(origin: .zero, size: requested))
            frame.origin.x = max(visible.minX, min(original.minX, visible.maxX - frame.width))
            frame.origin.y = max(visible.minY, min(original.maxY, visible.maxY) - frame.height)
            return frame
        }

        private func resizePanel(force: Bool = false) {
            guard let panel, force || panel.contentViewController != nil else { return }
            syncPanelAppearance(force: force)
            isProgrammaticFrameUpdate = true
            defer { isProgrammaticFrameUpdate = false }

            let settings = appState.studioListening
            let dock = settings.miniPlayerDock
            let visible = (panel.screen ?? NSScreen.main)?.visibleFrame ?? panel.frame

            if dock != .floating {
                if previousDock == .floating {
                    persistFloatingFrame(panel.frame)
                }
                let dockedHeight: CGFloat = 52
                let dockedMin = NSSize(width: 640, height: dockedHeight)
                let dockedMax = NSSize(width: visible.width, height: dockedHeight)
                activeMinContentSize = dockedMin
                activeMaxContentSize = dockedMax
                panel.lockedContentMinSize = dockedMin
                panel.lockedContentMaxSize = dockedMax
                panel.styleMask = [.borderless, .nonactivatingPanel]
                panel.contentMinSize = dockedMin
                panel.contentMaxSize = dockedMax
                let y = dock == .topEdge ? (visible.maxY - dockedHeight) : visible.minY
                displaysWhenDocked = NSScreen.screens.map(\.frame)
                panel.setFrame(NSRect(x: visible.minX, y: y, width: visible.width, height: dockedHeight), display: true)
                panel.level = settings.miniPlayerAlwaysOnTop ? .floating : .normal
                previousDock = dock
                previousStyle = settings.miniPlayerStyle
                return
            }

            let style = settings.miniPlayerStyle
            let bar: CGFloat = appState.studioLocked && style.isStudioPass ? 28 : 0
            let drawer = style == .compactDeck && settings.miniPlayerShowQueue
            let width: CGFloat = style == .standard ? 280 : 320
            let contentHeight: CGFloat = (style == .standard ? 304 : style == .microStrip ? 56 : 232) + bar
            let strip = style == .microStrip
            let allowResize = strip || drawer
            let minSize = NSSize(width: strip ? 260 : width, height: contentHeight + (drawer ? 120 : 0))
            let maxSize = NSSize(width: strip ? 480 : width, height: contentHeight + (drawer ? 320 : 0))

            let undocking = previousDock != .floating
            var desiredMask: NSWindow.StyleMask = [.titled, .closable, .utilityWindow, .nonactivatingPanel]
            if allowResize {
                desiredMask.insert(.resizable)
            }
            if undocking || panel.styleMask != desiredMask {
                panel.styleMask = desiredMask
                panel.title = String(localized: "Mini Player")
                panel.titlebarAppearsTransparent = true
            }
            panel.standardWindowButton(.zoomButton)?.isEnabled = false

            let savedFloating = lastFloatingFrame ?? loadPersistedFloatingFrame()
            activeMinContentSize = minSize
            activeMaxContentSize = maxSize
            panel.lockedContentMinSize = minSize
            panel.lockedContentMaxSize = maxSize
            panel.contentMinSize = .zero
            panel.contentMaxSize = maxSize
            panel.contentMinSize = minSize

            let frame = computeFloatingFrame(
                panel: panel,
                undocking: undocking,
                savedFloating: savedFloating,
                sameStyle: previousStyle == style,
                strip: strip,
                drawer: drawer,
                width: width,
                height: contentHeight,
                minSize: minSize,
                maxSize: maxSize,
                visible: visible
            )
            panel.setFrame(frame, display: true)
            persistFloatingFrame(frame)
            panel.level = settings.miniPlayerAlwaysOnTop ? .floating : .normal
            previousStyle = style
            previousDock = .floating
        }

    private func syncPanelAppearance(force: Bool = false) {
        guard let panel, force || panel.contentViewController != nil else { return }
        let palette = SKTokens.palette(
            appearance: appState.studioAppearance,
            dark: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
            seed: appState.activeArtworkSeed
        )
        SKTokens.syncWindowAppearance(panel, for: palette)
        panel.backgroundColor = palette.backgroundNSColor
    }

    private func attachContent(to targetPanel: NSPanel) {
        let hosting = NSHostingController(
            rootView: FloatingPlayerView(openLibrary: { [weak self] in
                self?.onOpenMainWindow?()
                NSApp.activateAppCompat()
            })
            .skThemedPresentation(appState: appState)
        )
        hosting.sizingOptions = []
        targetPanel.contentViewController = hosting
    }

    private func detachContentPreservingFrame() {
        guard let panel, panel.contentViewController != nil else { return }
        let savedFrame = panel.frame
        savedPanelFrameOnDetach = savedFrame
        if appState.studioListening.miniPlayerDock == .floating, previousDock == .floating {
            persistFloatingFrame(savedFrame)
        }
        if panel.isVisible {
            panel.orderOut(nil)
        }
        isProgrammaticFrameUpdate = true
        panel.contentViewController = nil
        isProgrammaticFrameUpdate = false
    }

    public var isVisible: Bool {
        panel?.isVisible ?? false
    }

    public func toggle() {
        if let panel, panel.isVisible {
            close()
            return
        }
        show()
    }

    public func show() {
        let targetPanel: NSPanel
        if let existing = panel {
            if existing.contentViewController == nil {
                attachContent(to: existing)
                if let restoredFrame = savedPanelFrameOnDetach ?? lastFloatingFrame {
                    isProgrammaticFrameUpdate = true
                    existing.setFrame(restoredFrame, display: false)
                    isProgrammaticFrameUpdate = false
                }
            }
            targetPanel = existing
        } else {
            let newPanel = ConstrainedMiniPlayerPanel(
                contentRect: NSRect(x: 0, y: 0, width: 280, height: 304),
                styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            newPanel.title = String(localized: "Mini Player")
            newPanel.isFloatingPanel = true
            newPanel.level = .floating
            newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            newPanel.hidesOnDeactivate = false
            newPanel.isMovableByWindowBackground = true
            newPanel.isReleasedWhenClosed = false
            newPanel.titlebarAppearsTransparent = true
            newPanel.standardWindowButton(.zoomButton)?.isEnabled = false
            newPanel.delegate = self
            newPanel.onSpace = { [weak self] in self?.appState.togglePlayPause() }

            attachContent(to: newPanel)

            if let saved = loadPersistedFloatingFrame() {
                newPanel.setFrame(saved, display: false)
                lastFloatingFrame = saved
                // The saved frame belongs to this style, so a resized strip keeps its width after relaunch.
                previousStyle = appState.studioListening.miniPlayerStyle
            } else if let screen = NSScreen.main ?? NSScreen.screens.first {
                let vis = screen.visibleFrame
                let origin = NSPoint(
                    x: vis.maxX - newPanel.frame.width - 24,
                    y: vis.maxY - newPanel.frame.height - 24
                )
                newPanel.setFrameOrigin(origin)
            }
            self.panel = newPanel
            targetPanel = newPanel
        }

        resizePanel(force: true)
        appState.refreshAudioDevices()
        targetPanel.orderFrontRegardless()
    }

    public func close() {
        guard let panel else { return }
        detachContentPreservingFrame()
        if panel.isVisible {
            panel.orderOut(nil)
        }
    }
}
