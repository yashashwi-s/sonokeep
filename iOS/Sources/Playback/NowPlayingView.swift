import SwiftUI
import UIKit
import SonoKeepCore

/// Native iOS 26/27 Now Playing view supporting subtle album-art color wash,
/// optional Supporter `NowPlayingStyle`, real format & route telemetry, inline synced/unsynced
/// Lyrics, AirPlay picker, Per-Route EQ, Sleep Timer, Queue & Saved Queues, and clear error banner.
public struct NowPlayingView: View {
    @ObservedObject public var controller: MobilePlaybackController
    public var style: NowPlayingStyle
    public var onDismiss: (() -> Void)?

    @Environment(\.dismiss) private var environmentDismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    @State private var showingLyrics = false
    @State private var showingQueueSheet = false
    @State private var showingEQSheet = false
    @State private var showingSleepTimerSheet = false

    @State private var isScrubbing = false
    @State private var scrubTime: Double = 0.0

    public init(
        controller: MobilePlaybackController,
        style: NowPlayingStyle = .standard,
        onDismiss: (() -> Void)? = nil
    ) {
        self.controller = controller
        self.style = style
        self.onDismiss = onDismiss
    }

    private var displayedTime: Double {
        isScrubbing ? scrubTime : controller.currentTime
    }

    private var effectiveDuration: Double {
        max(controller.duration, controller.currentTrack?.effectiveDurationSeconds ?? 0.0)
    }

    private var hasActiveSleepTimer: Bool {
        controller.sleepTimerEndOfSong || controller.sleepTimerRemainingSeconds != nil
    }

