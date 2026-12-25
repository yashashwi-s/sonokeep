import AppIntents
import SwiftUI
import WidgetKit
#if canImport(ActivityKit)
import ActivityKit
import SonoKeepCore

@available(iOS 16.2, *)
struct SonoKeepPlaybackLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SonoKeepPlaybackAttributes.self) { context in
            lockScreenBanner(state: context.state.shown(isStale: context.isStale))
                .activityBackgroundTint(Color.black.opacity(0.86))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state.shown(isStale: context.isStale)
            let accent = WidgetNowPlayingSnapshot.resolveAccentColor(rawValue: state.accentRawValue)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    artwork(state, size: 34, accent: accent)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 3) {
                        if let sleepPill = LiveActivitySleepTimerSnapshot.loadActive() {
                            sleepTimerPill(sleepPill)
                        }
                        if state.displaySessionSideLabel == nil, let format = state.displayFormatBadge {
                            Text(format)
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(state.displayTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(state.displayArtist)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        sessionSideLine(state, opacity: 0.75)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    playbackControls(state, accent: accent)
                        .padding(.horizontal, 8)
                }
            } compactLeading: {
                Image(systemName: state.isPlaying ? "waveform" : "music.note")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
            } compactTrailing: {
                Image(systemName: state.isPlaying ? "play.fill" : "pause.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
            } minimal: {
                Image(systemName: state.isPlaying ? "waveform" : "pause.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .widgetURL(URL(string: "sonokeep://now-playing"))
        }
    }

    @ViewBuilder
    private func lockScreenBanner(state: SonoKeepPlaybackAttributes.ContentState) -> some View {
        let accent = WidgetNowPlayingSnapshot.resolveAccentColor(rawValue: state.accentRawValue)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                artwork(state, size: 44, accent: accent)

                VStack(alignment: .leading, spacing: 2) {
                    Text(state.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(state.hideTrackTitleOnLockScreen ? state.displaySubtitle : state.displayArtist)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                    // Beside the title there is no room for it: "FLAC · 24-bit / 96 kHz · AirPods Pro" is as wide as the card.
                    if state.displaySessionSideLabel == nil, let format = state.displayFormatBadge {
                        Text(format)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                    }
                    sessionSideLine(state, opacity: 0.68)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let sleepPill = LiveActivitySleepTimerSnapshot.loadActive() {
                    sleepTimerPill(sleepPill)
                }
            }

            playbackControls(state, accent: accent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        // The banner is black in light mode too, so the accent has to be the one for dark.
        .environment(\.colorScheme, .dark)
        .widgetURL(URL(string: "sonokeep://now-playing"))
    }

    @ViewBuilder
    private func sessionSideLine(
        _ state: SonoKeepPlaybackAttributes.ContentState,
        opacity: Double
    ) -> some View {
        if let sideLabel = state.displaySessionSideLabel {
            let now = Date()
            if state.isPlaying, let endDate = state.sideEndDate, endDate > now {
                // One sentence, because the words around the time stand in another order in other languages.
                Text("\(sideLabel) · \(Text(timerInterval: now...endDate, countsDown: true)) left")
                .lineLimit(1)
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

    @ViewBuilder
    private func sleepTimerPill(_ snapshot: LiveActivitySleepTimerSnapshot) -> some View {
        let now = Date()
        HStack(spacing: 3) {
            Image(systemName: "moon.zzz.fill")
                .font(.system(size: 9, weight: .semibold))
            if let targetDate = snapshot.targetDate, targetDate > now {
                Text(timerInterval: now...targetDate, countsDown: true)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            } else if let songs = snapshot.remainingSongs, songs > 0 {
                Text(countText(songs, "song"))
                    .monospacedDigit()
                    .lineLimit(1)
            } else {
                Text(snapshot.shortLabel)
                    .lineLimit(1)
            }
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(.white.opacity(0.14), in: Capsule())
    }

    private func controlIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold))
            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
    }
}

private struct LiveActivitySleepTimerSnapshot: Codable {
    static let defaultsKey = "audio.sonokeep.mobile.sleepTimerLiveSnapshot.v1"

    let modeRawValue: String
    let targetDate: Date?
    let remainingSongs: Int?
    let updatedAt: Date

    var shortLabel: String {
        switch modeRawValue {
        case "endOfSong": return String(localized: "End of this song")
        case "endOfAlbum": return String(localized: "End of this album")
        case "endOfQueue": return String(localized: "End of Queue")
        default: return String(localized: "Sleep")
        }
    }

    static func loadActive() -> LiveActivitySleepTimerSnapshot? {
        guard let defaults = UserDefaults(suiteName: MobileAppGroup.identifier),
              let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(LiveActivitySleepTimerSnapshot.self, from: data) else {
            return nil
        }
        if let target = decoded.targetDate, target <= Date() {
            return nil
        }
        if decoded.modeRawValue == "off" && decoded.remainingSongs == nil {
            return nil
        }
        return decoded
    }
}
#endif
