import AppKit
import SwiftUI
import SonoKeepCore
import SonoKeepAudio

/// Focused 60pt native macOS playback transport bar.
/// High-frequency 5Hz timeline updates are isolated to `TransportTimelineView`
/// so this bar never re-renders on playback timer ticks.
public struct TransportBarView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    @Environment(\.displayScale) private var displayScale
    @State private var cueMarkers: [Double] = []
    @State private var activePopover: ActiveTransportPopover? = nil
    @State private var popoverAnchoredInOverflow: Bool = false
    @State private var showLoadingSpinner: Bool = false
    @AppStorage("sonokeep.sleepTimerFadeSeconds") private var sleepFadeSeconds: Double = 5.0

    private enum ActiveTransportPopover: String, Identifiable {
        case practice
        case output
        case eq
        case queue
        case volume
        case sleepTimer
        case speed
        case bookmarks
        case folio
        case autoDJ

        var id: String { rawValue }
    }

    public let placement: StudioTransportPlacement

    public init(placement: StudioTransportPlacement = .bottom) {
        self.placement = placement
    }

    private var height: CGFloat { appState.studioWorkspace.transportHeight.nominalPoints }
    private var artworkSide: CGFloat { appState.studioWorkspace.transportHeight == .studio ? 60 : 44 }
    private var popoverArrowEdge: Edge { placement == .top ? .bottom : .top }
    private func shows(_ extra: StudioTransportExtra) -> Bool { appState.studioWorkspace.transportExtras.contains(extra) }

    private var isRadioLive: Bool {
        let radio = appState.internetRadioPlayer
        return !appState.isABXBlindSessionActive && radio.activeStation != nil && (radio.isPlaying || radio.isBuffering)
    }

    /// As in the mini players and Theater: a station has no next song, and the paused one would jump unheard.
    private var skipDisabled: Bool { appState.currentTrack == nil || isRadioLive }

    private var isActivelyLoading: Bool {
        appState.playbackStatus == .loading || (isRadioLive && appState.internetRadioPlayer.isBuffering)
    }

    private func setActivePopover(_ next: ActiveTransportPopover?, inOverflow: Bool? = nil) {
        activePopover = next
        if next == nil {
            popoverAnchoredInOverflow = false
        } else if let inOverflow {
            popoverAnchoredInOverflow = inOverflow
        }
        if appState.showAudioOutputPopover != (next == .output) {
            appState.showAudioOutputPopover = (next == .output)
        }
        if appState.showPlaybackSpeedPopover != (next == .speed) {
            appState.showPlaybackSpeedPopover = (next == .speed)
        }
        if appState.showBookmarksPopover != (next == .bookmarks) {
            appState.showBookmarksPopover = (next == .bookmarks)
        }
        if appState.showAnnotatedFolioPopover != (next == .folio) {
            appState.showAnnotatedFolioPopover = (next == .folio)
        }
        if appState.showAutoDJRulesPopover != (next == .autoDJ) {
            appState.showAutoDJRulesPopover = (next == .autoDJ)
        }
    }

    private func togglePopover(_ target: ActiveTransportPopover, inOverflow: Bool = false) {
        if activePopover == target {
            setActivePopover(nil)
        } else {
            setActivePopover(target, inOverflow: inOverflow)
        }
    }

    private func popoverBinding(for target: ActiveTransportPopover) -> Binding<Bool> {
        Binding(
            get: { activePopover == target && !popoverAnchoredInOverflow },
            set: { isPresented in
                if isPresented {
                    setActivePopover(target, inOverflow: false)
                } else if activePopover == target && !popoverAnchoredInOverflow {
                    setActivePopover(nil)
                }
            }
        )
    }

    private func overflowPopoverBinding(
        compact: Bool,
        narrow: Bool,
        showingSleepChip: Bool,
        showingSpeedChip: Bool
    ) -> Binding<ActiveTransportPopover?> {
        func isHostedInOverflow(_ popover: ActiveTransportPopover) -> Bool {
            if popoverAnchoredInOverflow {
                switch popover {
                case .bookmarks, .folio, .autoDJ, .practice, .eq, .sleepTimer, .speed:
                    return true
                case .output, .queue, .volume:
                    return false
                }
            }
            switch popover {
            case .bookmarks, .folio, .autoDJ:
                return true
            case .practice:
                return compact
            case .eq:
                return narrow || !shows(.eq)
            case .sleepTimer:
                return !showingSleepChip
            case .speed:
                return !showingSpeedChip
            case .output, .queue, .volume:
                return false
            }
        }
        return Binding(
            get: {
                guard let current = activePopover, isHostedInOverflow(current) else { return nil }
                return current
            },
            set: { newValue in
                if let newValue {
                    setActivePopover(newValue, inOverflow: true)
                } else if let current = activePopover, isHostedInOverflow(current) {
                    setActivePopover(nil)
                }
            }
        )
    }

    public var body: some View {
        GeometryReader { geo in
            let barWidth = geo.size.width
            let isCompactWidth = barWidth < 1040
            let useSymmetricCenter = barWidth >= 780
            let sideSpacing: CGFloat = isCompactWidth ? 8 : 16
            let centerWidth = min(
                480,
                max(useSymmetricCenter ? 250 : 204, barWidth * (isCompactWidth ? 0.30 : 0.34))
            )
            let symmetricSideWidth = max(180, (barWidth - 24 - centerWidth - sideSpacing * 2) / 2)
            let canShowStatusChips = hasActiveStatusChips && centerWidth >= 360
            let showingSleepChip = canShowStatusChips && appState.sleepTimer.isActive
            let showingSpeedChip = canShowStatusChips && appState.isPlaybackSpeedAltered

            HStack(spacing: sideSpacing) {
                leftTrackSection(
                    showInlineRating: !isCompactWidth && symmetricSideWidth >= 350,
                    compactFormatBadge: isCompactWidth
                )
                .frame(
                    minWidth: useSymmetricCenter ? symmetricSideWidth : 0,
                    idealWidth: useSymmetricCenter ? symmetricSideWidth : nil,
                    maxWidth: useSymmetricCenter ? symmetricSideWidth : .infinity,
                    alignment: .leading
                )

                centerTransportSection(centerWidth: centerWidth, showStatusChips: canShowStatusChips)
                    .frame(width: centerWidth)

                rightUtilitySection(
                    compact: isCompactWidth,
                    narrow: !useSymmetricCenter,
                    sideWidth: symmetricSideWidth,
                    showingSleepChip: showingSleepChip,
                    showingSpeedChip: showingSpeedChip
                )
                .frame(
                    minWidth: useSymmetricCenter ? symmetricSideWidth : nil,
                    idealWidth: useSymmetricCenter ? symmetricSideWidth : nil,
                    maxWidth: useSymmetricCenter ? symmetricSideWidth : nil,
                    alignment: .trailing
                )
                .fixedSize(horizontal: !useSymmetricCenter, vertical: false)
            }
            .padding(.horizontal, 12)
            .frame(width: barWidth, height: geo.size.height)
            .onChange(of: useSymmetricCenter) { _, symmetric in
                if symmetric && activePopover == .volume {
                    setActivePopover(nil)
                }
            }
        }
        .frame(height: height)
        .background(palette.resolved?.transportBackground.color ?? palette.surface)
        .overlay(alignment: placement == .bottom ? .top : .bottom) {
            Rectangle()
                .fill(palette.hairline)
                .frame(height: SKTokens.hairlineWidth(displayScale: displayScale, increaseContrast: contrast == .increased))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onAppear {
            cueMarkers = appState.waveformCueMarkers()
        }
        .onChange(of: appState.currentTrack?.id) { _, _ in
            cueMarkers = appState.waveformCueMarkers()
        }
        .task(id: isActivelyLoading) {
            guard isActivelyLoading else {
                showLoadingSpinner = false
                return
            }
            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch {
                return
            }
            if !Task.isCancelled && isActivelyLoading {
                showLoadingSpinner = true
            }
        }
        .onChange(of: appState.showAudioOutputPopover) { _, isPresented in
            if isPresented {
                if activePopover != .output { setActivePopover(.output, inOverflow: false) }
            } else if activePopover == .output {
                setActivePopover(nil)
            }
        }
        .onChange(of: appState.showPlaybackSpeedPopover) { _, isPresented in
            if isPresented {
                if activePopover != .speed { setActivePopover(.speed, inOverflow: true) }
            } else if activePopover == .speed {
                setActivePopover(nil)
            }
        }
        .onChange(of: appState.showBookmarksPopover) { _, isPresented in
            if isPresented {
                if activePopover != .bookmarks { setActivePopover(.bookmarks, inOverflow: true) }
            } else if activePopover == .bookmarks {
                setActivePopover(nil)
            }
        }
        .onChange(of: appState.showAnnotatedFolioPopover) { _, isPresented in
            if isPresented {
                if activePopover != .folio { setActivePopover(.folio, inOverflow: true) }
            } else if activePopover == .folio {
                setActivePopover(nil)
            }
        }
        .onChange(of: appState.showAutoDJRulesPopover) { _, isPresented in
            if isPresented {
                if activePopover != .autoDJ { setActivePopover(.autoDJ, inOverflow: true) }
            } else if activePopover == .autoDJ {
                setActivePopover(nil)
            }
        }
        .onChange(of: appState.isPlaybackSpeedAltered) { _, isAltered in
            // If speed popover was opened from the center status chip and reset to 1.0x hides the chip, dismiss cleanly instead of teleporting to overflow.
            if !isAltered && activePopover == .speed && !popoverAnchoredInOverflow {
                setActivePopover(nil)
            }
        }
        .onChange(of: appState.sleepTimer.isActive) { _, isActive in
            if !isActive && activePopover == .sleepTimer && !popoverAnchoredInOverflow {
                setActivePopover(nil)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Playback Transport Bar")
    }

    // MARK: - Left Section (Artwork, Title, Audiophile Format Signature)

    private func leftTrackSection(
        showInlineRating: Bool,
        compactFormatBadge: Bool
    ) -> some View {
        let radio = appState.internetRadioPlayer
        let isRadioLive = !appState.isABXBlindSessionActive && radio.activeStation != nil && (radio.isPlaying || radio.isBuffering)
        return HStack(spacing: compactFormatBadge ? 10 : 12) {
            if appState.isABXBlindSessionActive {
                RoundedRectangle(cornerRadius: palette.coverRadius, style: .continuous)
                    .fill(palette.surface)
                    .frame(width: artworkSide, height: artworkSide)
                    .overlay(
                        Image(systemName: "ear.and.waveform")
                            .font(.title3)
                            .foregroundStyle(palette.playerAccent)
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text("Double-Blind ABX Session")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Text("Track title and format hidden during blind trials")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }
            } else if isRadioLive, let station = radio.activeStation {
                Button {
                    appState.openLiveInternetRadio()
                } label: {
                    RoundedRectangle(cornerRadius: palette.coverRadius, style: .continuous)
                        .fill(palette.playerAccent.opacity(0.14))
                        .frame(width: artworkSide, height: artworkSide)
                        .overlay(
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.title3)
                                .foregroundStyle(palette.playerAccent)
                        )
                }
                .buttonStyle(.plain)
                .help("Open Live Internet Radio")
                .accessibilityLabel("Open Live Internet Radio for \(station.name)")

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(radio.liveTitle.isEmpty ? station.name : radio.liveTitle)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        Text(radio.isBuffering ? "BUFFERING" : "LIVE")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(palette.playerAccent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(palette.playerAccent.opacity(0.12), in: Capsule())
                    }
                    Text(radio.liveArtist.isEmpty ? station.name : "\(radio.liveArtist) · \(station.name)")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }
            } else {
            if shows(.albumArt) {
                let artSide = artworkSide
                Button {
                    toggleNowPlaying()
                } label: {
                    StudioFramedArtwork(
                        style: appState.studioArtworkFrame,
                        size: artSide,
                        cleanCornerRadius: palette.coverRadius,
                        artworkPrimaryColor: appState.activeArtworkSeed?.primary
                    ) {
                        CachedArtworkView(
                            hash: appState.currentTrack?.artworkHash,
                            fallbackPath: appState.currentTrack?.filePath,
                            size: artSide,
                            cornerRadius: palette.coverRadius,
                            isRawFrameContent: true
                        )
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(appState.currentTrack == nil)
                .help(
                    appState.currentTrack == nil
                        ? "No track playing"
                        : (appState.isInNowPlaying ? "Close Now Playing (Esc)" : "Open Now Playing")
                )
                .accessibilityLabel(
                    appState.currentTrack.map {
                        appState.isInNowPlaying
                            ? "Close Now Playing for \($0.displayTitle)"
                            : "Open Now Playing for \($0.displayTitle)"
                    } ?? "No track artwork"
                )
                .contextMenu {
                    if let track = appState.currentTrack { SongPlacesMenu(track: track, appState: appState) }
                }
            }

            if let track = appState.currentTrack {
                let template = appState.studioWorkspace.transportMetadata
                let resolvedMeta = template.resolve(for: track, virtualTags: appState.virtualTags)
                let secondaryLine = (template == .default && resolvedMeta.line2.isEmpty)
                    ? artistAlbumLine(for: track)
                    : resolvedMeta.line2
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Button {
                            revealCurrentTrack()
                        } label: {
                            Text(resolvedMeta.line1)
                                .font(palette.resolvedCustomFonts.headings.isCustom ? palette.headingFont(size: 13) : .callout.weight(.medium))
                                .foregroundStyle(palette.ink)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .buttonStyle(.plain)
                        .layoutPriority(2)
                        .help("Go to Current Track (⌘L)")
                        .accessibilityLabel("Go to \(track.displayTitle) in library")
                        .accessibilityValue("\(resolvedMeta.line1). \(secondaryLine)")

                        Spacer(minLength: 4)

                        if shows(.love) && !compactFormatBadge {
                            Button {
                                let nextLoved = !track.isLoved
                                Task { await appState.setTrackLoved(trackID: track.id, isLoved: nextLoved) }
                            } label: {
                                Image(systemName: track.isLoved ? "heart.fill" : "heart")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(track.isLoved ? palette.playerAccent : palette.secondaryInk)
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                            .help(track.isLoved ? "Unlove Track" : "Love Track")
                            .accessibilityLabel(track.isLoved ? "Loved track" : "Love track")
                            .accessibilityValue(track.isLoved ? "Loved" : "Not loved")
                        }

                        if shows(.rating) && showInlineRating {
                            PlayerStarRatingControl(
                                rating: track.rating,
                                isSkippedInAutomation: track.isSkippedInAutomation,
                                starSize: 9
                            ) { newRating in
                                Task { await appState.setTrackRating(trackID: track.id, rating: newRating) }
                            }
                            .fixedSize()
                        }
                    }

                    let showTechBadge = !resolvedMeta.includesTechnicalBadge
                    let file = compactFormatBadge ? track.formatBadge : formatSignature(for: track)
                    let dr = (showTechBadge && shows(.measuredDR)) ? track.dynamicRangeDR.map { "DR\($0)" } : nil
                    let primaryFormat = showTechBadge ? [shows(.fileBadge) ? String(localized: "File · \(file)") : nil, dr].compactMap { $0 }.joined(separator: " · ") : ""
                    let secondaryFont: Font = palette.resolvedCustomFonts.body.isCustom ? palette.bodyFont(size: 12) : .subheadline
                    let techFont: Font = palette.resolvedCustomFonts.technical.isCustom ? palette.technicalFont(size: 11) : .caption.monospacedDigit()
                    // In a narrow bar the word "File" goes first, then everything but the format.
                    let formats = (showTechBadge && shows(.fileBadge)
                        ? [primaryFormat, [file, dr].compactMap { $0 }.joined(separator: " · "), track.formatBadge]
                        : [primaryFormat]).filter { !$0.isEmpty }
                    ViewThatFits(in: .horizontal) {
                        ForEach(formats.indices, id: \.self) { index in
                            HStack(spacing: 6) {
                                Text(secondaryLine)
                                    .font(secondaryFont)
                                    .foregroundStyle(palette.secondaryInk)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(minWidth: 96, alignment: .leading)

                                Spacer(minLength: 4)

                                Text(formats[index])
                                    .font(techFont)
                                    .foregroundStyle(palette.secondaryInk)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }

                        Text(secondaryLine)
                            .font(secondaryFont)
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .contextMenu { SongPlacesMenu(track: track, appState: appState) }
            } else {
                Text("Not Playing")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
            }
            }
        }
    }

    // MARK: - Center Section

    private var hasActiveStatusChips: Bool {
        appState.stopAfterCurrent
            || appState.stopAfterCurrentAlbum
            || appState.stopAfterTrackID != nil
            || appState.isNeedleDropActive
            || appState.sleepTimer.isActive
            || appState.isPlaybackSpeedAltered
            || appState.abLoop.pointASeconds != nil
            || appState.abLoop.pointBSeconds != nil
    }

    private func centerTransportSection(centerWidth: CGFloat, showStatusChips: Bool) -> some View {
        let chipSlotWidth = max(0, (centerWidth - 224) / 2 - 4)
        return VStack(spacing: 4) {
            transportControlButtons
                .frame(maxWidth: .infinity, alignment: .center)
                .overlay(alignment: .trailing) {
                    if showStatusChips && chipSlotWidth >= 46 {
                        transportStatusChips
                            .frame(maxWidth: chipSlotWidth, alignment: .trailing)
                            .clipped()
                    }
                }

            TransportTimelineView(
                progress: appState.playbackProgress,
                isIdle: appState.currentTrack == nil || isRadioLive || appState.isABXBlindSessionActive,
                fallbackDurationSeconds: appState.currentTrack?.effectiveDurationSeconds ?? 0,
                cueMarkers: cueMarkers,
                abLoop: appState.abLoop
            ) { targetSeconds in
                appState.seek(to: targetSeconds)
            }
        }
        .padding(.top, 7)
        .padding(.bottom, 5)
    }

    private var transportControlButtons: some View {
        HStack(spacing: 12) {
            if shows(.shuffleRepeat) {
                Button {
                    cycleShuffleMode()
                } label: {
                    Image(systemName: appState.shuffleMode == .albums ? "shuffle.circle" : "shuffle")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(appState.shuffleMode == .off ? palette.secondaryInk : palette.playerAccent)
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(TransportIconButtonStyle())
                .help(shuffleHelpText)
                .accessibilityLabel("Shuffle")
                .accessibilityValue(shuffleAccessibilityValue)
            }

            Button {
                Task { await appState.previousTrack() }
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(skipDisabled ? palette.tertiaryInk : palette.ink)
                    .frame(width: 26, height: 24)
            }
            .buttonStyle(TransportIconButtonStyle())
            .disabled(skipDisabled)
            .help("Previous Track")
            .accessibilityLabel("Previous track")

            let isRadioPlaying = !appState.isABXBlindSessionActive && appState.internetRadioPlayer.activeStation != nil && (appState.internetRadioPlayer.isPlaying || appState.internetRadioPlayer.isBuffering)
            let isEmptyUnplayable = !isRadioPlaying && appState.currentTrack == nil && appState.queueTrackIDs.isEmpty && appState.shouldShowEmptyLibrary
            Button {
                if isRadioPlaying {
                    appState.stopInternetRadio()
                } else {
                    appState.togglePlayPause()
                }
            } label: {
                Group {
                    if isActivelyLoading && showLoadingSpinner {
                        ProgressView()
                            .controlSize(.small)
                    } else if isRadioPlaying {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(palette.playerAccent)
                    } else {
                        Image(systemName: appState.playbackStatus == .playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(isEmptyUnplayable ? palette.tertiaryInk : palette.ink)
                    }
                }
                .frame(width: 32, height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(TransportIconButtonStyle())
            .disabled(isEmptyUnplayable)
            .help(isRadioPlaying ? String(localized: "Stop Internet Radio") : (isEmptyUnplayable ? String(localized: "Add music to play") : playPauseHelpText))
            .accessibilityLabel(isRadioPlaying ? String(localized: "Stop Internet Radio") : (isEmptyUnplayable ? String(localized: "Add music to play") : playPauseAccessibilityLabel))
            .accessibilityValue(isRadioPlaying ? String(localized: "Live") : playPauseAccessibilityValue)
            .contextMenu {
                Button("Stop Now") {
                    if isRadioPlaying {
                        appState.stopInternetRadio()
                    } else {
                        Task { await appState.handleStop() }
                    }
                }
                .disabled(appState.playbackStatus == .stopped && !isRadioPlaying)
                Toggle("Stop After Current Track", isOn: $appState.stopAfterCurrent)
                    .disabled(appState.currentTrack == nil)
                Toggle("Stop After Current Album", isOn: $appState.stopAfterCurrentAlbum)
                    .disabled(appState.currentTrack == nil)
                Button("Fade Out (3s)") {
                    appState.fadeOutAndStop(seconds: 3.0)
                }
                .disabled(appState.playbackStatus != .playing && !isRadioLive)
                Divider()
                Menu("Sleep Timer") {
                    ForEach([15, 30, 45, 60], id: \.self) { minutes in
                        Button("\(minutes) Minutes") {
                            appState.playbackEngine.startSleepTimer(
                                minutes: Double(minutes),
                                fadeOutSeconds: sleepFadeSeconds
                            )
                        }
                    }
                    Divider()
                    Button("End of Current Track") {
                        appState.playbackEngine.setSleepTimerEndOfTrack(fadeOutSeconds: sleepFadeSeconds)
                    }
                    .disabled(isRadioLive)
                    Button("End of Current Album") {
                        appState.playbackEngine.setSleepTimerEndOfAlbum(fadeOutSeconds: sleepFadeSeconds)
                    }
                    .disabled(isRadioLive)
                    if appState.sleepTimer.isActive {
                        Divider()
                        Button("Cancel Sleep Timer", role: .destructive) {
                            appState.playbackEngine.cancelSleepTimer()
                        }
                    }
                }
                .disabled(appState.currentTrack == nil && !appState.sleepTimer.isActive && !isRadioLive)
            }

            Button {
                if isRadioPlaying {
                    appState.stopInternetRadio()
                } else {
                    Task { await appState.handleStop() }
                }
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle((appState.playbackStatus == .stopped && !isRadioPlaying) ? palette.tertiaryInk : palette.secondaryInk)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(TransportIconButtonStyle())
            .disabled(appState.playbackStatus == .stopped && !isRadioPlaying)
            .help("Stop Playback (Right-click for Stop After Track, Stop After Album, Fade Out)")
            .accessibilityLabel("Stop playback")
            .contextMenu {
                Button("Stop Now") {
                    if isRadioPlaying {
                        appState.stopInternetRadio()
                    } else {
                        Task { await appState.handleStop() }
                    }
                }
                .disabled(appState.playbackStatus == .stopped && !isRadioPlaying)
                Toggle("Stop After Current Track", isOn: $appState.stopAfterCurrent)
                    .disabled(appState.currentTrack == nil)
                Toggle("Stop After Current Album", isOn: $appState.stopAfterCurrentAlbum)
                    .disabled(appState.currentTrack == nil)
                Divider()
                Button("Fade Out (3s)") {
                    appState.fadeOutAndStop(seconds: 3.0)
                }
                .disabled(appState.playbackStatus != .playing && !isRadioLive)
            }

            Button {
                Task { await appState.nextTrack() }
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(skipDisabled ? palette.tertiaryInk : palette.ink)
                    .frame(width: 26, height: 24)
            }
            .buttonStyle(TransportIconButtonStyle())
            .disabled(skipDisabled)
            .help("Next Track")
            .accessibilityLabel("Next track")

            if shows(.shuffleRepeat) {
                Button {
                    cycleRepeatMode()
                } label: {
                    Image(systemName: appState.repeatMode == .one ? "repeat.1" : "repeat")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(appState.repeatMode == .off ? palette.secondaryInk : palette.playerAccent)
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(TransportIconButtonStyle())
                .help(repeatHelpText)
                .accessibilityLabel("Repeat")
                .accessibilityValue(repeatAccessibilityValue)
            }
        }
    }

    private var transportStatusChips: some View {
        HStack(spacing: 6) {
            if appState.stopAfterCurrent {
                Button {
                    appState.stopAfterCurrent = false
                } label: {
                    Text("Stop after")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(palette.accentText)
                        .lineLimit(1)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            palette.accentSoftFill,
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .help("Armed: Stop After Current Track. Click to cancel.")
                .accessibilityLabel("Cancel stop after current track")
            }

            if appState.stopAfterCurrentAlbum {
                Button {
                    appState.stopAfterCurrentAlbum = false
                } label: {
                    Text("Stop album")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(palette.accentText)
                        .lineLimit(1)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            palette.accentSoftFill,
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .help("Armed: Stop After Current Album. Click to cancel.")
                .accessibilityLabel("Cancel stop after current album")
            }

            if appState.stopAfterTrackID != nil {
                Button {
                    appState.stopAfterTrackID = nil
                } label: {
                    Text("Stop fence")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(SKTokens.braunSignalOrange)
                        .lineLimit(1)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            SKTokens.braunSignalOrange.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .help("Per-track queue stop fence armed. Click to clear.")
                .accessibilityLabel("Clear queue stop fence")
            }

            if appState.isNeedleDropActive {
                Button {
                    appState.stopNeedleDrop()
                } label: {
                    Text("Needle Drop")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.accentText)
                        .lineLimit(1)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            palette.accentSoftFill,
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .help("Needle Drop quick-audition active. Click to stop.")
                .accessibilityLabel("Stop Needle Drop quick-audition")
            }

            if appState.sleepTimer.isActive {
                Button {
                    togglePopover(.sleepTimer)
                } label: {
                    SleepTimerButtonLabel(
                        sleepTimer: appState.sleepTimer,
                        remainingSecondsProvider: { appState.playbackEngine.sleepTimerRemainingSeconds }
                    )
                }
                .buttonStyle(.plain)
                .help("Sleep Timer Active")
                .accessibilityLabel("Sleep Timer")
                .accessibilityValue(sleepTimerAccessibilitySummary)
                .popover(isPresented: popoverBinding(for: .sleepTimer), arrowEdge: popoverArrowEdge) {
                    sleepTimerPopover
                        .skThemedPresentation(appState: appState)
                }
            }

            if appState.isPlaybackSpeedAltered {
                Button {
                    togglePopover(.speed)
                } label: {
                    Text(appState.formattedPlaybackSpeedBadge)
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(palette.accentText)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            palette.accentSoftFill,
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .help("Playback Speed \(appState.formattedPlaybackSpeedBadge). Click to adjust or reset.")
                .accessibilityLabel("Playback speed \(appState.formattedPlaybackSpeedBadge)")
                .popover(isPresented: popoverBinding(for: .speed), arrowEdge: popoverArrowEdge) {
                    PlaybackSpeedPopoverView()
                        .environmentObject(appState)
                        .skThemedPresentation(appState: appState)
                }
            }

            if appState.abLoop.pointASeconds != nil || appState.abLoop.pointBSeconds != nil {
                Button {
                    appState.clearABLoop()
                } label: {
                    HStack(spacing: 3) {
                        Text(appState.abLoop.isActive ? "A-B" : "A…")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .foregroundStyle(palette.accentText)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        palette.accentSoftFill,
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .help(abLoopHelpText)
                .accessibilityLabel("Clear A-B loop")
            }
        }
    }

    // MARK: - Right Utility Section

    private func rightUtilitySection(
        compact: Bool,
        narrow: Bool,
        sideWidth: CGFloat,
        showingSleepChip: Bool,
        showingSpeedChip: Bool
    ) -> some View {
        HStack(spacing: compact ? 8 : 12) {
            if !compact {
                // 0. Practice & Named A–B Loops (100% Free)
                let hasLoopOrSaved = appState.abLoop.pointASeconds != nil
                    || appState.abLoop.pointBSeconds != nil
                Button {
                    appState.refreshPracticeLoopsForCurrentTrack()
                    togglePopover(.practice)
                } label: {
                    Text("A–B")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(hasLoopOrSaved ? palette.playerAccent : palette.secondaryInk)
                        .padding(.horizontal, 5)
                        .frame(height: 22)
                        .background(
                            hasLoopOrSaved ? palette.accentSoftFill : Color.clear,
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Practice & Named A–B Loops")
                .accessibilityLabel("Practice A–B Loops")
                .accessibilityValue(appState.abLoop.isActive ? "Active" : "\(appState.currentTrackPracticeLoops.count) saved")
                .popover(isPresented: popoverBinding(for: .practice), arrowEdge: popoverArrowEdge) {
                    StudioPracticePopover()
                        .environmentObject(appState)
                        .skThemedPresentation(appState: appState)
                }
            }

            // 1. Output (Merged Signal Path + Audio Device Picker — fixed slot so dot never shifts layout)
            let isPlaying = (appState.currentTrack != nil && appState.playbackStatus == .playing)
            let showSignalIndicator = isPlaying && !appState.isABXBlindSessionActive
            let spStyle = SignalQualityStyle.forBadge(showSignalIndicator ? appState.signalPath.badge : nil, accent: palette.playerAccent)
            let deviceIcon = appState.activeOutputDevice.map { PlayerIcons.symbol(for: $0.transportType) } ?? "hifispeaker"
            Button {
                appState.refreshAudioDevices()
                togglePopover(.output)
            } label: {
                HStack(spacing: 4) {
                    if shows(.signalPath) && !compact && sideWidth >= 400 {
                        let deviceName = appState.activeOutputDevice?.name ?? String(localized: "System")
                        ViewThatFits(in: .horizontal) {
                            Text("Output · \(deviceName)")
                                .font(.caption)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Text(deviceName)
                                .font(.caption)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .frame(maxWidth: min(170, sideWidth - 320), alignment: .trailing)
                    }
                    if shows(.signalPath) {
                        Circle()
                            .fill(spStyle.dotColor)
                            .frame(width: 6, height: 6)
                            .opacity(showSignalIndicator ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                    Image(systemName: deviceIcon)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(showSignalIndicator && appState.signalPath.isExclusiveMode ? palette.playerAccent : palette.secondaryInk)
                }
                .frame(height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(appState.isABXBlindSessionActive ? "Signal path hidden during Double-Blind ABX (⌥⌘O)" : "\(outputHelpText(style: spStyle, isPlaying: isPlaying)) (⌥⌘O)")
            .accessibilityLabel("Audio Output and AirPlay")
            .accessibilityValue(appState.activeOutputDevice?.name ?? String(localized: "System Default"))
            .popover(isPresented: popoverBinding(for: .output), arrowEdge: popoverArrowEdge) {
                AudioOutputPopoverView()
                    .skThemedPresentation(appState: appState)
            }

            if shows(.eq) && !narrow {
                // 2. EQ & Audio DSP + Isolated Fixed-Slot Vermilion Headroom Clipping Indicator
                let dspActive = appState.preferences.eqEnabled
                    || appState.effectiveHeadphoneProfileID(in: appState.preferences) != nil
                    || appState.effectiveCrossfeedPreset != .off
                    || appState.nightContourSettings.isEffectivelyActive
                HStack(spacing: 4) {
                    TransportClippingIndicatorView(
                        progress: appState.playbackProgress,
                        onOpen: { appState.openNightContourAndClipping() }
                    )

                    Button {
                        togglePopover(.eq)
                    } label: {
                        Image(systemName: "slider.vertical.3")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(dspActive ? palette.playerAccent : palette.secondaryInk)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .help("Equalizer & Effects (⇧⌘E)")
                    .accessibilityLabel("Equalizer and Effects")
                    .accessibilityValue(dspActive ? "Active" : "Bypassed")
                    .popover(isPresented: popoverBinding(for: .eq), arrowEdge: popoverArrowEdge) {
                        EQAndDSPView(isPopover: true) {
                            setActivePopover(nil)
                            appState.navigate(to: .eqAndDSP)
                        }
                        .skThemedPresentation(appState: appState)
                    }
                }
            }

            if shows(.queue) {
                // 3. Up Next Queue
                let upcomingCount = upcomingQueueCount
                Button {
                    togglePopover(.queue)
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(appState.queueTrackIDs.isEmpty ? palette.secondaryInk : palette.ink)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("Up Next (\(upcomingCount))")
                .accessibilityLabel("Up Next Queue")
                .accessibilityValue("\(countText(upcomingCount, "upcoming track"))")
                .popover(isPresented: popoverBinding(for: .queue), arrowEdge: popoverArrowEdge) {
                    QueuePopoverContent(
                        onOpenFullQueue: {
                            setActivePopover(nil)
                            appState.navigate(to: .playQueue)
                        }
                    )
                    .skThemedPresentation(appState: appState)
                }
            }

            // 4. Dedicated In-App Volume (Opus Spec §9.6; the slider locks only for DSD over PCM)
            if shows(.volume) {
                if narrow {
                    Button { togglePopover(.volume) } label: {
                        Image(systemName: appState.isMuted || appState.systemOutputSilence != nil ? "speaker.slash" : "speaker.wave.2")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(appState.isMuted ? palette.tertiaryInk
                                : (appState.systemOutputSilence == nil ? palette.secondaryInk : palette.cautionTextColor))
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("In-App Volume")
                    .accessibilityLabel("Volume")
                    .accessibilityValue(
                        AppVolumeFormatter.accessibilityValue(
                            for: appState.volume,
                            isMuted: appState.isMuted,
                            isVolumeLocked: appState.isVolumeLocked
                        )
                    )
                    .popover(isPresented: popoverBinding(for: .volume), arrowEdge: popoverArrowEdge) {
                        TransportAppVolumeControlView(sliderWidth: 112).padding(12)
                            .skThemedPresentation(appState: appState)
                    }
                } else {
                    TransportAppVolumeControlView(showReadout: false, sliderWidth: compact ? 68 : 84)
                }
            }

            // 5. Transport More Menu (Playback Speed, Bookmarks, Skip in Automation)
            let addBookmarkShortcutText = appState.shortcutAssignment(for: .addBookmark).combo.map { " (\($0.displayString))" } ?? ""
            let speedMenuBadge = appState.playbackSpeedBypassExplanation != nil
                ? "1× · " + String(localized: "Bypassed")
                : appState.formattedPlaybackSpeedBadge
            Menu {
                if narrow && shows(.eq) {
                    Button("Equalizer & Effects…") { setActivePopover(.eq) }
                }
                if let track = appState.currentTrack, !appState.isABXBlindSessionActive {
                    if compact && shows(.love) {
                        Button(track.isLoved ? "Unlove Track" : "Love Track") {
                            Task { await appState.setTrackLoved(trackID: track.id, isLoved: !track.isLoved) }
                        }
                    }
                    if shows(.rating) && (compact || sideWidth < 350) {
                        Menu("Rating") {
                            ForEach(0...10, id: \.self) { step in
                                Button(step == 0 ? String(localized: "Clear Rating") : shownNumber("%.1f ★", Double(step) / 2)) {
                                    Task { await appState.setTrackRating(trackID: track.id, rating: step * 10) }
                                }
                            }
                        }
                    }
                }
                if appState.abLoop.pointASeconds != nil || appState.abLoop.pointBSeconds != nil {
                    Button("Clear A–B Loop") { appState.clearABLoop() }
                }
                Button("Playback Speed… (\(speedMenuBadge))") {
                    setActivePopover(.speed, inOverflow: true)
                }
                Divider()
                Button("Add Bookmark\(addBookmarkShortcutText)") {
                    Task { _ = await appState.addBookmarkAtCurrentPosition() }
                }
                .disabled(appState.currentTrack == nil || isRadioLive)
                Button("Bookmarks… (\(appState.currentTrackBookmarks.count))") {
                    appState.refreshBookmarksForCurrentTrack()
                    setActivePopover(.bookmarks, inOverflow: true)
                }
                Button("Practice Loops… (\(appState.currentTrackPracticeLoops.count))") {
                    appState.refreshPracticeLoopsForCurrentTrack()
                    setActivePopover(.practice, inOverflow: true)
                }
                if let current = appState.currentTrack {
                    Divider()
                    Button(current.isSkippedInAutomation ? "Allow in Automation" : "Skip in Automation") {
                        Task {
                            await appState.setTrackSkippedInAutomation(
                                trackID: current.id,
                                isSkipped: !current.isSkippedInAutomation
                            )
                        }
                    }
                }
                Divider()
                Toggle("Stop After Current Track", isOn: $appState.stopAfterCurrent)
                    .disabled(appState.currentTrack == nil)
                Toggle("Stop After Current Album", isOn: $appState.stopAfterCurrentAlbum)
                    .disabled(appState.currentTrack == nil)
                Button("Fade Out (3s)") {
                    appState.fadeOutAndStop(seconds: 3.0)
                }
                .disabled(appState.playbackStatus != .playing && !isRadioLive)
                Divider()
                Button(appState.isNeedleDropActive ? "Stop Needle Drop" : "Needle Drop Audition (15s)") {
                    if appState.isNeedleDropActive {
                        appState.stopNeedleDrop()
                    } else {
                        Task { await appState.startNeedleDrop() }
                    }
                }
                .disabled(!appState.isNeedleDropActive && appState.shouldShowEmptyLibrary)
                Button("Annotated Folio… (\(appState.trackMarginalia.count))") {
                    appState.openAnnotatedFolio()
                }
                .disabled(appState.currentTrack == nil)
                Button("Sleep Timer…") {
                    setActivePopover(.sleepTimer, inOverflow: true)
                }
                .disabled(appState.currentTrack == nil && !appState.sleepTimer.isActive && !isRadioLive)
            } label: {
                Image(systemName: hasActiveStatusChips ? "ellipsis.circle.fill" : "ellipsis.circle")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(hasActiveStatusChips ? palette.playerAccent : palette.secondaryInk)
                    .frame(width: 22, height: 22)
            }
            .menuStyle(.button).buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More playback controls (Playback Speed, Bookmarks, Automation)")
            .accessibilityLabel("More playback controls")
            .popover(
                item: overflowPopoverBinding(
                    compact: compact,
                    narrow: narrow,
                    showingSleepChip: showingSleepChip,
                    showingSpeedChip: showingSpeedChip
                ),
                arrowEdge: popoverArrowEdge
            ) { popover in
                overflowPopoverContent(for: popover)
                    .skThemedPresentation(appState: appState)
            }
        }
    }

    @ViewBuilder
    private func overflowPopoverContent(for popover: ActiveTransportPopover) -> some View {
        switch popover {
        case .sleepTimer:
            sleepTimerPopover
        case .practice:
            StudioPracticePopover()
                .environmentObject(appState)
        case .eq:
            EQAndDSPView(isPopover: true) {
                setActivePopover(nil)
                appState.navigate(to: .eqAndDSP)
            }
        case .speed:
            PlaybackSpeedPopoverView()
                .environmentObject(appState)
        case .bookmarks:
            BookmarksPopoverView(onDismiss: { setActivePopover(nil) })
                .environmentObject(appState)
        case .folio:
            AnnotatedFolioView(onDismiss: { setActivePopover(nil) })
                .environmentObject(appState)
        case .autoDJ:
            AutoDJRulesPopoverView(onDismiss: { setActivePopover(nil) })
                .environmentObject(appState)
        case .output, .queue, .volume:
            EmptyView()
        }
    }

    // MARK: - Sleep Timer Popover

    private var sleepTimerPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Sleep Timer")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if appState.sleepTimer.isActive {
                    SleepTimerPopoverStatusText(
                        sleepTimer: appState.sleepTimer,
                        remainingSecondsProvider: { appState.playbackEngine.sleepTimerRemainingSeconds }
                    )
                }
            }

            Divider()

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                ForEach([15, 30, 45, 60], id: \.self) { minutes in
                    Button {
                        appState.playbackEngine.startSleepTimer(
                            minutes: Double(minutes),
                            fadeOutSeconds: sleepFadeSeconds
                        )
                    } label: {
                        Text("\(minutes) min")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.small)
                }
            }

            VStack(spacing: 6) {
                Button {
                    appState.playbackEngine.setSleepTimerEndOfTrack(fadeOutSeconds: sleepFadeSeconds)
                } label: {
                    HStack {
                        Text("End of Current Track")
                        Spacer()
                        if appState.sleepTimer.mode == .endOfTrack {
                            Image(systemName: "checkmark")
                                .foregroundStyle(palette.playerAccent)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
                .disabled(isRadioLive)

                Button {
                    appState.playbackEngine.setSleepTimerEndOfAlbum(fadeOutSeconds: sleepFadeSeconds)
                } label: {
                    HStack {
                        Text("End of Current Album")
                        Spacer()
                        if appState.sleepTimer.mode == .endOfAlbum {
                            Image(systemName: "checkmark")
                                .foregroundStyle(palette.playerAccent)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
                .disabled(isRadioLive)
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Fade-Out")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(shortTimeText(sleepFadeSeconds.rounded(), in: [.seconds]))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $sleepFadeSeconds, in: 1...30, step: 1)
                    .controlSize(.small)
                    .accessibilityLabel("Sleep timer fade-out duration")
                    .accessibilityValue("\(Int(clamped: sleepFadeSeconds.rounded())) seconds")
            }

            if appState.sleepTimer.isActive {
                Button(role: .destructive) {
                    appState.playbackEngine.cancelSleepTimer()
                } label: {
                    Text("Cancel Sleep Timer")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 244)
    }

    private var upcomingQueueCount: Int {
        let total = appState.queueTrackIDs.count
        guard total > 0 else { return 0 }
        if let cur = appState.queueCurrentIndex {
            return max(0, total - cur - 1)
        }
        return total
    }

    // MARK: - Helpers

    private func formatSignature(for track: Track) -> String {
        let fmt = track.formatBadge
        switch appState.signalPath.badge {
        case .bitPerfect:
            return "\(fmt) · " + String(localized: "Bit-perfect")
        case .lossless, .lossy, .unconfirmed:
            return fmt
        case .enhanced:
            return "\(fmt) · " + String(localized: "Processed")
        case .resampled:
            return "\(fmt) · " + String(localized: "Resampled")
        }
    }

    private func outputHelpText(style: SignalQualityStyle, isPlaying: Bool) -> String {
        let deviceName = appState.activeOutputDevice?.name ?? String(localized: "System Default")
        if isPlaying {
            return String(localized: "Output: \(deviceName) · Signal Path: \(style.label)")
        }
        return String(localized: "Audio Output: \(deviceName)")
    }

    private func revealCurrentTrack() {
        guard let track = appState.currentTrack else { return }
        appState.selectedTrackIDs = [track.id]
        NotificationCenter.default.post(
            name: Notification.Name("audio.sonokeep.revealCurrentTrack"),
            object: track.id,
            userInfo: [
                "trackID": track.id,
                "stateID": ObjectIdentifier(appState)
            ]
        )
    }

    private var abLoopHelpText: String {
        let aStr = appState.abLoop.pointASeconds.map { WaveformSeekbarView.formatTimestamp($0) } ?? String(localized: "Not set")
        let bStr = appState.abLoop.pointBSeconds.map { WaveformSeekbarView.formatTimestamp($0) } ?? String(localized: "Not set")
        return String(localized: "A-B Loop (A: \(aStr), B: \(bStr)). Click to clear.")
    }

    private func toggleNowPlaying() {
        guard appState.currentTrack != nil else { return }
        if appState.isInNowPlaying {
            appState.exitNowPlaying()
        } else {
            appState.enterNowPlaying()
        }
    }

    private func artistAlbumLine(for track: Track) -> String {
        let artist = track.artistDisplay.isEmpty ? String(localized: "Unknown Artist") : track.artistDisplay
        if track.album.isEmpty { return artist }
        return "\(artist) · \(track.album)"
    }

    private func cycleShuffleMode() {
        switch appState.shuffleMode {
        case .off: appState.shuffleMode = .tracks
        case .tracks: appState.shuffleMode = .albums
        case .albums: appState.shuffleMode = .off
        }
    }

    private func cycleRepeatMode() {
        switch appState.repeatMode {
        case .off: appState.repeatMode = .all
        case .all: appState.repeatMode = .one
        case .one: appState.repeatMode = .off
        }
    }

    private var shuffleHelpText: String {
        switch appState.shuffleMode {
        case .off: return String(localized: "Shuffle: Off")
        case .tracks: return String(localized: "Shuffle: Tracks")
        case .albums: return String(localized: "Shuffle: Albums")
        }
    }

    private var shuffleAccessibilityValue: String {
        switch appState.shuffleMode {
        case .off: return String(localized: "Off")
        case .tracks: return String(localized: "Shuffle Tracks")
        case .albums: return String(localized: "Shuffle Albums")
        }
    }

    private var repeatHelpText: String {
        switch appState.repeatMode {
        case .off: return String(localized: "Repeat: Off")
        case .all: return String(localized: "Repeat: All")
        case .one: return String(localized: "Repeat: Current Track")
        }
    }

    private var repeatAccessibilityValue: String {
        switch appState.repeatMode {
        case .off: return String(localized: "Off")
        case .all: return String(localized: "Repeat All")
        case .one: return String(localized: "Repeat One")
        }
    }

    private var sleepTimerAccessibilitySummary: String {
        switch appState.sleepTimer.mode {
        case .off: return String(localized: "Off")
        case .countdown:
            if let rem = appState.playbackEngine.sleepTimerRemainingSeconds {
                return WaveformSeekbarView.formatTimestamp(rem)
            }
            return String(localized: "Active")
        case .endOfTrack: return String(localized: "End of Track")
        case .endOfAlbum: return String(localized: "End of Album")
        }
    }

    private var playPauseHelpText: String {
        switch appState.playbackStatus {
        case .loading: return String(localized: "Loading Track")
        case .playing: return String(localized: "Pause")
        case .paused, .stopped: return String(localized: "Play")
        }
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
}

// MARK: - Tactile Borderless Transport Button Style

private struct TransportIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        TransportIconButtonBody(configuration: configuration)
    }

    private struct TransportIconButtonBody: View {
        @Environment(\.skPalette) private var palette
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered: Bool = false
        let configuration: Configuration

        var body: some View {
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                        .fill(backgroundColor)
                )
                .opacity(isEnabled && configuration.isPressed ? 0.78 : 1.0)
                .scaleEffect(!reduceMotion && isEnabled && configuration.isPressed ? 0.93 : 1.0)
                .contentShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: configuration.isPressed)
                .onHover { hovering in
                    isHovered = hovering
                }
        }

        private var backgroundColor: Color {
            guard isEnabled else { return .clear }
            if configuration.isPressed {
                return palette.ink.opacity(0.14)
            }
            if isHovered {
                return palette.ink.opacity(0.08)
            }
            return .clear
        }
    }
}

// MARK: - Isolated Fixed-Slot Clipping Indicator

private struct TransportClippingIndicatorView: View {
    @ObservedObject var progress: PlaybackProgressState
    let onOpen: () -> Void

    var body: some View {
        let isClipped = progress.clippingMetrics.isClipped
        Button(action: onOpen) {
            Circle()
                .fill(SKTokens.braunSignalOrange)
                .frame(width: 7, height: 7)
                .frame(width: 14, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isClipped ? 1 : 0)
        .disabled(!isClipped)
        .allowsHitTesting(isClipped)
        .accessibilityHidden(!isClipped)
        .help("EQ or other effects pushed \(progress.clippingMetrics.clippedSampleCount) samples above the digital maximum, which can sound harsh. Click to open DSP Lab.")
        .accessibilityLabel("Post-DSP clipping detected, open DSP Lab")
    }
}

// MARK: - Isolated 5Hz Playback Timeline Subview

private struct TransportTimelineView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @GestureState private var dragX: CGFloat?
    @State private var stripDrag = SeekDrag()
    @GestureState private var isStripDragged = false
    @State private var bands: [Float] = []
    @State private var reason: String?
    private var style: StudioSeekbarStyle { state.studioWorkspace.seekbarStyle }
    @Environment(\.scenePhase) private var phase
    private var observing: Bool {
        style == .miniSpectrum && !reduceMotion && state.playbackStatus == .playing
            && phase == .active && !state.signalPath.isDoPActive
    }

    @ObservedObject var progress: PlaybackProgressState
    @Environment(\.skPalette) private var palette
    let isIdle: Bool
    let fallbackDurationSeconds: Double
    let cueMarkers: [Double]
    let abLoop: ABLoopState
    let onSeek: (Double) -> Void

    @AppStorage("transport.showRemainingTime") private var showRemainingTime: Bool = false

    private var effectiveDuration: Double {
        if progress.durationSeconds > 0 { return progress.durationSeconds }
        return fallbackDurationSeconds
    }

    private var waveformHeight: CGFloat {
        state.studioWorkspace.transportHeight == .compact ? 16 : 24
    }

    // The sign and the longest possible time are measured with the actual label font.
    private func timeLabel(_ value: String, alignment: Alignment) -> some View {
        let safeCurrent = progress.currentTimeSeconds.isFinite ? max(0, progress.currentTimeSeconds) : 0
        let safeDuration = effectiveDuration.isFinite ? max(0, effectiveDuration) : 0
        let maxTime = max(safeDuration, safeCurrent)
        let longest = (safeDuration > 0 || maxTime >= 3600)
            ? WaveformSeekbarView.formatTimestamp(maxTime)
            : "00:00"
        return Text("-\(longest)")
            .hidden()
            .overlay(alignment: alignment) { Text(value) }
            .font(.caption.monospacedDigit())
            .foregroundStyle(palette.secondaryInk)
            .fixedSize()
    }

    private var trailingTimestampText: String {
        guard effectiveDuration.isFinite && effectiveDuration > 0 else {
            return "--:--"
        }
        if showRemainingTime {
            let safeCurrent = progress.currentTimeSeconds.isFinite ? max(0, progress.currentTimeSeconds) : 0
            let remaining = max(0, effectiveDuration - safeCurrent)
            return "-\(WaveformSeekbarView.formatTimestamp(remaining))"
        }
        return WaveformSeekbarView.formatTimestamp(effectiveDuration)
    }

    var body: some View {
        HStack(spacing: 8) {
            timeLabel(WaveformSeekbarView.formatTimestamp(progress.currentTimeSeconds), alignment: .trailing)
                .opacity(isIdle ? 0 : 1)
                .accessibilityHidden(isIdle)

            let envelope = progress.spectralWaveformEnvelope
            WaveformSeekbarView(
                peaks: style == .waveformBar ? (envelope?.peaks ?? progress.currentWaveform) : [],
                rms: envelope?.rms ?? [],
                spectralBins: envelope?.spectralBins,
                presentation: state.studioAppearance.waveformPresentation,
                archivalPreset: state.studioAppearance.waveformInkPreset,
                style: style, spectrum: bands,
                songID: state.currentTrack?.id,
                currentTime: progress.currentTimeSeconds,
                duration: effectiveDuration,
                cueMarkerProgresses: cueMarkers,
                bookmarks: state.currentTrackBookmarks,
                marginalia: state.trackMarginalia,
                abLoop: abLoop,
                onSeek: onSeek,
                onSelectBookmark: { bm in
                    Task { await state.jumpToBookmark(bm) }
                },
                onSelectMarginalia: { item in
                    state.seek(to: item.timestampSeconds)
                    if let pageIdx = item.bookletPageIndex, let track = state.currentTrack {
                        _ = DigitalBookletWindowController.open(
                            for: track,
                            appState: state,
                            jumpingToPDFPageIndex: pageIdx
                        )
                    }
                },
                onOpenAnnotatedFolio: {
                    state.openAnnotatedFolio()
                }
            )
            .tint(palette.playerAccent)
            .modifier(TelemetrySubscription(active: observing, interval: 1.0 / 15) { frame in
                reason = frame.unavailableReason
                bands = frame.isAvailable ? frame.spectrum24 : []
            })
            .help(style == .miniSpectrum ? (reduceMotion ? String(localized: "Spectrum paused for Reduce Motion") : reason ?? String(localized: "Live Mini-Spectrum")) : style.displayName)
            .frame(height: waveformHeight)
            .simultaneousGesture(DragGesture(minimumDistance: 0).updating($dragX) { value, position, _ in
                position = value.location.x
            })
            .overlay {
                if effectiveDuration.isFinite && effectiveDuration > 0 {
                    GeometryReader { proxy in
                        let width = proxy.size.width
                        let pixel = SKTokens.hairlineWidth(displayScale: displayScale)
                        let safeCurrent = progress.currentTimeSeconds.isFinite ? max(0, progress.currentTimeSeconds) : 0
                        let timeX = width * CGFloat(min(1, max(0, safeCurrent / effectiveDuration)))
                        let rawX = dragX ?? timeX
                        let x = min(max(0, width - pixel), max(0, (rawX / pixel).rounded() * pixel))
                        // SpectralWaveformPrint already draws its own full-depth pixel.
                        let measured = style == .waveformBar && !(envelope?.peaks ?? progress.currentWaveform).isEmpty
                        ZStack(alignment: .topLeading) {
                            if !measured && dragX == nil {
                                Rectangle().fill(palette.ink)
                                    .frame(width: pixel, height: proxy.size.height)
                                    .offset(x: x)
                            }
                            Rectangle().fill(palette.ink)
                                .frame(width: 5 * pixel, height: 2 * pixel)
                                .offset(x: min(max(0, width - 5 * pixel), max(0, x - 2 * pixel)))
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .frame(height: state.studioWorkspace.transportHeight == .compact ? 22 : 32)
            .contentShape(Rectangle())
            .background {
                // Only the exposed padding accepts this gesture. The original surface
                // retains bookmark hit testing, its drag loupe and a single seek on release.
                GeometryReader { proxy in
                    Color.clear.contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .updating($isStripDragged) { _, isDragged, _ in isDragged = true }
                            .onChanged { _ in stripDrag.move(in: state.currentTrack?.id) }
                            .onEnded { value in
                                defer { stripDrag.end() }
                                guard stripDrag.isMeant(for: state.currentTrack?.id) else { return }
                                guard effectiveDuration.isFinite, effectiveDuration > 0, proxy.size.width > 0 else { return }
                                // Ignore drags aborted well outside the timeline strip vertically.
                                guard abs(value.location.y - proxy.size.height * 0.5) <= 64 else { return }
                                let fraction = min(1, max(0, value.location.x / proxy.size.width))
                                onSeek(Double(fraction) * effectiveDuration)
                            })
                        .onChange(of: isStripDragged) { _, isDragged in
                            if !isDragged { stripDrag.end() }
                        }
                }
            }
            .opacity(isIdle ? 0.35 : 1.0)
            .disabled(isIdle)
            .allowsHitTesting(!isIdle)
            .accessibilityHidden(isIdle)

            Button {
                showRemainingTime.toggle()
            } label: {
                timeLabel(trailingTimestampText, alignment: .leading)
            }
            .buttonStyle(.plain)
            .opacity(isIdle ? 0 : 1)
            .disabled(isIdle)
            .allowsHitTesting(!isIdle)
            .accessibilityHidden(isIdle)
            .help("Click to toggle remaining vs total duration")
            .accessibilityLabel(showRemainingTime ? "Remaining time" : "Total duration")
            .accessibilityValue(trailingTimestampText)
        }
    }
}

// MARK: - Up Next Queue Popover (Selection + Double-Click / Return to Play, Delete to Remove)

private struct QueuePopoverContent: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    let onOpenFullQueue: () -> Void

    @State private var selectedIndex: Int?
    @State private var confirmClearQueue = false
    @FocusState private var isQueueListFocused: Bool

    private var upcomingCount: Int {
        let total = appState.queueTrackIDs.count
        guard total > 0 else { return 0 }
        if let cur = appState.queueCurrentIndex {
            return max(0, total - cur - 1)
        }
        return total
    }

    var body: some View {
        let totalCount = appState.queueTrackIDs.count
        let startIdx = max(0, appState.queueCurrentIndex ?? 0)
        let visibleIndices = totalCount > 0 ? Array(startIdx..<min(totalCount, startIdx + 30)) : []

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Up Next")
                    .font(.subheadline.weight(.semibold))
                Text("(\(upcomingCount))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                AutoDJHeaderControl()

                Button("Full Queue", action: onOpenFullQueue)
                    .buttonStyle(.textLink)
                    .font(.caption)

                Button("Clear", role: .destructive) {
                    if totalCount > 1 {
                        confirmClearQueue = true
                    } else {
                        appState.clearQueue()
                    }
                }
                .controlSize(.small)
                .disabled(totalCount == 0)
            }

            Divider()

            if visibleIndices.isEmpty {
                Text("Queue is empty.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(visibleIndices, id: \.self) { idx in
                                queuePopoverRow(idx: idx, totalCount: totalCount)
                                Divider()
                            }
                        }
                    }
                    .frame(maxHeight: 260)
                    .focusable()
                    .focused($isQueueListFocused)
                    .focusEffectDisabledIfAvailable()
                    .onAppear {
                        isQueueListFocused = true
                    }
                    .onChange(of: selectedIndex) { _, newIdx in
                        if let newIdx {
                            proxy.scrollTo(newIdx, anchor: .center)
                        }
                    }
                    .onKeyPressIfAvailable(.downArrow) {
                        if let next = SKKeyboardNavigation.stepQueueSelection(
                            current: selectedIndex,
                            visibleIndices: visibleIndices,
                            delta: 1
                        ) {
                            selectedIndex = next
                            return .handled
                        }
                        return .ignored
                    }
                    .onKeyPressIfAvailable(.upArrow) {
                        if let next = SKKeyboardNavigation.stepQueueSelection(
                            current: selectedIndex,
                            visibleIndices: visibleIndices,
                            delta: -1
                        ) {
                            selectedIndex = next
                            return .handled
                        }
                        return .ignored
                    }
                    .onKeyPressIfAvailable(.return) {
                        if let idx = selectedIndex, appState.queueTrackIDs.indices.contains(idx) {
                            Task { await appState.jumpToQueueIndex(idx) }
                            return .handled
                        }
                        return .ignored
                    }
                    .onDeleteCommand {
                        if let idx = selectedIndex, appState.queueTrackIDs.indices.contains(idx) {
                            appState.removeQueueItem(at: idx)
                            let remaining = appState.queueTrackIDs.count
                            selectedIndex = remaining == 0 ? nil : min(idx, remaining - 1)
                        }
                    }
                }

                if totalCount > startIdx + visibleIndices.count {
                    Text("+ \(totalCount - (startIdx + visibleIndices.count)) more in queue")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .padding(12)
        .frame(width: 320)
        .background(palette.background)
        .confirmationDialog(
            "Clear Queue?",
            isPresented: $confirmClearQueue,
            titleVisibility: .visible
        ) {
            Button("Clear Queue", role: .destructive) {
                appState.clearQueue()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all \(totalCount) queued tracks from Up Next.")
        }
    }

    /// The selection stays on its song when one above it goes. Otherwise Delete would take the wrong one next.
    private func remove(at idx: Int) {
        appState.removeQueueItem(at: idx)
        if let selected = selectedIndex { selectedIndex = selected == idx ? nil : selected > idx ? selected - 1 : selected }
    }

    @ViewBuilder
    private func queuePopoverRow(idx: Int, totalCount: Int) -> some View {
        let tid = appState.queueTrackIDs[idx]
        let track = appState.queuedTrack(for: tid)
        let isCurrent = appState.queuePlayingIndex == idx
        let isSelected = selectedIndex == idx
        let rowBackground: Color = isSelected
            ? palette.selectionBackground
            : (isCurrent ? palette.accentSoftFill : Color.clear)

        HStack(spacing: 8) {
            if isCurrent {
                Image(systemName: appState.playbackStatus == .playing ? "speaker.wave.2.fill" : "pause.fill")
                    .font(.caption2)
                    .foregroundStyle(palette.playerAccent)
                    .frame(width: 18)
            } else {
                Text("\(idx + 1)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
                    .frame(width: 18, alignment: .trailing)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(track?.displayTitle ?? String(localized: "Unknown Track"))
                    .font(.caption.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? palette.accentText : palette.ink)
                    .lineLimit(1)
                if let artist = track?.artistDisplay, !artist.isEmpty {
                    Text(artist)
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }
            }

            Spacer()

            if let track {
                if appState.stopAfterTrackID == track.id {
                    Text("STOP")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(SKTokens.braunSignalOrange)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(SKTokens.braunSignalOrange.opacity(0.14), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                }
                Text(WaveformSeekbarView.formatTimestamp(track.effectiveDurationSeconds))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
            }

            Button {
                remove(at: idx)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryInk)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Remove from Queue")
            .accessibilityLabel("Remove \(track?.displayTitle ?? "track") from queue")
        }
        .id(idx)
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(
            rowBackground,
            in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            isQueueListFocused = true
            selectedIndex = idx
            if NSApp.currentEvent?.clickCount == 2 {
                Task { await appState.jumpToQueueIndex(idx) }
            }
        }
        .contextMenu {
            Button("Play Now") {
                Task { await appState.jumpToQueueIndex(idx) }
            }
            if idx > 0 {
                Button("Move Up") {
                    appState.moveQueueItems(from: IndexSet(integer: idx), to: idx - 1)
                    selectedIndex = idx - 1
                }
            }
            if idx + 1 < totalCount {
                Button("Move Down") {
                    appState.moveQueueItems(from: IndexSet(integer: idx), to: idx + 2)
                    selectedIndex = idx + 1
                }
            }
            Divider()
            if let track {
                Button(appState.stopAfterTrackID == track.id ? "Clear Stop After This Track" : "Stop After This Track") {
                    appState.toggleStopAfterTrack(track.id)
                }
                Divider()
                SongPlacesMenu(track: track, appState: appState)
                Divider()
            }
            Button("Remove from Queue", role: .destructive) {
                remove(at: idx)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(track?.displayTitle ?? String(localized: "Unknown Track")), \(track?.artistDisplay ?? "")")
        .accessibilityValue(isCurrent ? "Now playing" : "Position \(idx + 1)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: "Play Track") {
            Task { await appState.jumpToQueueIndex(idx) }
        }
        .accessibilityAction(named: "Move Up") {
            if idx > 0 {
                appState.moveQueueItems(from: IndexSet(integer: idx), to: idx - 1)
                selectedIndex = idx - 1
            }
        }
        .accessibilityAction(named: "Move Down") {
            if idx + 1 < totalCount {
                appState.moveQueueItems(from: IndexSet(integer: idx), to: idx + 2)
                selectedIndex = idx + 1
            }
        }
        .accessibilityAction(named: "Remove from Queue") {
            remove(at: idx)
        }
    }
}

// MARK: - Sleep Timer Labels (Zero Idle Timers When Off)

/// Anchored to the sleep timer's `targetDate` so the transport badge only wakes at minute
/// transitions while > 60 s remain (60x fewer wakeups than 1 Hz polling) and steps at 1 s
/// boundaries during the final minute (`2m -> 60s -> 59s -> ... -> 0s`).
internal struct SleepTimerTickSchedule: TimelineSchedule, Sendable {
    let targetDate: Date
    static let boundarySettleSeconds: TimeInterval = 0.05

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
        Entries(current: startDate, targetDate: targetDate, lowFrequency: mode == .lowFrequency)
    }

    struct Entries: Sequence, IteratorProtocol {
        var current: Date?
        let targetDate: Date
        let lowFrequency: Bool

        mutating func next() -> Date? {
            guard let date = current else { return nil }
            current = SleepTimerTickSchedule.nextTick(after: date, targetDate: targetDate, lowFrequency: lowFrequency)
            return date
        }
    }

    internal static func nextTick(after date: Date, targetDate: Date, lowFrequency: Bool = false) -> Date? {
        let rem = targetDate.timeIntervalSince(date)
        guard rem > 0 else { return nil }
        if lowFrequency || rem > 60.0 {
            let minutes = max(1, Int(ceil(rem / 60.0)))
            let nextBoundary = Double(minutes - 1) * 60.0
            if nextBoundary <= 0 {
                return targetDate
            }
            let nextRem = nextBoundary - boundarySettleSeconds
            return targetDate.addingTimeInterval(-nextRem)
        }
        let nextRem = max(0.0, floor(rem + boundarySettleSeconds - 1e-6) - boundarySettleSeconds)
        return targetDate.addingTimeInterval(-nextRem)
    }
}

private struct SleepTimerButtonLabel: View {
    @Environment(\.skPalette) private var palette
    @State private var windowVisible: Bool = true
    let sleepTimer: SleepTimerState
    let remainingSecondsProvider: () -> Double?

    var body: some View {
        Group {
            if sleepTimer.mode == .countdown, windowVisible {
                if let targetDate = sleepTimer.targetDate {
                    TimelineView(SleepTimerTickSchedule(targetDate: targetDate)) { _ in
                        labelContent(countdownText: formattedCountdown(remainingSecondsProvider()))
                    }
                } else {
                    TimelineView(.periodic(from: .now, by: 1.0)) { _ in
                        labelContent(countdownText: formattedCountdown(remainingSecondsProvider()))
                    }
                }
            } else if sleepTimer.mode == .countdown {
                labelContent(countdownText: formattedCountdown(remainingSecondsProvider()))
            } else {
                labelContent(countdownText: staticModeLabel)
            }
        }
        .background(ListeningWindowVisibility(visible: $windowVisible).allowsHitTesting(false))
    }

    private func labelContent(countdownText: String?) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "moon.zzz.fill")
                .font(.caption)
                .foregroundStyle(palette.playerAccent)

            if let text = countdownText {
                Text(text)
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(palette.accentText)
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(palette.accentSoftFill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .frame(height: 20)
        .contentShape(Rectangle())
    }

    private var staticModeLabel: String? {
        switch sleepTimer.mode {
        case .off, .countdown: return nil
        case .endOfTrack: return String(localized: "Trk")
        case .endOfAlbum: return String(localized: "Alb")
        }
    }

    private func formattedCountdown(_ remaining: Double?) -> String? {
        guard let rem = remaining else { return nil }
        if rem < 60 {
            return shortTimeText(rem.rounded(), in: [.seconds])
        }
        return shortTimeText(ceil(rem / 60) * 60, in: [.minutes])
    }
}

private struct SleepTimerPopoverStatusText: View {
    @Environment(\.skPalette) private var palette
    let sleepTimer: SleepTimerState
    let remainingSecondsProvider: () -> Double?

    var body: some View {
        if sleepTimer.mode == .countdown {
            TimelineView(.periodic(from: .now, by: 1.0)) { _ in
                Text(remainingSecondsProvider().map { WaveformSeekbarView.formatTimestamp($0) } ?? String(localized: "Active"))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.accentText)
            }
        } else {
            Text(sleepTimer.mode == .endOfTrack ? "End of Track" : "End of Album")
                .font(.caption)
                .foregroundStyle(palette.accentText)
        }
    }
}

// MARK: - Compact Monochrome 5-Star Rating Control

internal struct PlayerStarRatingControl: View {
    let rating: Int // 0...100 where 10 = half star, 20 = 1 star
    var isSkippedInAutomation: Bool = false
    var starSize: CGFloat = 10
    var takesKeyboardByItself = true
    let onRate: (Int) -> Void

    var body: some View {
        HalfStarRatingControl(
            rating: rating,
            isSkippedInAutomation: isSkippedInAutomation,
            starSize: starSize,
            takesKeyboardByItself: takesKeyboardByItself,
            onRate: onRate
        )
    }
}

extension AppState {
    func waveformCueMarkers() -> [Double] {
        guard let track = currentTrack,
              track.cueStartSeconds == nil,
              track.effectiveDurationSeconds > 0 else {
            return []
        }
        let duration = track.effectiveDurationSeconds
        let path = track.filePath
        var starts: [Double] = []
        // Reads two fields of each song. Copying whole songs held up every "next song" in a large library.
        SharedTrackValues.forEach(in: allTracks) { song in
            if let start = song.pointee.cueStartSeconds, song.pointee.filePath == path { starts.append(start) }
        }
        guard starts.count > 1 else {
            return []
        }
        starts.sort()
        return starts
            .dropFirst()
            .map { $0 / duration }
            .filter { $0 > 0.005 && $0 < 0.995 }
    }
}
