import SwiftUI
import SonoKeepCore

/// Compact native iOS 17.0+ / iPadOS 17.0+ Mini Player bar shown above the tab bar or bottom accessory.
/// Uses native system materials only with zero decorative glows or custom glass.
public struct MiniPlayerBar: View {
    @ObservedObject public var controller: MobilePlaybackController
    public var onOpenNowPlaying: () -> Void
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.mobileStudio) private var studio

    public init(
        controller: MobilePlaybackController,
        onOpenNowPlaying: @escaping () -> Void
    ) {
        self.controller = controller
        self.onOpenNowPlaying = onOpenNowPlaying
    }

    public var body: some View {
        if let track = controller.currentTrack {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    artworkThumbnail

                    VStack(alignment: .leading, spacing: 2) {
                        let tpl = studio.value.metadataTemplate
                        let resolved = tpl.resolve(for: track)
                        let line2IntentionallyEmpty = (tpl.preset == .custom && tpl.line2Tokens.isEmpty)
                        Text(resolved.line1.isEmpty ? track.displayTitle : resolved.line1)
                            .font(palette.headingFont(.subheadline, baseSize: 15))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if !line2IntentionallyEmpty {
                            Text(resolved.line2.isEmpty ? subtitleText(for: track) : resolved.line2)
                                .font(palette.captionFont(.caption, baseSize: 12))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 4) {
                        Button {
                            controller.togglePlayPause()
                        } label: {
                            Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                                .font(.title3)
                                .frame(width: 44, height: 44)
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
                                .font(.body)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(controller.currentQueueIndex + 1 >= controller.queue.count && controller.repeatMode != .all)
                        .accessibilityLabel("Next song")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                .onTapGesture {
                    onOpenNowPlaying()
                }

                MiniPlayerClockProgressBar(clock: controller.clock, accentColor: palette.accentColor)
            }
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(palette.separator.opacity(0.35), lineWidth: 0.5)
            )
            .accessibilityElement(children: .contain)
            .accessibilityLabel(
                "Now Playing: \(track.displayTitle) by \(track.artistDisplay.isEmpty ? "Unknown Artist" : track.artistDisplay), \(controller.isPlaying ? "Playing" : "Paused")"
            )
        }
    }

    private var artworkThumbnail: some View {
        Group {
            if let image = controller.currentArtworkImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color(.secondarySystemFill)
                    Image(systemName: "music.note")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 42, height: 42)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityHidden(true)
    }

    private func subtitleText(for track: Track) -> String {
        let artist = track.artistDisplay.isEmpty ? "Unknown Artist" : track.artistDisplay
        let badge = controller.telemetry.codecName
        if !badge.isEmpty {
            return "\(artist) · \(badge)"
        }
        return artist
    }
}

private struct MiniPlayerClockProgressBar: View {
    @ObservedObject var clock: MobilePlaybackClock
    let accentColor: Color

    private var progressFraction: Double {
        guard clock.duration > 0 else { return 0 }
        return max(0.0, min(1.0, clock.currentTime / clock.duration))
    }

    var body: some View {
        ProgressView(value: progressFraction)
            .progressViewStyle(.linear)
            .tint(accentColor)
            .scaleEffect(x: 1, y: 0.5, anchor: .bottom)
            .accessibilityHidden(true)
    }
}
