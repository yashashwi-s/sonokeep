import SwiftUI
import SonoKeepCore

// MARK: - Panel Selection

public enum IPadNowPlayingPanel: String, CaseIterable, Identifiable, Sendable, Hashable {
    case upNext
    case savedQueues
    case lyrics

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .upNext: return "Up Next"
        case .savedQueues: return "Saved Queues"
        case .lyrics: return "Lyrics"
        }
    }

    public var systemImage: String {
        switch self {
        case .upNext: return "list.bullet"
        case .savedQueues: return "list.bullet.rectangle"
        case .lyrics: return "quote.bubble"
        }
    }
}

// MARK: - Lightweight State & Actions Contract

/// Value snapshot passed into `IPadNowPlayingSplitView` and mini-player bars so views stay
/// decoupled from concrete audio controllers and plug cleanly into `SonoKeepMobileApp`.
public struct IPadNowPlayingState: Sendable, Equatable {
    public var currentTrack: Track?
    public var isPlaying: Bool
    public var isShuffleEnabled: Bool
    public var repeatMode: RepeatMode
    public var currentTime: Double
    public var duration: Double
    public var queue: [Track]
    public var currentQueueIndex: Int
    public var savedQueues: [SavedQueue]
    public var activeSavedQueueID: UUID?
    public var telemetry: MobilePlaybackTelemetry
    public var sleepTimerRemainingSeconds: Double?
    public var sleepTimerEndOfSong: Bool
    public var lastPlaybackError: String?

    public static let empty = IPadNowPlayingState()

    public init(
        currentTrack: Track? = nil,
        isPlaying: Bool = false,
        isShuffleEnabled: Bool = false,
        repeatMode: RepeatMode = .off,
        currentTime: Double = 0,
        duration: Double = 0,
        queue: [Track] = [],
        currentQueueIndex: Int = 0,
        savedQueues: [SavedQueue] = [],
        activeSavedQueueID: UUID? = nil,
        telemetry: MobilePlaybackTelemetry = MobilePlaybackTelemetry(),
        sleepTimerRemainingSeconds: Double? = nil,
        sleepTimerEndOfSong: Bool = false,
        lastPlaybackError: String? = nil
    ) {
        self.currentTrack = currentTrack
        self.isPlaying = isPlaying
        self.isShuffleEnabled = isShuffleEnabled
        self.repeatMode = repeatMode
        self.currentTime = currentTime
        self.duration = duration
        self.queue = queue
        self.currentQueueIndex = currentQueueIndex
        self.savedQueues = savedQueues
        self.activeSavedQueueID = activeSavedQueueID
        self.telemetry = telemetry
        self.sleepTimerRemainingSeconds = sleepTimerRemainingSeconds
        self.sleepTimerEndOfSong = sleepTimerEndOfSong
        self.lastPlaybackError = lastPlaybackError
    }

    @MainActor
    public init(from playback: any MobilePlaybackControlling) {
        let concrete = playback as? MobilePlaybackController
        self.init(
            currentTrack: playback.currentTrack,
            isPlaying: playback.isPlaying,
            isShuffleEnabled: concrete?.isShuffleEnabled ?? false,
            repeatMode: concrete?.repeatMode ?? .off,
            currentTime: 0,
            duration: playback.duration,
            queue: playback.queue,
            currentQueueIndex: playback.currentQueueIndex,
            savedQueues: playback.savedQueues,
            activeSavedQueueID: playback.activeSavedQueueID,
            telemetry: playback.telemetry,
            sleepTimerRemainingSeconds: playback.sleepTimerRemainingSeconds,
            sleepTimerEndOfSong: playback.sleepTimerEndOfSong,
            lastPlaybackError: playback.lastPlaybackError
        )
    }

    public var sleepTimerBadgeText: String? {
        if sleepTimerEndOfSong {
            return "End of song"
        }
        if let remaining = sleepTimerRemainingSeconds, remaining > 0 {
            return MobileDesignTokens.formatDuration(remaining)
        }
        return nil
    }
}

public struct IPadNowPlayingActions {
    public var onTogglePlayPause: () -> Void
    public var onNextTrack: () -> Void
    public var onPreviousTrack: () -> Void
    public var onToggleShuffle: () -> Void
    public var onCycleRepeatMode: () -> Void
    public var onSeek: (Double) -> Void
    public var onSeekRelative: ((Double) -> Void)?
    public var onToggleLove: (Track) -> Void
    public var onOpenEQ: () -> Void
    public var onOpenSleepTimer: () -> Void
    public var onSelectQueueIndex: (Int) -> Void
    public var onMoveQueueItems: (IndexSet, Int) -> Void
    public var onRemoveQueueItems: (IndexSet) -> Void
    public var onSaveCurrentQueue: (String) -> Void
    public var onSwitchSavedQueue: (UUID) -> Void
    public var onDeleteSavedQueue: (UUID) -> Void
    public var onOpenInNewWindow: (() -> Void)?
    public var onShowLibraryWindow: (() -> Void)?
    public var onDismiss: (() -> Void)?

