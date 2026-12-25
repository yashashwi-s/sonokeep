import SwiftUI
import SonoKeepCore

struct MiniPlayerMetadata {
    let title: String
    let subtitle: String?
    let label: String
    /// Set when the first or the second line says why nothing is heard.
    let warnsInTitle: Bool
    let warnsInSubtitle: Bool

    /// `problem` takes the place of the artist, or of the title when there is room for one line only. Without it, a tap
    /// on a song whose file is gone looked as if nothing had happened: the reason stood in the full player alone.
    init(track: Track?, template: StudioTransportMetadataTemplate, problem: String? = nil, oneLine: Bool = false) {
        let problem = problem.flatMap { $0.isEmpty ? nil : $0 }
        warnsInTitle = problem != nil && track != nil && oneLine
        warnsInSubtitle = problem != nil && track != nil && !oneLine
        guard let track else {
            title = String(localized: "Not Playing")
            subtitle = nil
            label = title
            return
        }
        let trackTitle = MobileDesignTokens.trackDisplayTitle(for: track)
        let artist = MobileDesignTokens.artistDisplayName(for: track)
        let text = template.resolve(for: track)
        let name = text.line1.isEmpty ? trackTitle : text.line1
        title = oneLine ? (problem ?? name) : name
        let artistLine = template.preset == .custom && template.line2Tokens.isEmpty
            ? nil : (text.line2.isEmpty ? artist : text.line2)
        subtitle = problem ?? artistLine
        label = String(localized: "Now Playing, \(trackTitle) by \(artist)")
    }
}

/// Shared by the standalone player, the docked bar and the system tab accessory.
struct PhoneMiniPlayerRow<Artwork: View>: View {
    let track: Track?
    var problem: String? = nil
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
        let compact = inline || type.isAccessibilitySize
        let metadata = MiniPlayerMetadata(
            track: track, template: studio.value.metadataTemplate, problem: problem, oneLine: compact
        )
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
                            .foregroundStyle(metadata.warnsInTitle ? palette.cautionColor : palette.primaryInk)
                            .lineLimit(1)
                            .layoutPriority(1)
                        if !compact, let subtitle = metadata.subtitle {
                            Text(subtitle)
                                .font(palette.captionFont(.caption, baseSize: 12))
                                .foregroundStyle(metadata.warnsInSubtitle ? palette.cautionColor : palette.secondaryInk)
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
                    // Without its own colour, the glass bar can turn the icon white while the title stays dark.
                    .foregroundStyle(palette.primaryInk)
                    .frame(minWidth: target, minHeight: target)
                    .contentShape(Rectangle())
            }
            .fixedSize()
            .mobilePointerHover(.highlight)
            .accessibilityLabel(isPlaying ? "Pause" : "Play")

            if !compact {
                Button(action: onNext) {
                    Image(systemName: "forward.fill")
                        .foregroundStyle(palette.primaryInk.opacity(canSkipForward ? 1 : 0.35))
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