    private var isActiveRouteEQEnabled: Bool {
        controller.perRouteEQ.settings(for: controller.telemetry.outputRouteKind).isEnabled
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
                    if showingLyrics {
                        compactHeaderForLyrics(track: track)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 8)

                        LyricsView(
                            lyrics: controller.currentLyrics,
                            syncedLines: controller.parsedSyncedLyrics,
                            currentTime: controller.currentTime,
                            onSeek: { seconds in
                                controller.seek(to: seconds)
                            }
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(spacing: 18) {
                                artworkSection(for: track)
                                trackMetadataAndLoveRow(for: track)
                                formatTelemetryBadge
                            }
                            .padding(.horizontal, 24)
                            .padding(.top, 8)
                            .padding(.bottom, 12)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }

                    VStack(spacing: 16) {
                        scrubberSection
                        transportControls
                        utilityActionBar
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
                    .padding(.bottom, 16)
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
        .sheet(isPresented: $showingQueueSheet) {
            QueueAndSavedQueuesSheet(controller: controller)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showingEQSheet) {
            PerRouteEQSheet(controller: controller)
                .presentationDetents([.large])
        }
        .sheet(isPresented: $showingSleepTimerSheet) {
            SleepTimerSheet(controller: controller)
                .presentationDetents([.medium, .large])
        }
    }

    // MARK: - Subtle Album-Art Background Wash (Zero Glows / Zero Gradients)

    private var subtleBackgroundWash: some View {
        ZStack {
            Color(.systemBackground)
            if let tint = controller.currentArtworkTintColor {
                tint.opacity(colorScheme == .dark ? 0.14 : 0.08)
            }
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

            Button {
                showingQueueSheet = true
            } label: {
                Image(systemName: "list.bullet")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open queue and saved queues")
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                controller.clearPlaybackError()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss error")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: - Artwork Presentation (Respects NowPlayingStyle)

    @ViewBuilder
    private func artworkSection(for track: Track) -> some View {
        switch style {
        case .standard:
            artworkSquare(cornerRadius: 14, maxDimension: 320)
        case .fullBleedArtwork:
            artworkSquare(cornerRadius: 18, maxDimension: 360)
        case .technicalConsole:
            HStack(alignment: .center, spacing: 16) {
                artworkSquare(cornerRadius: 10, maxDimension: 120)
                VStack(alignment: .leading, spacing: 6) {
                    Text(controller.telemetry.codecName.isEmpty ? track.format.displayName : controller.telemetry.codecName)
                        .font(.title3.weight(.semibold).monospacedDigit())
                    if controller.telemetry.bitDepth > 0 && controller.telemetry.sampleRateHz > 0 {
                        Text("\(controller.telemetry.bitDepth)-bit / \(formattedSampleRate(controller.telemetry.sampleRateHz))")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(controller.telemetry.outputRouteName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let rg = controller.telemetry.replayGainDB {
                        Text(String(format: "ReplayGain %+.1f dB", rg))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        case .vinylDisc:
            ZStack {
                Circle()
                    .fill(Color(.secondarySystemFill))
                    .frame(width: 280, height: 280)
                artworkCircle(diameter: 256)
                Circle()
                    .fill(Color(.systemBackground))
                    .frame(width: 24, height: 24)
            }
            .accessibilityHidden(true)
        }
    }

    private func artworkSquare(cornerRadius: CGFloat, maxDimension: CGFloat) -> some View {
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
                        .foregroundStyle(.secondary)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: maxDimension, maxHeight: maxDimension)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.25), lineWidth: 0.5)
        )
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
        HStack(spacing: 12) {
            artworkSquare(cornerRadius: 8, maxDimension: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.displayTitle)
                    .font(.headline)
                    .lineLimit(1)
                Text(track.artistDisplay.isEmpty ? "Unknown Artist" : track.artistDisplay)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            loveButton
        }
    }

    // MARK: - Track Metadata, Love Button & Real Format Telemetry Badge

    private func trackMetadataAndLoveRow(for track: Track) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(track.displayTitle)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                Text(track.artistDisplay.isEmpty ? "Unknown Artist" : track.artistDisplay)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            loveButton
        }
    }

    private var loveButton: some View {
        Button {
            Task {
                await controller.toggleLoveCurrentTrack()
            }
        } label: {
            Image(systemName: controller.isCurrentTrackLoved ? "heart.fill" : "heart")
                .font(.title3)
                .foregroundStyle(controller.isCurrentTrackLoved ? Color.accentColor : Color.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(controller.isCurrentTrackLoved ? "Remove from Loved" : "Love track")
        .accessibilityAddTraits(controller.isCurrentTrackLoved ? [.isSelected] : [])
    }

    private var formatTelemetryBadge: some View {
        let badgeText = controller.telemetry.formattedBadge
        return Group {
            if !badgeText.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: controller.telemetry.outputRouteKind.systemImage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)

                    Text(badgeText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    if let rg = controller.telemetry.replayGainDB {
                        Text(String(format: "· %+.1f dB", rg))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(.secondarySystemBackground))
                .clipShape(Capsule())
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Audio format and output: \(badgeText)")
            }
        }
    }

    // MARK: - Timeline Scrubber & Transport Controls

    private var scrubberSection: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { displayedTime },
                    set: { newVal in
                        scrubTime = newVal
                    }
                ),
                in: 0...max(1.0, effectiveDuration),
                onEditingChanged: { editing in
                    isScrubbing = editing
                    if !editing {
                        controller.seek(to: scrubTime)
                    } else {
                        scrubTime = controller.currentTime
                    }
                }
            )
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(formatTime(displayedTime)) of \(formatTime(effectiveDuration))")

            HStack {
                Text(formatTime(displayedTime))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Text("-\(formatTime(max(0.0, effectiveDuration - displayedTime)))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var transportControls: some View {
        HStack(spacing: 28) {
            Button {
                controller.cycleRepeatMode()
            } label: {
                Image(systemName: repeatSymbolName)
                    .font(.body)
                    .foregroundStyle(controller.repeatMode == .off ? Color.secondary : Color.accentColor)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(repeatAccessibilityLabel)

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
            .accessibilityLabel("Previous track")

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
            .disabled(controller.queue.count <= 1 && controller.repeatMode == .off)
            .accessibilityLabel("Next track")

            Button {
                showingSleepTimerSheet = true
            } label: {
                Image(systemName: hasActiveSleepTimer ? "moon.fill" : "moon")
                    .font(.body)
                    .foregroundStyle(hasActiveSleepTimer ? Color.accentColor : Color.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(sleepTimerAccessibilityLabel)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Bottom Utility Bar (Lyrics, AirPlay, EQ, Sleep Timer, Queue)

    private var utilityActionBar: some View {
        HStack {
            Button {
                if reduceMotion {
                    showingLyrics.toggle()
                } else {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showingLyrics.toggle()
                    }
                }
            } label: {
                Image(systemName: showingLyrics ? "quote.bubble.fill" : "quote.bubble")
                    .font(.body)
                    .foregroundStyle(showingLyrics ? Color.accentColor : Color.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showingLyrics ? "Hide lyrics" : "Show lyrics")
            .accessibilityAddTraits(showingLyrics ? [.isSelected] : [])

            Spacer()

            AirPlayRoutePickerRepresentable(
                tintColor: .secondaryLabel,
                activeTintColor: .tintColor
            )
            .frame(width: 44, height: 44)

            Spacer()

            Button {
                showingEQSheet = true
            } label: {
                Image(systemName: "slider.vertical.3")
                    .font(.body)
                    .foregroundStyle(isActiveRouteEQEnabled ? Color.accentColor : Color.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Equalizer")
            .accessibilityValue(isActiveRouteEQEnabled ? "Enabled" : "Off")

            Spacer()

            Button {
                showingSleepTimerSheet = true
            } label: {
                if let rem = controller.sleepTimerRemainingSeconds {
                    Text(SleepTimerSheet.formatCountdown(rem))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                        .frame(minWidth: 44, minHeight: 44)
                } else if controller.sleepTimerEndOfSong {
                    Text("End")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(minWidth: 44, minHeight: 44)
                } else {
                    Image(systemName: "timer")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(sleepTimerAccessibilityLabel)

            Spacer()

            Button {
                showingQueueSheet = true
            } label: {
                Image(systemName: "list.bullet.rectangle.stack")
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

    private var sleepTimerAccessibilityLabel: String {
        if controller.sleepTimerEndOfSong {
            return "Sleep timer set to end of this song"
        }
        if let rem = controller.sleepTimerRemainingSeconds {
            return "Sleep timer, \(SleepTimerSheet.formatCountdown(rem)) remaining"
        }
        return "Sleep timer"
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }

    private func formattedSampleRate(_ hz: Int) -> String {
        let khz = Double(hz) / 1000.0
        if khz.truncatingRemainder(dividingBy: 1) == 0 {
            return String(format: "%.0f kHz", khz)
        }
        return String(format: "%.1f kHz", khz)
    }
}
