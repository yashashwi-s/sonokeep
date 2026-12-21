import AppIntents
import SwiftUI
import WidgetKit
#if canImport(ActivityKit)
import ActivityKit

@available(iOS 16.2, *)
struct SonoKeepPlaybackLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SonoKeepPlaybackAttributes.self) { context in
            lockScreenBanner(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.86))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let accent = WidgetNowPlayingSnapshot.resolveAccentColor(rawValue: context.state.accentRawValue)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    artwork(context.state, size: 34, accent: accent)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if !context.state.hideTrackTitleOnLockScreen, !context.state.formatBadge.isEmpty {
                        Text(context.state.formatBadge)
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .padding(.trailing, 4)
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(context.state.displayTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(context.state.displayArtist)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        sessionSideLine(context.state, opacity: 0.75)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    playbackControls(context.state, accent: accent)
                        .padding(.horizontal, 8)
                }
            } compactLeading: {
                Image(systemName: context.state.isPlaying ? "waveform" : "music.note")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
            } compactTrailing: {
                Image(systemName: context.state.isPlaying ? "play.fill" : "pause.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
            } minimal: {
                Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(accent)
            }
        }
    }

    @ViewBuilder
    private func lockScreenBanner(state: SonoKeepPlaybackAttributes.ContentState) -> some View {
        let accent = WidgetNowPlayingSnapshot.resolveAccentColor(rawValue: state.accentRawValue)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                artwork(state, size: 44, accent: accent)

                VStack(alignment: .leading, spacing: 2) {
                    Text(state.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(state.displaySubtitle)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                    sessionSideLine(state, opacity: 0.68)
                }

                Spacer(minLength: 6)

                if !state.hideTrackTitleOnLockScreen, !state.formatBadge.isEmpty {
                    Text(state.formatBadge)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white.opacity(0.82))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                        .lineLimit(1)
                }
            }

            playbackControls(state, accent: accent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .widgetURL(URL(string: "sonokeep://now-playing"))
    }

    @ViewBuilder
    private func sessionSideLine(
        _ state: SonoKeepPlaybackAttributes.ContentState,
        opacity: Double
    ) -> some View {
        if let sideLabel = state.displaySessionSideLabel {
            if state.isPlaying, let endDate = state.sideEndDate, endDate > Date() {
                HStack(spacing: 3) {
                    Text("\(sideLabel) ·")
                        .lineLimit(1)
                    Text(timerInterval: Date()...endDate, countsDown: true)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Text("left")
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white.opacity(opacity))
            } else if let sessionLine = state.formattedSessionLine {
                Text(sessionLine)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(opacity))
                    .lineLimit(1)
            }
        }
    }

    private func artwork(_ state: SonoKeepPlaybackAttributes.ContentState, size: CGFloat, accent: Color) -> some View {
        Group {
            if !state.hideTrackTitleOnLockScreen,
               let image = WidgetArtworkLoader.loadThumbnail(from: state.artworkFilePath, maxPixelSize: 96) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "waveform")
                    .font(.headline)
                    .foregroundStyle(accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(accent.opacity(0.18))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
    }

    private func playbackControls(_ state: SonoKeepPlaybackAttributes.ContentState, accent: Color) -> some View {
        VStack(spacing: 4) {
            Group {
                if let interval = state.liveTimerInterval {
                    ProgressView(timerInterval: interval, countsDown: false) {
                        EmptyView()
                    } currentValueLabel: {
                        EmptyView()
                    }
                } else {
                    ProgressView(value: state.progress)
                }
            }
            .progressViewStyle(.linear)
            .tint(accent)
            .accessibilityLabel("Track progress")

            HStack(spacing: 8) {
                Button(intent: PreviousTrackWidgetIntent()) { controlIcon("backward.fill") }
                    .accessibilityLabel("Previous Song")
                Button(intent: TogglePlaybackWidgetIntent()) {
                    controlIcon(state.isPlaying ? "pause.fill" : "play.fill")
                        .background(.white.opacity(0.16), in: Capsule())
                }
                .accessibilityLabel(state.isPlaying ? "Pause" : "Play")
                Button(intent: NextTrackWidgetIntent()) { controlIcon("forward.fill") }
                    .accessibilityLabel("Next Song")
                Button(intent: LoveCurrentTrackWidgetIntent()) {
                    controlIcon(state.isLoved ? "heart.fill" : "heart")
                        .foregroundStyle(state.isLoved ? Color.pink : .white)
                }
                .accessibilityLabel(state.isLoved ? "Remove from Loved" : "Love Song")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
        }
    }

    private func controlIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold))
            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
    }
}
#endif
