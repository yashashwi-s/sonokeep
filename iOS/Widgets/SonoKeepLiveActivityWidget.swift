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
                    Image(systemName: context.state.isPlaying ? "waveform" : "pause.circle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(accent)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if !context.state.formatBadge.isEmpty {
                        Text(context.state.formatBadge)
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .padding(.trailing, 4)
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(context.state.trackTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(context.state.artistName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        ProgressView(value: context.state.progress)
                            .tint(accent)
                        HStack(spacing: 28) {
                            Button(intent: PreviousTrackWidgetIntent()) {
                                Image(systemName: "backward.fill")
                                    .font(.system(size: 16, weight: .semibold))
                            }
                            .buttonStyle(.plain)

                            Button(intent: TogglePlaybackWidgetIntent()) {
                                Image(systemName: context.state.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundStyle(accent)
                            }
                            .buttonStyle(.plain)

                            Button(intent: NextTrackWidgetIntent()) {
                                Image(systemName: "forward.fill")
                                    .font(.system(size: 16, weight: .semibold))
                            }
                            .buttonStyle(.plain)
                        }
                        .foregroundStyle(.white)
                    }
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
                Image(systemName: state.isPlaying ? "waveform" : "music.note")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(accent.opacity(0.18)))

                VStack(alignment: .leading, spacing: 2) {
                    Text(state.trackTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(state.albumName.isEmpty ? state.artistName : "\(state.artistName) · \(state.albumName)")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                if !state.formatBadge.isEmpty {
                    Text(state.formatBadge)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white.opacity(0.82))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                        .lineLimit(1)
                }
            }

            HStack(spacing: 12) {
                ProgressView(value: state.progress)
                    .tint(accent)

                HStack(spacing: 14) {
                    Button(intent: PreviousTrackWidgetIntent()) {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .buttonStyle(.plain)

                    Button(intent: TogglePlaybackWidgetIntent()) {
                        Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)

                    Button(intent: NextTrackWidgetIntent()) {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                }
                .foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}
#endif