    public init(
        onTogglePlayPause: @escaping () -> Void = {},
        onNextTrack: @escaping () -> Void = {},
        onPreviousTrack: @escaping () -> Void = {},
        onToggleShuffle: @escaping () -> Void = {},
        onCycleRepeatMode: @escaping () -> Void = {},
        onSeek: @escaping (Double) -> Void = { _ in },
        onSeekRelative: ((Double) -> Void)? = nil,
        onToggleLove: @escaping (Track) -> Void = { _ in },
        onOpenEQ: @escaping () -> Void = {},
        onOpenSleepTimer: @escaping () -> Void = {},
        onSelectQueueIndex: @escaping (Int) -> Void = { _ in },
        onMoveQueueItems: @escaping (IndexSet, Int) -> Void = { _, _ in },
        onRemoveQueueItems: @escaping (IndexSet) -> Void = { _ in },
        onSaveCurrentQueue: @escaping (String) -> Void = { _ in },
        onSwitchSavedQueue: @escaping (UUID) -> Void = { _ in },
        onDeleteSavedQueue: @escaping (UUID) -> Void = { _ in },
        onOpenInNewWindow: (() -> Void)? = nil,
        onShowLibraryWindow: (() -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.onTogglePlayPause = onTogglePlayPause
        self.onNextTrack = onNextTrack
        self.onPreviousTrack = onPreviousTrack
        self.onToggleShuffle = onToggleShuffle
        self.onCycleRepeatMode = onCycleRepeatMode
        self.onSeek = onSeek
        self.onSeekRelative = onSeekRelative
        self.onToggleLove = onToggleLove
        self.onOpenEQ = onOpenEQ
        self.onOpenSleepTimer = onOpenSleepTimer
        self.onSelectQueueIndex = onSelectQueueIndex
        self.onMoveQueueItems = onMoveQueueItems
        self.onRemoveQueueItems = onRemoveQueueItems
        self.onSaveCurrentQueue = onSaveCurrentQueue
        self.onSwitchSavedQueue = onSwitchSavedQueue
        self.onDeleteSavedQueue = onDeleteSavedQueue
        self.onOpenInNewWindow = onOpenInNewWindow
        self.onShowLibraryWindow = onShowLibraryWindow
        self.onDismiss = onDismiss
    }
}

// MARK: - Spacious iPad Now Playing Split View

/// True iPadOS Now Playing layout: leading artwork, format telemetry, and transport column paired
/// with a live tabbed Up Next / Saved Queues / Synced Lyrics column. Adapts smoothly to narrow
/// Stage Manager windows without clipping or stretched-phone whitespace.
public struct IPadNowPlayingSplitView<
    ArtworkContent: View,
    UpNextContent: View,
    SavedQueuesContent: View,
    LyricsContent: View,
    AirPlayContent: View
>: View {
    public let state: IPadNowPlayingState
    public let actions: IPadNowPlayingActions
    @Binding public var selectedPanel: IPadNowPlayingPanel
    public let showWindowControls: Bool
    public let clock: MobilePlaybackClock?

    private let artworkBuilder: (Track?) -> ArtworkContent
    private let upNextBuilder: () -> UpNextContent
    private let savedQueuesBuilder: () -> SavedQueuesContent
    private let lyricsBuilder: (Track?, Double, @escaping (Double) -> Void) -> LyricsContent
    private let airPlayBuilder: () -> AirPlayContent

    @State private var isScrubbing = false
    @State private var scrubbingTime: Double = 0

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow

    public init(
        state: IPadNowPlayingState,
        actions: IPadNowPlayingActions,
        selectedPanel: Binding<IPadNowPlayingPanel>,
        showWindowControls: Bool = true,
        clock: MobilePlaybackClock? = nil,
        @ViewBuilder artwork: @escaping (Track?) -> ArtworkContent,
        @ViewBuilder upNext: @escaping () -> UpNextContent,
        @ViewBuilder savedQueues: @escaping () -> SavedQueuesContent,
        @ViewBuilder lyrics: @escaping (Track?, Double, @escaping (Double) -> Void) -> LyricsContent,
        @ViewBuilder airPlayControl: @escaping () -> AirPlayContent
    ) {
        self.state = state
        self.actions = actions
        self._selectedPanel = selectedPanel
        self.showWindowControls = showWindowControls
        self.clock = clock
        self.artworkBuilder = artwork
        self.upNextBuilder = upNext
        self.savedQueuesBuilder = savedQueues
        self.lyricsBuilder = lyrics
        self.airPlayBuilder = airPlayControl
    }

    public var body: some View {
        ZStack {
            palette.canvasBackground
                .ignoresSafeArea()

            GeometryReader { proxy in
                let metrics = MobileLayoutMetrics(size: proxy.size)
                let useSplit = metrics.nowPlayingUsesSplitLayout(dynamicTypeSize: dynamicTypeSize)

                VStack(spacing: 0) {
                    topBar(metrics: metrics)

                    if let error = state.lastPlaybackError, !error.isEmpty {
                        errorBanner(error)
                    }

                    if useSplit {
                        HStack(spacing: 0) {
                            leadingColumn(metrics: metrics, inSplitLayout: true)
                                .frame(width: metrics.nowPlayingLeadingColumnWidth)
                                .frame(maxHeight: .infinity)

                            Divider()

                            trailingPanelColumn(metrics: metrics)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            VStack(spacing: MobileDesignTokens.space24) {
                                leadingColumnContent(metrics: metrics, inSplitLayout: false)
                                    .padding(.horizontal, metrics.horizontalMargin)

                                Divider()

                                trailingPanelColumn(metrics: metrics)
                                    .frame(minHeight: 340)
                            }
                            .padding(.bottom, MobileDesignTokens.space24)
                        }
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                .background(palette.canvasBackground)
                .environment(\.mobileLayoutMetrics, metrics)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.keyboard)
    }

    // MARK: - Header Bar

    @ViewBuilder
    private func topBar(metrics: MobileLayoutMetrics) -> some View {
        HStack(spacing: MobileDesignTokens.space12) {
            if let onDismiss = actions.onDismiss {
                Button {
                    onDismiss()
                } label: {
                    Label("Done", systemImage: "chevron.down")
                        .labelStyle(.titleAndIcon)
                        .font(.body.weight(.semibold))
                        .frame(minHeight: MobileDesignTokens.minTapTarget)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Close Now Playing")
            } else if !showWindowControls {
                Button {
                    if let showLib = actions.onShowLibraryWindow {
                        showLib()
                    } else {
                        openWindow(id: MobileWindowID.main)
                    }
                } label: {
                    Label("Show Library", systemImage: "rectangle.grid.2x2")
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Show Library window")
            }

            Text("Now Playing")
                .font(.headline)
                .foregroundStyle(palette.primaryInk)
                .accessibilityAddTraits(.isHeader)

            Spacer()

            if showWindowControls {
                Button {
                    if let custom = actions.onOpenInNewWindow {
                        custom()
                    } else {
                        openWindow(id: MobileWindowID.nowPlaying)
                    }
                } label: {
                    Label("Open in Window", systemImage: "macwindow.badge.plus")
                        .labelStyle(.titleAndIcon)
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Open Now Playing in a separate window")
            }
        }
        .padding(.horizontal, metrics.horizontalMargin)
        .padding(.vertical, MobileDesignTokens.space12)
        .background(palette.canvasBackground)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private func errorBanner(_ message: String) -> some View {
        let canSkip = state.currentQueueIndex + 1 < state.queue.count
            || (state.repeatMode == .all && state.queue.count > 1)
        return HStack(spacing: MobileDesignTokens.space8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.criticalColor)
                .accessibilityHidden(true)
            Text(message)
                .font(.footnote)
                .foregroundStyle(palette.criticalColor)
                .lineLimit(2)
            Spacer(minLength: 0)
            if canSkip {
                Button("Skip") {
                    actions.onNextTrack()
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, MobileDesignTokens.space16)
        .padding(.vertical, MobileDesignTokens.space8)
        .background(palette.surfaceBackground)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    // MARK: - Leading Column (Artwork + Telemetry + Transport)

    private func leadingColumn(metrics: MobileLayoutMetrics, inSplitLayout: Bool) -> some View {
        let verticalPadding = metrics.containerHeight < 860 ? MobileDesignTokens.space12 : MobileDesignTokens.space20
        return ScrollView {
            leadingColumnContent(metrics: metrics, inSplitLayout: inSplitLayout)
                .padding(.horizontal, metrics.horizontalMargin)
                .padding(.vertical, verticalPadding)
                .frame(maxWidth: .infinity)
        }
        .background(palette.canvasBackground)
        .scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder
    private func leadingColumnContent(metrics: MobileLayoutMetrics, inSplitLayout: Bool) -> some View {
        let artworkEdge = metrics.nowPlayingArtworkSize(inSplitLayout: inSplitLayout)
        let stackSpacing = metrics.containerHeight < 860 ? MobileDesignTokens.space12 : MobileDesignTokens.space16

        VStack(spacing: stackSpacing) {
            styledArtwork(edge: artworkEdge)

            trackMetadataHeader

            telemetryBadgeRow

            if let clock {
                IPadClockScrubberView(
                    clock: clock,
                    fallbackDuration: max(state.duration, state.currentTrack?.effectiveDurationSeconds ?? 0),
                    isDisabled: state.currentTrack == nil,
                    onSeek: actions.onSeek
                )
            } else {
                scrubberSection
            }

            transportControls

            utilityActionsRow
        }
    }

    @ViewBuilder
    private func styledArtwork(edge: CGFloat) -> some View {
        switch palette.effectiveNowPlayingStyle {
        case .standard:
            artworkBuilder(state.currentTrack)
                .frame(width: edge, height: edge)
                .mobileArtworkFrame(cornerRadius: MobileDesignTokens.artworkHeroRadius)
                .accessibilityLabel(artworkAccessibilityLabel)

        case .vinylDisc:
            ZStack {
                artworkBuilder(state.currentTrack)
                    .frame(width: edge, height: edge)
                    .clipShape(Circle())
                    .overlay(
                        Circle()
                            .strokeBorder(palette.separator, lineWidth: palette.hairlineWidth)
                    )
                Circle()
                    .fill(palette.canvasBackground)
                    .frame(width: edge * 0.14, height: edge * 0.14)
                    .overlay(
                        Circle()
                            .strokeBorder(palette.separator, lineWidth: palette.hairlineWidth)
                    )
                    .accessibilityHidden(true)
            }
            .accessibilityLabel(artworkAccessibilityLabel)

        case .technicalConsole:
            VStack(spacing: MobileDesignTokens.space12) {
                artworkBuilder(state.currentTrack)
                    .frame(width: min(edge, 240), height: min(edge, 240))
                    .mobileArtworkFrame(cornerRadius: MobileDesignTokens.artworkCardRadius)
                    .accessibilityLabel(artworkAccessibilityLabel)

                technicalTelemetryGrid
            }

        case .fullBleedArtwork:
            artworkBuilder(state.currentTrack)
                .frame(maxWidth: min(edge + 48, 440), maxHeight: min(edge + 48, 440))
                .aspectRatio(1, contentMode: .fit)
                .mobileArtworkFrame(cornerRadius: MobileDesignTokens.artworkHeroRadius)
                .accessibilityLabel(artworkAccessibilityLabel)
        }
    }

    private var artworkAccessibilityLabel: String {
        guard let track = state.currentTrack else {
            return "No track selected"
        }
        let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        if !album.isEmpty {
            return "Album artwork for \(album)"
        }
        return "Artwork for \(MobileDesignTokens.trackDisplayTitle(for: track))"
    }

    private var technicalTelemetryGrid: some View {
        let codec = state.telemetry.codecName.isEmpty
            ? (state.currentTrack?.format.displayName ?? "-")
            : state.telemetry.codecName
        let sampleRate = state.telemetry.sampleRateHz > 0
            ? String(format: "%.1f kHz", Double(state.telemetry.sampleRateHz) / 1000.0)
            : "-"
        let bitDepth = state.telemetry.bitDepth > 0 ? "\(state.telemetry.bitDepth)-bit" : "-"
        let replayGain = state.telemetry.replayGainDB.map { String(format: "%+.1f dB", $0) } ?? "Off"

        return LazyVGrid(
            columns: [GridItem(.flexible()), GridItem(.flexible())],
            alignment: .leading,
            spacing: MobileDesignTokens.space8
        ) {
            telemetryCell(label: "Format", value: codec)
            telemetryCell(label: "Resolution", value: "\(bitDepth) / \(sampleRate)")
            telemetryCell(label: "Output", value: state.telemetry.outputRouteName)
            telemetryCell(label: "Loudness", value: replayGain)
        }
        .padding(MobileDesignTokens.space12)
        .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: MobileDesignTokens.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: MobileDesignTokens.cardRadius, style: .continuous)
                .strokeBorder(palette.separator, lineWidth: palette.hairlineWidth)
        )
    }

    private func telemetryCell(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(MobileDesignTokens.technicalLabelFont)
                .foregroundStyle(palette.tertiaryInk)
            Text(value)
                .font(MobileDesignTokens.telemetryFont)
                .foregroundStyle(palette.primaryInk)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    private var trackMetadataHeader: some View {
        HStack(alignment: .top, spacing: MobileDesignTokens.space12) {
            VStack(alignment: .leading, spacing: MobileDesignTokens.space4) {
                Text(state.currentTrack.map(MobileDesignTokens.trackDisplayTitle(for:)) ?? "Not Playing")
                    .font(MobileDesignTokens.trackTitleFont)
                    .foregroundStyle(palette.primaryInk)
                    .lineLimit(2)

                if let track = state.currentTrack {
                    let artist = MobileDesignTokens.artistDisplayName(for: track)
                    let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
                    Text(album.isEmpty ? artist : "\(artist) · \(album)")
                        .font(MobileDesignTokens.rowSubtitleFont)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(2)
                } else {
                    Text("Choose a song or album to begin playback.")
                        .font(MobileDesignTokens.rowSubtitleFont)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let track = state.currentTrack {
                Button {
                    MobileHaptics.loveToggled(isLoved: !track.isLoved, reduceMotion: reduceMotion)
                    if reduceMotion {
                        actions.onToggleLove(track)
                    } else {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            actions.onToggleLove(track)
                        }
                    }
                } label: {
                    Image(systemName: track.isLoved ? "heart.fill" : "heart")
                        .font(.title3)
                        .foregroundStyle(track.isLoved ? palette.accentColor : palette.secondaryInk)
                        .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .mobilePointerHover(.highlight)
                .accessibilityLabel(track.isLoved ? "Remove love" : "Love track")
                .accessibilityValue(track.isLoved ? "Loved" : "Not loved")
            }
        }
    }

    @ViewBuilder
    private var telemetryBadgeRow: some View {
        let baseBadge = state.telemetry.formattedBadge
        let fullBadge: String = {
            guard !baseBadge.isEmpty else { return "" }
            if let rg = state.telemetry.replayGainDB {
                return "\(baseBadge) · Loudness \(String(format: "%+.1f dB", rg))"
            }
            return baseBadge
        }()
        if !fullBadge.isEmpty {
            HStack(spacing: MobileDesignTokens.space8) {
                Image(systemName: state.telemetry.outputRouteKind.systemImage)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
                    .accessibilityHidden(true)

                Text(fullBadge)
                    .font(MobileDesignTokens.telemetryFont)
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, MobileDesignTokens.space12)
            .padding(.vertical, MobileDesignTokens.space8)
            .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: MobileDesignTokens.controlRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: MobileDesignTokens.controlRadius, style: .continuous)
                    .strokeBorder(palette.separator, lineWidth: palette.hairlineWidth)
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Audio format and output: \(fullBadge)")
        }
    }

    private var scrubberSection: some View {
        let effectiveDuration = max(state.duration, 0)
        let displayedTime = isScrubbing ? scrubbingTime : min(max(0, state.currentTime), effectiveDuration)
        let binding = Binding<Double>(
            get: { displayedTime },
            set: { newValue in
                scrubbingTime = newValue
            }
        )

        return VStack(spacing: MobileDesignTokens.space4) {
            Slider(
                value: binding,
                in: 0...max(effectiveDuration, 1),
                onEditingChanged: { editing in
                    isScrubbing = editing
                    if editing {
                        scrubbingTime = state.currentTime
                    } else {
                        actions.onSeek(scrubbingTime)
                    }
                }
            )
            .disabled(state.currentTrack == nil || effectiveDuration <= 0)
            .accessibilityLabel("Playback position")
            .accessibilityValue(
                "\(MobileDesignTokens.formatDuration(displayedTime)) of \(MobileDesignTokens.formatDuration(effectiveDuration))"
            )

            HStack {
                Text(MobileDesignTokens.formatDuration(displayedTime))
                    .font(MobileDesignTokens.timestampFont)
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
                Text(MobileDesignTokens.formatRemainingDuration(current: displayedTime, total: effectiveDuration))
                    .font(MobileDesignTokens.timestampFont)
                    .foregroundStyle(palette.secondaryInk)
            }
        }
    }

    private var transportControls: some View {
        HStack(spacing: MobileDesignTokens.space16) {
            Button {
                actions.onToggleShuffle()
            } label: {
                Image(systemName: "shuffle")
                    .font(.body)
                    .foregroundStyle(state.isShuffleEnabled ? palette.accentColor : palette.secondaryInk)
                    .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
            }
            .buttonStyle(.plain)
            .disabled(state.currentTrack == nil)
            .mobilePointerHover(.highlight)
            .accessibilityLabel(state.isShuffleEnabled ? "Shuffle on" : "Shuffle off")
            .accessibilityAddTraits(state.isShuffleEnabled ? [.isSelected] : [])

            Button {
                actions.onPreviousTrack()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.title2)
                    .frame(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.plain)
            .disabled(state.currentTrack == nil)
            .mobilePointerHover(.lift)
            .accessibilityLabel("Previous track")

            Button {
                actions.onTogglePlayPause()
            } label: {
                Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title)
                    .frame(width: 60, height: 60)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.circle)
            .disabled(state.currentTrack == nil)
            .mobilePointerHover(.lift)
            .accessibilityLabel(state.isPlaying ? "Pause" : "Play")

            Button {
                actions.onNextTrack()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.title2)
                    .frame(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.plain)
            .disabled(state.currentTrack == nil)
            .mobilePointerHover(.lift)
            .accessibilityLabel("Next track")

            Button {
                actions.onCycleRepeatMode()
            } label: {
                Image(systemName: state.repeatMode == .one ? "repeat.1" : "repeat")
                    .font(.body)
                    .foregroundStyle(state.repeatMode == .off ? palette.secondaryInk : palette.accentColor)
                    .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
            }
            .buttonStyle(.plain)
            .disabled(state.currentTrack == nil)
            .mobilePointerHover(.highlight)
            .accessibilityLabel(state.repeatMode == .off ? "Repeat off" : (state.repeatMode == .one ? "Repeat current song" : "Repeat queue"))
            .accessibilityAddTraits(state.repeatMode == .off ? [] : [.isSelected])
        }
        .padding(.vertical, MobileDesignTokens.space4)
    }

    private var utilityActionsRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: MobileDesignTokens.space12) {
                airPlaySlot
                eqButton
                sleepTimerButton
            }
            VStack(spacing: MobileDesignTokens.space8) {
                airPlaySlot
                eqButton
                sleepTimerButton
            }
        }
    }

    private var airPlaySlot: some View {
        airPlayBuilder()
            .frame(minHeight: MobileDesignTokens.minTapTarget)
            .mobilePointerHover(.highlight)
    }

    private var eqButton: some View {
        Button {
            actions.onOpenEQ()
        } label: {
            Label("EQ", systemImage: "slider.horizontal.3")
                .font(.subheadline)
                .frame(minHeight: MobileDesignTokens.minTapTarget)
        }
        .buttonStyle(.bordered)
        .mobilePointerHover(.highlight)
        .accessibilityLabel("Per-output equalizer")
    }

    private var sleepTimerButton: some View {
        Button {
            actions.onOpenSleepTimer()
        } label: {
            Label(
                state.sleepTimerBadgeText ?? "Sleep",
                systemImage: state.sleepTimerBadgeText == nil ? "moon.zzz" : "moon.zzz.fill"
            )
            .font(.subheadline.monospacedDigit())
            .frame(minHeight: MobileDesignTokens.minTapTarget)
        }
        .buttonStyle(.bordered)
        .mobilePointerHover(.highlight)
        .accessibilityLabel("Sleep timer")
        .accessibilityValue(state.sleepTimerBadgeText ?? "Off")
    }

    // MARK: - Trailing Column (Up Next / Saved Queues / Synced Lyrics)

    private func trailingPanelColumn(metrics: MobileLayoutMetrics) -> some View {
        VStack(spacing: 0) {
            Picker("Now Playing Panel", selection: $selectedPanel) {
                ForEach(IPadNowPlayingPanel.allCases) { panel in
                    Text(panel.title).tag(panel)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, metrics.horizontalMargin)
            .padding(.vertical, MobileDesignTokens.space12)
            .accessibilityLabel("Now Playing side panel")

            Divider()

            Group {
                switch selectedPanel {
                case .upNext:
                    upNextBuilder()
                case .savedQueues:
                    savedQueuesBuilder()
                case .lyrics:
                    if let clock {
                        IPadClockLyricsBridge(
                            clock: clock,
                            track: state.currentTrack,
                            onSeek: actions.onSeek,
                            builder: lyricsBuilder
                        )
                    } else {
                        lyricsBuilder(state.currentTrack, state.currentTime, actions.onSeek)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.canvasBackground)
        }
        .background(palette.canvasBackground)
    }
}

// MARK: - Convenience Initializers with Native Built-In Default Panels

public extension IPadNowPlayingSplitView
where UpNextContent == IPadDefaultUpNextPanel,
      SavedQueuesContent == IPadDefaultSavedQueuesPanel,
      LyricsContent == IPadDefaultLyricsPanel,
      AirPlayContent == IPadDefaultAirPlayButton {
    init(
        state: IPadNowPlayingState,
        actions: IPadNowPlayingActions,
        selectedPanel: Binding<IPadNowPlayingPanel>,
        showWindowControls: Bool = true,
        clock: MobilePlaybackClock? = nil,
        @ViewBuilder artwork: @escaping (Track?) -> ArtworkContent
    ) {
        self.init(
            state: state,
            actions: actions,
            selectedPanel: selectedPanel,
            showWindowControls: showWindowControls,
            clock: clock,
            artwork: artwork,
            upNext: {
                IPadDefaultUpNextPanel(state: state, actions: actions)
            },
            savedQueues: {
                IPadDefaultSavedQueuesPanel(state: state, actions: actions)
            },
            lyrics: { track, currentTime, onSeek in
                IPadDefaultLyricsPanel(track: track, currentTime: currentTime, onSeek: onSeek)
            },
            airPlayControl: {
                IPadDefaultAirPlayButton(routeName: state.telemetry.outputRouteName)
            }
        )
    }
}

public extension IPadNowPlayingSplitView
where ArtworkContent == MobileArtworkPlaceholderView,
      UpNextContent == IPadDefaultUpNextPanel,
      SavedQueuesContent == IPadDefaultSavedQueuesPanel,
      LyricsContent == IPadDefaultLyricsPanel,
      AirPlayContent == IPadDefaultAirPlayButton {
    init(
        state: IPadNowPlayingState,
        actions: IPadNowPlayingActions,
        selectedPanel: Binding<IPadNowPlayingPanel>,
        showWindowControls: Bool = true
    ) {
        self.init(
            state: state,
            actions: actions,
            selectedPanel: selectedPanel,
            showWindowControls: showWindowControls,
            artwork: { _ in
                MobileArtworkPlaceholderView(cornerRadius: MobileDesignTokens.artworkHeroRadius)
            }
        )
    }
}

// MARK: - Default Up Next Panel

public struct IPadDefaultUpNextPanel: View {
    public let state: IPadNowPlayingState
    public let actions: IPadNowPlayingActions

    @State private var editMode: EditMode = .inactive
    @State private var showingSavePrompt = false
    @State private var newQueueName = ""

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(state: IPadNowPlayingState, actions: IPadNowPlayingActions) {
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(state.queue.count) \(state.queue.count == 1 ? "track" : "tracks") in queue")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryInk)

                Spacer()

                if !state.queue.isEmpty {
                    Button("Save Queue") {
                        newQueueName = ""
                        showingSavePrompt = true
                    }
                    .font(.footnote.weight(.medium))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .mobilePointerHover(.highlight)

                    Button(editMode == .active ? "Done" : "Reorder") {
                        editMode = editMode == .active ? .inactive : .active
                    }
                    .font(.footnote.weight(.medium))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .mobilePointerHover(.highlight)
                }
            }
            .padding(.horizontal, MobileDesignTokens.space16)
            .padding(.vertical, MobileDesignTokens.space8)

            if state.queue.isEmpty {
                ContentUnavailableView(
                    "Queue Is Empty",
                    systemImage: "list.bullet",
                    description: Text("Play a song or album to build your Up Next queue.")
                )
            } else {
                List {
                    ForEach(Array(state.queue.enumerated()), id: \.element.id) { index, track in
                        Button {
                            actions.onSelectQueueIndex(index)
                        } label: {
                            HStack(spacing: MobileDesignTokens.space12) {
                                Image(systemName: index == state.currentQueueIndex ? (state.isPlaying ? "waveform" : "speaker.wave.2.fill") : "music.note")
                                    .font(.caption)
                                    .foregroundStyle(index == state.currentQueueIndex ? palette.accentColor : palette.tertiaryInk)
                                    .frame(width: 20)
                                    .accessibilityHidden(true)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(MobileDesignTokens.trackDisplayTitle(for: track))
                                        .font(.body.weight(index == state.currentQueueIndex ? .semibold : .regular))
                                        .foregroundStyle(index == state.currentQueueIndex ? palette.accentColor : palette.primaryInk)
                                        .lineLimit(1)

                                    Text(MobileDesignTokens.artistDisplayName(for: track))
                                        .font(.caption)
                                        .foregroundStyle(palette.secondaryInk)
                                        .lineLimit(1)
                                }

                                Spacer()

                                Text(MobileDesignTokens.formatDuration(track.durationSeconds))
                                    .font(MobileDesignTokens.timestampFont)
                                    .foregroundStyle(palette.tertiaryInk)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .mobilePointerHover(.highlight)
                        .mobileDraggableTrack(track)
                        .accessibilityLabel("\(MobileDesignTokens.trackDisplayTitle(for: track)) by \(MobileDesignTokens.artistDisplayName(for: track))")
                        .accessibilityValue(index == state.currentQueueIndex ? "Currently playing" : "Position \(index + 1)")
                    }
                    .onMove { source, destination in
                        actions.onMoveQueueItems(source, destination)
                    }
                    .onDelete { offsets in
                        actions.onRemoveQueueItems(offsets)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(palette.canvasBackground)
                .environment(\.editMode, $editMode)
            }
        }
        .alert("Save Current Queue", isPresented: $showingSavePrompt) {
            TextField("Queue Name", text: $newQueueName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let trimmed = newQueueName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                MobileHaptics.queueAdded(reduceMotion: reduceMotion)
                actions.onSaveCurrentQueue(trimmed)
            }
        } message: {
            Text("Store this track order and position so you can return to it later.")
        }
    }
}

// MARK: - Default Saved Queues Panel

public struct IPadDefaultSavedQueuesPanel: View {
    public let state: IPadNowPlayingState
    public let actions: IPadNowPlayingActions

    @State private var showingSavePrompt = false
    @State private var newQueueName = ""
    @State private var pendingDeleteQueue: SavedQueue?

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(state: IPadNowPlayingState, actions: IPadNowPlayingActions) {
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(state.savedQueues.count) saved")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryInk)

                Spacer()

                if !state.queue.isEmpty {
                    Button {
                        newQueueName = ""
                        showingSavePrompt = true
                    } label: {
                        Label("Save Current Queue", systemImage: "plus")
                            .font(.footnote.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .mobilePointerHover(.highlight)
                }
            }
            .padding(.horizontal, MobileDesignTokens.space16)
            .padding(.vertical, MobileDesignTokens.space8)

            if state.savedQueues.isEmpty {
                ContentUnavailableView(
                    "No Saved Queues",
                    systemImage: "list.bullet.rectangle",
                    description: Text("Save your active queue to switch between albums, playlists, or listening sessions.")
                )
            } else {
                List {
                    ForEach(state.savedQueues) { saved in
                        let isActive = saved.id == state.activeSavedQueueID
                        Button {
                            actions.onSwitchSavedQueue(saved.id)
                        } label: {
                            HStack(spacing: MobileDesignTokens.space12) {
                                Image(systemName: isActive ? "checkmark.circle.fill" : "list.bullet.rectangle")
                                    .foregroundStyle(isActive ? palette.accentColor : palette.secondaryInk)
                                    .accessibilityHidden(true)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(saved.name)
                                        .font(.body.weight(isActive ? .semibold : .regular))
                                        .foregroundStyle(palette.primaryInk)
                                    Text("\(saved.trackIDs.count) tracks · track \(min(saved.currentIndex + 1, max(1, saved.trackIDs.count))) at \(MobileDesignTokens.formatDuration(saved.currentPositionSeconds))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(palette.secondaryInk)
                                }

                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .mobilePointerHover(.highlight)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                pendingDeleteQueue = saved
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .accessibilityLabel(saved.name)
                        .accessibilityValue(isActive ? "Active queue, \(saved.trackIDs.count) tracks" : "\(saved.trackIDs.count) tracks")
                    }
                }
                .listStyle(.plain)
            }
        }
        .alert("Save Current Queue", isPresented: $showingSavePrompt) {
            TextField("Queue Name", text: $newQueueName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let trimmed = newQueueName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                MobileHaptics.queueAdded(reduceMotion: reduceMotion)
                actions.onSaveCurrentQueue(trimmed)
            }
        } message: {
            Text("Give this queue a short name.")
        }
        .confirmationDialog(
            "Delete Saved Queue",
            isPresented: Binding(
                get: { pendingDeleteQueue != nil },
                set: { if !$0 { pendingDeleteQueue = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let queue = pendingDeleteQueue {
                Button("Delete \(queue.name)", role: .destructive) {
                    actions.onDeleteSavedQueue(queue.id)
                    pendingDeleteQueue = nil
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteQueue = nil
            }
        } message: {
            Text("This removes the saved queue only. Your audio files stay in the library.")
        }
    }
}

// MARK: - Default Synced & Plain Lyrics Panel (Strictly Local Tags & LRC)

public struct IPadDefaultLyricsPanel: View {
    public let track: Track?
    public let currentTime: Double
    public let onSeek: (Double) -> Void

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        track: Track?,
        currentTime: Double,
        onSeek: @escaping (Double) -> Void
    ) {
        self.track = track
        self.currentTime = currentTime
        self.onSeek = onSeek
    }

    private var lyricsData: LyricsData {
        LyricsData(
            plainText: track?.lyricsPlain,
            syncedLRC: track?.lyricsSyncedLRC
        )
    }

    public var body: some View {
        let synced = lyricsData.parsedSyncedLines
        if !synced.isEmpty {
            syncedLyricsScrollView(lines: synced)
        } else if let plain = lyricsData.plainText?.trimmingCharacters(in: .whitespacesAndNewlines), !plain.isEmpty {
            ScrollView {
                Text(plain)
                    .font(.body)
                    .foregroundStyle(palette.primaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(MobileDesignTokens.space20)
                    .textSelection(.enabled)
            }
        } else {
            ContentUnavailableView(
                "No Lyrics Available",
                systemImage: "quote.bubble",
                description: Text("SonoKeep reads embedded lyrics and local .lrc files only.")
            )
        }
    }

    private func activeLineIndex(in lines: [SyncedLyricLine]) -> Int? {
        var result: Int?
        for (idx, line) in lines.enumerated() {
            if line.timestampSeconds <= currentTime + 0.15 {
                result = idx
            } else {
                break
            }
        }
        return result
    }

    private func syncedLyricsScrollView(lines: [SyncedLyricLine]) -> some View {
        let activeIdx = activeLineIndex(in: lines)

        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: MobileDesignTokens.space12) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                        let isActive = idx == activeIdx
                        Button {
                            onSeek(line.timestampSeconds)
                        } label: {
                            Text(line.text.isEmpty ? "···" : line.text)
                                .font(isActive ? .title3.weight(.semibold) : .body)
                                .foregroundStyle(isActive ? palette.primaryInk : palette.secondaryInk)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, MobileDesignTokens.space4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(idx)
                        .mobilePointerHover(.highlight)
                        .accessibilityLabel(line.text.isEmpty ? "Instrumental pause" : line.text)
                        .accessibilityHint("Double tap to jump to \(MobileDesignTokens.formatDuration(line.timestampSeconds))")
                    }
                }
                .padding(MobileDesignTokens.space20)
            }
            .onChange(of: activeIdx) { _, newIndex in
                guard let newIndex else { return }
                if let animation = MobileDesignTokens.standardAnimation(reduceMotion: reduceMotion) {
                    withAnimation(animation) {
                        reader.scrollTo(newIndex, anchor: .center)
                    }
                } else {
                    reader.scrollTo(newIndex, anchor: .center)
                }
            }
        }
    }
}

// MARK: - Default AirPlay Fallback Button

public struct IPadDefaultAirPlayButton: View {
    public let routeName: String

    public init(routeName: String) {
        self.routeName = routeName
    }

    public var body: some View {
        Label(routeName.isEmpty ? "Output" : routeName, systemImage: "airplayaudio")
            .font(.subheadline)
            .lineLimit(1)
            .padding(.horizontal, MobileDesignTokens.space12)
            .frame(minHeight: MobileDesignTokens.minTapTarget)
            .background(Color(uiColor: .secondarySystemFill), in: Capsule())
            .accessibilityLabel("Audio output: \(routeName.isEmpty ? "Default" : routeName)")
    }
}

// MARK: - Dedicated Multi-Window Now Playing Scene Root

/// Ready-to-mount scene root for `WindowGroup(id: MobileWindowID.nowPlaying)` on iPadOS.
/// Keeps theme, keyboard shortcuts, and panel toggles self-contained inside the separate window.
public struct IPadNowPlayingWindowView<ArtworkContent: View>: View {
    public let state: IPadNowPlayingState
    public let actions: IPadNowPlayingActions
    public let cosmetics: CosmeticPreferences
    public let entitlement: SupporterEntitlement
    public let clock: MobilePlaybackClock?
    private let artwork: (Track?) -> ArtworkContent

    @State private var selectedPanel: IPadNowPlayingPanel = .upNext
    @Environment(\.openWindow) private var openWindow

    public init(
        state: IPadNowPlayingState,
        actions: IPadNowPlayingActions,
        cosmetics: CosmeticPreferences = CosmeticPreferences(),
        entitlement: SupporterEntitlement = .free,
        clock: MobilePlaybackClock? = nil,
        @ViewBuilder artwork: @escaping (Track?) -> ArtworkContent
    ) {
        self.state = state
        self.actions = actions
        self.cosmetics = cosmetics
        self.entitlement = entitlement
        self.clock = clock
        self.artwork = artwork
    }

    public var body: some View {
        IPadNowPlayingSplitView(
            state: state,
            actions: actions,
            selectedPanel: $selectedPanel,
            showWindowControls: false,
            clock: clock,
            artwork: artwork
        )
        .mobileTheme(cosmetics: cosmetics, entitlement: entitlement)
        .mobileKeyboardActions(
            MobileKeyboardCommandActions(
                isPlaying: state.isPlaying,
                canNavigateTracks: state.currentTrack != nil,
                onTogglePlayPause: actions.onTogglePlayPause,
                onNextTrack: actions.onNextTrack,
                onPreviousTrack: actions.onPreviousTrack,
                onCommandUp: {
                    if let rel = actions.onSeekRelative {
                        rel(15)
                    } else {
                        let target = min(max(state.duration, 0), state.currentTime + 15)
                        actions.onSeek(target)
                    }
                },
                onCommandDown: {
                    if let rel = actions.onSeekRelative {
                        rel(-15)
                    } else {
                        let target = max(0, state.currentTime - 15)
                        actions.onSeek(target)
                    }
                },
                onOpenNewWindow: {
                    openWindow(id: MobileWindowID.main)
                },
                onOpenNowPlayingWindow: {
                    openWindow(id: MobileWindowID.nowPlaying)
                },
                onToggleLyrics: {
                    selectedPanel = selectedPanel == .lyrics ? .upNext : .lyrics
                },
                onToggleQueue: {
                    selectedPanel = .upNext
                }
            )
        )
    }
}

private struct IPadClockScrubberView: View {
    @ObservedObject var clock: MobilePlaybackClock
    let fallbackDuration: Double
    let isDisabled: Bool
    let onSeek: (Double) -> Void

    @State private var isScrubbing = false
    @State private var scrubbingTime: Double = 0
    @Environment(\.mobileThemePalette) private var palette

    private var effectiveDuration: Double {
        max(clock.duration, fallbackDuration)
    }

    private var displayedTime: Double {
        isScrubbing ? scrubbingTime : min(max(0, clock.currentTime), effectiveDuration)
    }

    var body: some View {
        VStack(spacing: MobileDesignTokens.space4) {
            Slider(
                value: Binding(
                    get: { displayedTime },
                    set: { scrubbingTime = $0 }
                ),
                in: 0...max(effectiveDuration, 1),
                onEditingChanged: { editing in
                    isScrubbing = editing
                    if editing {
                        scrubbingTime = clock.currentTime
                    } else {
                        onSeek(scrubbingTime)
                    }
                }
            )
            .disabled(isDisabled || effectiveDuration <= 0)
            .accessibilityLabel("Playback position")
            .accessibilityValue(
                "\(MobileDesignTokens.formatDuration(displayedTime)) of \(MobileDesignTokens.formatDuration(effectiveDuration))"
            )

            HStack {
                Text(MobileDesignTokens.formatDuration(displayedTime))
                    .font(MobileDesignTokens.timestampFont)
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
                Text(MobileDesignTokens.formatRemainingDuration(current: displayedTime, total: effectiveDuration))
                    .font(MobileDesignTokens.timestampFont)
                    .foregroundStyle(palette.secondaryInk)
            }
        }
    }
}

private struct IPadClockLyricsBridge<LyricsContent: View>: View {
    @ObservedObject var clock: MobilePlaybackClock
    let track: Track?
    let onSeek: (Double) -> Void
    let builder: (Track?, Double, @escaping (Double) -> Void) -> LyricsContent

    var body: some View {
        builder(track, clock.currentTime, onSeek)
    }
}

public extension IPadNowPlayingWindowView where ArtworkContent == MobileArtworkPlaceholderView {
    init(
        state: IPadNowPlayingState,
        actions: IPadNowPlayingActions,
        cosmetics: CosmeticPreferences = CosmeticPreferences(),
        entitlement: SupporterEntitlement = .free
    ) {
        self.init(
            state: state,
            actions: actions,
            cosmetics: cosmetics,
            entitlement: entitlement,
            artwork: { _ in
                MobileArtworkPlaceholderView(cornerRadius: MobileDesignTokens.artworkHeroRadius)
            }
        )
    }
}
