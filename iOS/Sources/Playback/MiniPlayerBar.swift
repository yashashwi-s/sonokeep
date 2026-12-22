import SwiftUI
import SonoKeepCore

/// Compact native iOS 17.0+ / iPadOS 17.0+ Mini Player bar shown above the tab bar or bottom accessory.
/// Uses native system materials only with zero decorative glows or custom glass.
public struct MiniPlayerBar: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject public var controller: MobilePlaybackController
    public var onOpenNowPlaying: () -> Void
    @Environment(\.mobileThemePalette) private var palette

    public init(
        controller: MobilePlaybackController,
        onOpenNowPlaying: @escaping () -> Void
    ) {
        self.controller = controller
        self.onOpenNowPlaying = onOpenNowPlaying
    }

    public var body: some View {
        if let track = controller.currentTrack, !controller.isMiniPlayerDismissed {
            let canSkipForward = controller.currentQueueIndex + 1 < controller.queue.count || controller.repeatMode == .all
            VStack(spacing: 0) {
                PhoneMiniPlayerRow(
                    track: track, isPlaying: controller.isPlaying,
                    canSkipForward: canSkipForward,
                    inline: false, artwork: artworkThumbnail,
                    onExpand: onOpenNowPlaying,
                    onPlayPause: { controller.togglePlayPause() },
                    onNext: { Task { await controller.nextTrack() } },
                    onPrevious: { Task { await controller.previousTrack() } },
                    onSwipeDownDismiss: { controller.dismissMiniPlayer() }
                )
                .padding(.vertical, 6)
            }
            .background(.regularMaterial)
            .overlay(alignment: .bottom) {
                MiniPlayerClockProgressBar(clock: controller.clock, accentColor: palette.accentColor)
                    .padding(.horizontal, 14)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(palette.separator.opacity(0.35), lineWidth: palette.hairlineWidth(displayScale: displayScale))
            )
            .contextMenu {
                Button {
                    controller.togglePlayPause()
                } label: {
                    Label(controller.isPlaying ? "Pause" : "Play", systemImage: controller.isPlaying ? "pause.fill" : "play.fill")
                }
                Button {
                    Task { await controller.nextTrack() }
                } label: {
                    Label("Next Song", systemImage: "forward.fill")
                }
                .disabled(!canSkipForward)
                Button {
                    controller.stopAfterCurrentTrack.toggle()
                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                } label: {
                    Label(
                        controller.stopAfterCurrentTrack ? "Cancel Stop After Current" : "Stop After Current",
                        systemImage: controller.stopAfterCurrentTrack ? "stop.circle.fill" : "stop.circle"
                    )
                }
                Button {
                    Task {
                        _ = await controller.addBookmark()
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    }
                } label: {
                    Label("Bookmark", systemImage: "bookmark")
                }
                Divider()
                Button(role: .destructive) {
                    controller.clearQueue()
                } label: {
                    Label("Clear Queue", systemImage: "trash")
                }
            }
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
    }
}

private struct MiniPlayerMetadata {
    let title: String
    let subtitle: String?
    let label: String

    init(track: Track?, template: StudioTransportMetadataTemplate) {
        guard let track else {
            title = "Not Playing"
            subtitle = nil
            label = title
            return
        }
        let trackTitle = MobileDesignTokens.trackDisplayTitle(for: track)
        let artist = MobileDesignTokens.artistDisplayName(for: track)
        let text = template.resolve(for: track)
        title = text.line1.isEmpty ? trackTitle : text.line1
        subtitle = template.preset == .custom && template.line2Tokens.isEmpty
            ? nil : (text.line2.isEmpty ? artist : text.line2)
        label = "Now Playing, \(trackTitle) by \(artist)"
    }
}

