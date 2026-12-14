import SwiftUI
import UIKit
import SonoKeepCore

/// Compact Now Playing view supporting subtle album-art color wash,
/// optional Supporter `NowPlayingStyle`, real format & route telemetry, inline synced/unsynced
/// Lyrics, AirPlay picker, Per-Route EQ, Sleep Timer, Queue & Saved Queues, and clear error banner.
public struct NowPlayingView: View {
    @ObservedObject public var controller: MobilePlaybackController
    public var style: NowPlayingStyle
    public var onDismiss: (() -> Void)?
    public var onEditTags: ((Track) -> Void)?

    @Environment(\.dismiss) private var environmentDismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.nowPlayingLibrary) private var library
    @Environment(\.mobileStudio) private var studio
    @State private var lyricsHidden = false
    private var stage: StudioMobileStage { studio.playback == nil ? .init(legacy: style) : studio.value.listening.mobileStage }
    private var visualStyle: NowPlayingStyle { stage.legacyStyle }
    @State private var localPanel: IPadNowPlayingPanel?
    private let selectedPanel: Binding<IPadNowPlayingPanel?>?
    private var panel: Binding<IPadNowPlayingPanel?> { selectedPanel ?? $localPanel }
    private var showingLyrics: Bool { panel.wrappedValue == .lyrics || (stage == .lyrics && !lyricsHidden) }
    private func toggleLyrics() {
        if stage == .lyrics { lyricsHidden = showingLyrics; panel.wrappedValue = nil }
        else { panel.wrappedValue = showingLyrics ? nil : .lyrics }
    }
    private var showingQueue: Binding<Bool> {
        Binding(
            get: { panel.wrappedValue == .upNext || panel.wrappedValue == .savedQueues },
            set: { visible in
                if visible { panel.wrappedValue = .upNext }
                else { panel.wrappedValue = nil }
            }
        )
    }
    @State private var showingEQSheet = false
    @State private var showingSleepTimerSheet = false

    public init(
        controller: MobilePlaybackController,
        style: NowPlayingStyle = .standard,
        onDismiss: (() -> Void)? = nil,
        onEditTags: ((Track) -> Void)? = nil,
        panel: Binding<IPadNowPlayingPanel?>? = nil
    ) {
        self.controller = controller
        self.style = style
        self.onDismiss = onDismiss
        self.onEditTags = onEditTags
        self.selectedPanel = panel
    }

    private var activeRouteEQSettings: EQSettings {
        controller.perRouteEQ.settings(for: controller.telemetry.outputRouteKind)
    }

    private var isActiveRouteDSPActive: Bool {
        let settings = activeRouteEQSettings
        return settings.isEnabled
            || settings.headphoneProfileID != nil
            || settings.crossfeedPreset != .off
    }

    private var activeRouteDSPAccessibilityValue: String {
        let settings = activeRouteEQSettings
        var activeParts: [String] = []
        if settings.isEnabled { activeParts.append("Equalizer on") }
        if settings.headphoneProfileID != nil { activeParts.append("Headphone profile on") }
        if settings.crossfeedPreset != .off { activeParts.append("Crossfeed on") }
        return activeParts.isEmpty ? "Off" : activeParts.joined(separator: ", ")
    }

    private var currentTrackIdentity: String {
        let idString = controller.currentTrack?.id.uuidString ?? "none"
        return "\(controller.currentQueueIndex)-\(idString)"
    }

    public var body: some View {
        ZStack {
            subtleBackgroundWash
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar

                if let errorMessage = controller.lastPlaybackError, !errorMessage.isEmpty {
                    errorBanner(errorMessage)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 8)
                }

                if let track = controller.currentTrack {
                    GeometryReader { space in
                        playerBody(track, size: space.size)
                    }
                } else {
                    ContentUnavailableView {
                        Label("Not Playing", systemImage: "music.note")
                    } description: {
                        Text("Select an album, playlist, or song to start listening.")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onChange(of: stage) { _, _ in lyricsHidden = false; panel.wrappedValue = nil }
        .safeAreaInset(edge: .bottom, spacing: 0) { MobilePreviewBar() }
        .sheet(isPresented: showingQueue) {
            QueueAndSavedQueuesSheet(controller: controller,
                                     initialTab: panel.wrappedValue == .savedQueues ? .savedQueues : .upNext)
                .presentationDetents([.medium, .large])
                .presentationBackground(.regularMaterial)
                .mobileSheetTheme()
        }
        .sheet(isPresented: $showingEQSheet) {
            PerRouteEQSheet(controller: controller)
                .presentationDetents([.large])
                .presentationBackground(.regularMaterial)
                .mobileSheetTheme()
        }
        .sheet(isPresented: $showingSleepTimerSheet) {
            SleepTimerSheet(controller: controller)
                .presentationDetents([.medium, .large])
                .mobileSheetTheme()
        }
    }

    @ViewBuilder
    private func playerBody(_ track: Track, size: CGSize) -> some View {
        let sideBySide = size.width >= 540 && size.width > size.height && !typeSize.isAccessibilitySize
        if sideBySide {
            HStack(spacing: 22) {
                Group {
                    if showingLyrics {
                        liveLyrics
                    } else {
                        artworkSection(for: track, maxEdge: min(size.height - 16, size.width * 0.4))
                    }
                }
                .frame(width: size.width * 0.4)
                ScrollView {
                    VStack(spacing: 8) {
                        trackMetadataAndLoveRow(for: track)
                        if stage != .technicalConsole {
                            formatTelemetryBadge
                        }
                        controls(track, compact: true)
                    }
                    .padding(.vertical, 6)
                    .frame(minHeight: size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .padding(.horizontal, 20)
        } else if typeSize.isAccessibilitySize || size.height < 380 {
            if showingLyrics {
                // Keep LyricsView as the sole vertical ScrollView at Accessibility Dynamic Type sizes.
                VStack(spacing: 8) {
                    compactHeaderForLyrics(track: track)
                        .padding(.horizontal, 16)
                    liveLyrics
                    controls(track, compact: true)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                }
            } else {
                ScrollView {
                    VStack(spacing: 16) {
                        trackMetadataAndLoveRow(for: track)
                        controls(track, compact: false)
                        artworkSection(for: track, maxEdge: 200)
                        if stage != .technicalConsole {
                            formatTelemetryBadge
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
        } else {
            // Reserve intrinsic space for transport, then fit the artwork to what is left.
            VStack(spacing: 8) {
                if showingLyrics {
                    compactHeaderForLyrics(track: track)
                        .padding(.horizontal, 20)
                    if stage != .technicalConsole {
                        formatTelemetryBadge
                    }
                    liveLyrics
                } else {
                    GeometryReader { remaining in
                        let isFullBleed = (visualStyle == .fullBleedArtwork)
                        ScrollView {
                            VStack(spacing: 14) {
                                artworkSection(
                                    for: track,
                                    maxEdge: isFullBleed
                                        ? min(remaining.size.width, max(120, remaining.size.height - 136))
                                        : max(96, remaining.size.height - 152)
                                )
                                trackMetadataAndLoveRow(for: track)
                                    .padding(.horizontal, isFullBleed ? 22 : 0)
                                if stage != .technicalConsole {
                                    formatTelemetryBadge
                                        .padding(.horizontal, isFullBleed ? 22 : 0)
                                }
                            }
                            .padding(.vertical, isFullBleed ? 4 : 8)
                            .frame(minHeight: remaining.size.height)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                    .padding(.horizontal, visualStyle == .fullBleedArtwork ? 0 : 22)
                }
                controls(track, compact: size.height < 620)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
            }
        }
    }

    private var liveLyrics: some View {
        NowPlayingLiveLyricsView(
            clock: controller.clock, lyrics: controller.currentLyrics,
            syncedLines: controller.parsedSyncedLyrics, onSeek: { controller.seek(to: $0) }
        )
        .id(currentTrackIdentity)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func controls(_ track: Track, compact: Bool) -> some View {
        VStack(spacing: compact ? 6 : 14) {
            NowPlayingScrubberView(
                clock: controller.clock, fallbackDuration: track.effectiveDurationSeconds,
                onSeek: { controller.seek(to: $0) }
            )
            .id("\(controller.currentQueueIndex)-\(track.id.uuidString)")
            transportControls
            utilityActionBar
        }
        .frame(maxWidth: 430)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Subtle Album-Art Background Wash (Zero Glows / Zero Gradients)

    private var subtleBackgroundWash: some View {
        ZStack {
            palette.canvasBackground
            palette.studio.transportBackground.color
        }
    }

    // MARK: - Top Bar & Error Banner

    private var topBar: some View {
        HStack {
            Button {
                if let onDismiss {
                    onDismiss()
                } else {
                    environmentDismiss()
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Now Playing")

            Spacer()

            if let track = controller.currentTrack, !track.album.isEmpty {
                Text(track.album)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text("Now Playing")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let track = controller.currentTrack, let library {
                NowPlayingSongMenu(track: track, store: library)
            } else if let track = controller.currentTrack, let onEditTags {
                Menu {
                    Button {
                        onEditTags(track)
                    } label: {
                        Label("Edit Tags", systemImage: "tag")
                    }
                    Button {
                        Task { await controller.toggleLoveCurrentTrack() }
                    } label: {
                        Label(
                            controller.isCurrentTrackLoved ? "Remove from Loved" : "Love Song",
                            systemImage: controller.isCurrentTrackLoved ? "heart.slash" : "heart"
                        )
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More song actions")
            } else {
                Color.clear
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    private func errorBanner(_ message: String) -> some View {
        let canSkip = controller.currentQueueIndex + 1 < controller.queue.count
            || (controller.repeatMode == .all && controller.queue.count > 1)
        return HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(palette.cautionColor)
                .accessibilityHidden(true)
            Text(message)
                .font(.caption)
                .foregroundStyle(palette.primaryInk)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if canSkip {
                Button("Skip") {
                    Task {
                        await controller.nextTrack()
                    }
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            Button {
                controller.clearPlaybackError()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.secondaryInk)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss error")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.surfaceBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Artwork Presentation (Respects NowPlayingStyle)

    @ViewBuilder
    private func artworkSection(for track: Track, maxEdge: CGFloat) -> some View {
        let edge = max(56, maxEdge)
        if stage == .linerNotes {
            MobileLinerNotes(track: track)
        } else {
        switch visualStyle {
        case .standard:
            artworkSquare(cornerRadius: palette.radius, maxDimension: min(edge, 320))
        case .fullBleedArtwork:
            artworkSquare(cornerRadius: 0, maxDimension: edge, showsBorder: false)
        case .technicalConsole:
            VStack {
            HStack(alignment: .center, spacing: 16) {
                artworkSquare(cornerRadius: 10, maxDimension: min(edge, 108))
                VStack(alignment: .leading, spacing: 6) {
                    Text(controller.telemetry.codecName.isEmpty ? track.format.displayName : controller.telemetry.codecName)
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .foregroundStyle(palette.primaryInk)
                    if controller.telemetry.bitDepth > 0 && controller.telemetry.sampleRateHz > 0 {
                        Text("\(controller.telemetry.bitDepth)-bit / \(MobileDesignTokens.formatSampleRate(hz: controller.telemetry.sampleRateHz))")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }
                    Text(controller.telemetry.outputRouteName)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                    if let rg = controller.telemetry.replayGainDB {
                        Text(String(format: "Loudness %+.1f dB", rg))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .background(palette.surfaceBackground)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            if studio.value.meters { MobileSpectrum(levels: true) }
            MobilePlayerBadges(track: track, telemetry: controller.telemetry, technical: true)
            }
        case .vinylDisc:
            let diameter = min(edge, 280)
            ZStack {
                Circle()
                    .fill(Color(.secondarySystemFill))
                    .frame(width: diameter, height: diameter)
                ForEach(1..<7) { i in
                    Circle().stroke(palette.separator, lineWidth: 0.7).frame(width: diameter * (0.56 + CGFloat(i) * 0.06))
                }
                artworkCircle(diameter: diameter * 0.52)
                Circle()
                    .fill(palette.canvasBackground)
                    .frame(width: diameter * 0.09, height: diameter * 0.09)
            }
            .accessibilityHidden(true)
        }
    }

    }

    private func artworkSquare(
        cornerRadius: CGFloat,
        maxDimension: CGFloat,
        showsBorder: Bool = true
    ) -> some View {
        Group {
            if let image = controller.currentArtworkImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color(.secondarySystemFill)
                    Image(systemName: "music.note")
                        .font(.system(size: 48))
                        .foregroundStyle(palette.secondaryInk)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: maxDimension, maxHeight: maxDimension)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            if showsBorder {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(palette.separator.opacity(0.35), lineWidth: 0.5)
            }
        }
        .accessibilityHidden(true)
    }

    private func artworkCircle(diameter: CGFloat) -> some View {
        Group {
            if let image = controller.currentArtworkImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color(.secondarySystemFill)
                    Image(systemName: "music.note")
                        .font(.system(size: 44))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
    }

    private func compactHeaderForLyrics(track: Track) -> some View {
        let tpl = studio.value.metadataTemplate
        let resolved = tpl.resolve(for: track)
        let line2IntentionallyEmpty = (tpl.preset == .custom && tpl.line2Tokens.isEmpty)
        return HStack(spacing: 12) {
            artworkSquare(cornerRadius: 8, maxDimension: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(resolved.line1.isEmpty ? track.displayTitle : resolved.line1)
                    .font(palette.headingFont(.headline, baseSize: 17))
                    .lineLimit(1)
                if !line2IntentionallyEmpty {
                    Text(resolved.line2.isEmpty ? (track.artistDisplay.isEmpty ? "Unknown Artist" : track.artistDisplay) : resolved.line2)
                        .font(palette.bodyFont(.subheadline, baseSize: 15))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if studio.value.badges.love { loveButton }
        }
    }

    // MARK: - Track Metadata, Love Button & Real Format Telemetry Badge

    private func trackMetadataAndLoveRow(for track: Track) -> some View {
        let tpl = studio.value.metadataTemplate
        let resolved = tpl.resolve(for: track)
        let line2IntentionallyEmpty = (tpl.preset == .custom && tpl.line2Tokens.isEmpty)
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(resolved.line1.isEmpty ? track.displayTitle : resolved.line1)
                    .font(palette.headingFont(.title3, baseSize: 20))
                    .foregroundStyle(.primary)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)

                if !line2IntentionallyEmpty {
                    Text(resolved.line2.isEmpty ? (track.artistDisplay.isEmpty ? "Unknown Artist" : track.artistDisplay) : resolved.line2)
                        .font(palette.bodyFont(.body, baseSize: 17))
                        .foregroundStyle(.secondary)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if studio.value.badges.love { loveButton }
        }
    }

    private var loveButton: some View {
        Button {
            MobileHaptics.loveToggled(isLoved: !controller.isCurrentTrackLoved, reduceMotion: reduceMotion)
            Task {
                await controller.toggleLoveCurrentTrack()
            }
        } label: {
            Image(systemName: controller.isCurrentTrackLoved ? "heart.fill" : "heart")
                .font(.title3)
                .foregroundStyle(controller.isCurrentTrackLoved ? palette.accentColor : palette.secondaryInk)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(controller.isCurrentTrackLoved ? "Remove from Loved" : "Love Song")
        .accessibilityAddTraits(controller.isCurrentTrackLoved ? [.isSelected] : [])
    }

    @ViewBuilder private var formatTelemetryBadge: some View {
        if let track = controller.currentTrack { MobilePlayerBadges(track: track, telemetry: controller.telemetry) }
    }

    // MARK: - Transport Controls (Shuffle, Previous, Play/Pause, Next, Repeat)

    private var transportControls: some View {
        HStack(spacing: 0) {
            Button {
                controller.toggleShuffle()
            } label: {
                Image(systemName: "shuffle")
                    .font(.body)
                    .foregroundStyle(controller.isShuffleEnabled ? palette.accentColor : Color.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(controller.isShuffleEnabled ? palette.accentColor.opacity(0.13) : .clear, in: Circle())
            .accessibilityLabel(controller.isShuffleEnabled ? "Shuffle on" : "Shuffle off")
            .accessibilityAddTraits(controller.isShuffleEnabled ? [.isSelected] : [])

            Spacer(minLength: 0)

            Button {
                Task {
                    await controller.previousTrack()
                }
            } label: {
                Image(systemName: "backward.fill")
                    .font(.title2)
                    .foregroundStyle(.primary)
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Previous song")

            Spacer(minLength: 0)

            Button {
                controller.togglePlayPause()
            } label: {
                Image(systemName: controller.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(.primary)
                    .frame(width: 64, height: 64)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(controller.isPlaying ? "Pause" : "Play")

            Spacer(minLength: 0)

            Button {
                Task {
                    await controller.nextTrack()
                }
            } label: {
                Image(systemName: "forward.fill")
                    .font(.title2)
                    .foregroundStyle(.primary)
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(controller.currentQueueIndex + 1 >= controller.queue.count && controller.repeatMode != .all)
            .accessibilityLabel("Next song")

            Spacer(minLength: 0)

            Button {
                controller.cycleRepeatMode()
            } label: {
                Image(systemName: repeatSymbolName)
                    .font(.body)
                    .foregroundStyle(controller.repeatMode == .off ? Color.secondary : palette.accentColor)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(controller.repeatMode == .off ? .clear : palette.accentColor.opacity(0.13), in: Circle())
            .accessibilityLabel(repeatAccessibilityLabel)
            .accessibilityAddTraits(controller.repeatMode == .off ? [] : [.isSelected])
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Bottom Utility Bar (Lyrics, AirPlay, EQ, Sleep Timer, Queue — each once)

    private var utilityActionBar: some View {
        HStack(spacing: 0) {
            Button {
                if reduceMotion {
                    toggleLyrics()
                } else {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        toggleLyrics()
                    }
                }
            } label: {
                Image(systemName: showingLyrics ? "quote.bubble.fill" : "quote.bubble")
                    .font(.body)
                    .foregroundStyle(showingLyrics ? palette.accentColor : Color.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showingLyrics ? "Hide lyrics" : "Show lyrics")
            .accessibilityAddTraits(showingLyrics ? [.isSelected] : [])

            Spacer(minLength: 0)

            AirPlayRoutePickerRepresentable(
                tintColor: .secondaryLabel,
                activeTintColor: UIColor(palette.accentColor)
            )
            .frame(width: 44, height: 44)

            Spacer(minLength: 0)

            Button {
                showingEQSheet = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.body)
                    .foregroundStyle(isActiveRouteDSPActive ? palette.accentColor : palette.secondaryInk)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Equalizer")
            .accessibilityValue(activeRouteDSPAccessibilityValue)

            Spacer(minLength: 0)

            NowPlayingSleepTimerButton(
                clock: controller.clock,
                sleepTimerEndOfSong: controller.sleepTimerEndOfSong,
                isAccessibilitySize: typeSize.isAccessibilitySize,
                accentColor: palette.accentColor,
                secondaryColor: palette.secondaryInk
            ) {
                showingSleepTimerSheet = true
            }

            Spacer(minLength: 0)

            Button {
                panel.wrappedValue = .upNext
            } label: {
                Image(systemName: "list.bullet.rectangle")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Queue and saved queues")
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Formatting Helpers

    private var repeatSymbolName: String {
        switch controller.repeatMode {
        case .off, .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    private var repeatAccessibilityLabel: String {
        switch controller.repeatMode {
        case .off: return "Repeat off"
        case .all: return "Repeat queue"
        case .one: return "Repeat current song"
        }
    }
}

/// Sleep timer button isolated onto `MobilePlaybackClock` so 1-second countdown ticks
/// never invalidate `NowPlayingView` or the root shell.
private struct NowPlayingSleepTimerButton: View {
    @ObservedObject var clock: MobilePlaybackClock
    let sleepTimerEndOfSong: Bool
    let isAccessibilitySize: Bool
    let accentColor: Color
    let secondaryColor: Color
    let onTap: () -> Void

    private var hasActiveTimer: Bool {
        sleepTimerEndOfSong || clock.sleepTimerRemainingSeconds != nil
    }

    private var accessibilityLabelText: String {
        if sleepTimerEndOfSong {
            return "Sleep timer set to end of this song"
        }
        if let rem = clock.sleepTimerRemainingSeconds {
            return "Sleep timer, \(SleepTimerSheet.spokenCountdown(rem)) remaining"
        }
        return "Sleep timer"
    }

    var body: some View {
        Button(action: onTap) {
            Group {
                if let rem = clock.sleepTimerRemainingSeconds, !isAccessibilitySize {
                    Text(SleepTimerSheet.formatCountdown(rem))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(accentColor)
                        .frame(minWidth: 44, minHeight: 44)
                } else if sleepTimerEndOfSong && !isAccessibilitySize {
                    Text("End")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(accentColor)
                        .frame(minWidth: 44, minHeight: 44)
                } else {
                    Image(systemName: hasActiveTimer ? "moon.zzz.fill" : "moon.zzz")
                        .font(.body)
                        .foregroundStyle(hasActiveTimer ? accentColor : secondaryColor)
                        .frame(width: 44, height: 44)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabelText)
    }
}

/// Scrubber isolated onto `MobilePlaybackClock` so 10 Hz playback updates never re-render parent chrome.
private struct NowPlayingScrubberView: View {
    @ObservedObject var clock: MobilePlaybackClock
    let fallbackDuration: Double
    let onSeek: (Double) -> Void

    @State private var isScrubbing = false
    @State private var scrubTime: Double = 0.0

    private var effectiveDuration: Double {
        max(clock.duration, fallbackDuration)
    }

    private var displayedTime: Double {
        min(max(0.0, isScrubbing ? scrubTime : clock.currentTime), max(0.0, effectiveDuration))
    }

    var body: some View {
        VStack(spacing: 4) {
            StudioTimeline(
                value: Binding(
                    get: { displayedTime },
                    set: { scrubTime = $0 }
                ),
                in: 0...max(1.0, effectiveDuration),
                onEditingChanged: { editing in
                    isScrubbing = editing
                    if !editing {
                        onSeek(scrubTime)
                    } else {
                        scrubTime = clock.currentTime
                    }
                }
            )
            .disabled(effectiveDuration <= 0)
            .accessibilityLabel("Playback position")
            .accessibilityAdjustableAction { direction in
                onSeek(min(effectiveDuration, max(0, displayedTime + (direction == .increment ? 15 : -15))))
            }
            .accessibilityValue("\(formatTime(displayedTime)) of \(formatTime(effectiveDuration))")

            HStack {
                Text(formatTime(displayedTime))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Elapsed \(formatSpokenTime(displayedTime))")
                Spacer()
                Text("-\(formatTime(max(0.0, effectiveDuration - displayedTime)))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Remaining \(formatSpokenTime(max(0.0, effectiveDuration - displayedTime)))")
            }
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func formatSpokenTime(_ seconds: Double) -> String {
        SleepTimerSheet.spokenCountdown(seconds)
    }
}

private struct NowPlayingLiveLyricsView: View {
    @ObservedObject var clock: MobilePlaybackClock
    let lyrics: LyricsData
    let syncedLines: [SyncedLyricLine]
    let onSeek: (Double) -> Void

    var body: some View {
        LyricsView(
            lyrics: lyrics,
            syncedLines: syncedLines,
            currentTime: clock.currentTime,
            onSeek: onSeek
        )
    }
}