/// Shared by the standalone player, the docked bar and the system tab accessory.
struct PhoneMiniPlayerRow<Artwork: View>: View {
    let track: Track?
    let isPlaying: Bool
    let canSkipForward: Bool
    let inline: Bool
    let artwork: Artwork
    let onExpand: () -> Void
    let onPlayPause: () -> Void
    let onNext: () -> Void
    let onPrevious: () -> Void
    var onSwipeDownDismiss: (() -> Void)? = nil

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.mobileStudio) private var studio
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var swipeAxis: Axis? = nil

    var body: some View {
        let metadata = MiniPlayerMetadata(track: track, template: studio.value.metadataTemplate)
        let compact = inline || type.isAccessibilitySize
        let target = MobileDesignTokens.minTapTarget
        let edge: CGFloat = inline ? 28 : 40
        HStack(spacing: compact ? 6 : 10) {
            Button(action: onExpand) {
                HStack(spacing: 8) {
                    if !type.isAccessibilitySize {
                        artwork
                            .frame(width: edge, height: edge)
                            .mobileArtworkFrame(cornerRadius: MobileDesignTokens.artworkCompactRadius)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(metadata.title)
                            .font(palette.headingFont(.subheadline, baseSize: 15))
                            .foregroundStyle(palette.primaryInk)
                            .lineLimit(1)
                            .layoutPriority(1)
                        if !compact, let subtitle = metadata.subtitle {
                            Text(subtitle)
                                .font(palette.captionFont(.caption, baseSize: 12))
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minWidth: target, minHeight: target)
                .contentShape(Rectangle())
            }
            .mobilePointerHover(.highlight)
            .accessibilityLabel(metadata.label)
            .accessibilityValue(isPlaying ? "Playing" : "Paused")
            .accessibilityHint("Open Now Playing")
            .accessibilityActions {
                Button("Previous track", action: onPrevious)
                if canSkipForward { Button("Next track", action: onNext) }
            }

            Button(action: onPlayPause) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.body.weight(.semibold))
                    .frame(minWidth: target, minHeight: target)
                    .contentShape(Rectangle())
            }
            .fixedSize()
            .mobilePointerHover(.highlight)
            .accessibilityLabel(isPlaying ? "Pause" : "Play")

            if !compact {
                Button(action: onNext) {
                    Image(systemName: "forward.fill")
                        .frame(minWidth: target, minHeight: target)
                        .contentShape(Rectangle())
                }
                .fixedSize()
                .disabled(!canSkipForward)
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Next track")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, inline ? 6 : 12)
        .contentShape(Rectangle())
        // A drag wins only once it passes the lock distance. Ordinary button taps stay native.
        .highPriorityGesture(swipe, including: voiceOver ? .subviews : .all)
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 20)
            .updating($swipeAxis) { value, axis, _ in
                guard axis == nil else { return }
                let dx = abs(value.translation.width)
                let dy = abs(value.translation.height)
                if dx > dy * 1.25 {
                    axis = .horizontal
                } else if dy > dx * 1.25 {
                    axis = .vertical
                }
            }
            .onEnded { value in
                guard !voiceOver else { return }
                let delta = value.translation
                let dx = abs(delta.width)
                let dy = abs(delta.height)
                let axis = swipeAxis ?? (dx > dy ? .horizontal : .vertical)
                if axis == .horizontal, dx >= 44, dx > dy * 1.3 {
                    if delta.width < 0 {
                        guard canSkipForward else { return }
                        onNext()
                    } else {
                        onPrevious()
                    }
                } else if axis == .vertical, delta.height <= -44, dy > dx * 1.3 {
                    onExpand()
                } else if axis == .vertical, delta.height >= 44, dy > dx * 1.3, let onSwipeDownDismiss {
                    onSwipeDownDismiss()
                } else {
                    return
                }
                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            }
    }
}

private struct MiniPlayerClockProgressBar: View {
    @ObservedObject var clock: MobilePlaybackClock
    let accentColor: Color

    private var progressFraction: Double {
        guard clock.duration.isFinite, clock.duration > 0, clock.currentTime.isFinite else { return 0 }
        return max(0.0, min(1.0, clock.currentTime / clock.duration))
    }

    var body: some View {
        GeometryReader { proxy in
            Rectangle()
                .fill(.secondary.opacity(0.18))
                .overlay(alignment: .leading) {
                    Rectangle().fill(accentColor)
                        .frame(width: proxy.size.width * CGFloat(progressFraction))
                }
        }
        .frame(height: 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
