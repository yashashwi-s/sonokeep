import AppKit
import SwiftUI
import SonoKeepAudio
import SonoKeepCore

/// The library stays mounted, retaining its split views, selection, scroll anchors and tab.
struct TheaterModeView: View {
    var embedded: Bool = false
    var capturedFrame: AudioTelemetryFrame? = nil
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var p
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = true
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered = false
    @State private var sleeveHovered = false
    @FocusState private var sleeveFocused: Bool
    @State private var showSignalPath = false
    @State private var scrubbing = false
    @State private var chrome = true
    @State private var lastInput = Date()
    @State private var pausedSync = false
    @State private var sleeve: NSImage?
    @State private var loadedSleeveHash: String?
    @State private var showPracticePopover = false
    @FocusState private var focused: Bool
    private var listening: StudioListeningPreferences { state.studioListening }
    private var stageStyle: StudioStageStyle { state.studioAppearance.stageStyle }
    /// The radio is heard instead of the song that was paused for it.
    private var track: Track? { state.isRadioPlayingInMenuBar ? nil : state.currentTrack }
    private var shownTitle: String {
        if let track { return track.displayTitle }
        let radio = state.internetRadioPlayer
        guard state.isRadioPlayingInMenuBar, let station = radio.activeStation else { return String(localized: "Not Playing") }
        return radio.liveTitle.isEmpty ? station.name : radio.liveTitle
    }
    private var shownArtist: String {
        if let track { return track.artistDisplay }
        guard state.isRadioPlayingInMenuBar else { return "SonoKeep" }
        let artist = state.internetRadioPlayer.liveArtist
        return artist.isEmpty ? String(localized: "Live Radio") : artist
    }
    private var show: Bool { chrome || hovered || focused || sleeveFocused || showSignalPath || scrubbing || showPracticePopover || voiceOver }
    private var stageVisible: Bool {
        embedded ? (visible && !state.theaterPresented && !state.showsMusicWorkspace) : visible
    }
    private var stageBackdropColor: Color {
        if listening.theaterStage == .albumStage, listening.theaterBackdrop != .solid {
            return p.resolved?.transportBackground.color ?? p.background
        }
        return p.background
    }
    private func wake() {
        lastInput = Date()
        chrome = true
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                stageBackdropColor
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: stageBackdropColor)
                stage(geo.size)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, 50)
                    .padding(.bottom, embedded ? 16 : (state.studioDraft == nil ? 82 : 124))
                VStack(spacing: 0) {
                    header(compact: geo.size.width < 760).onHover { hovered = $0 }.focusSection()
                    Spacer()
                    if !embedded {
                        VStack(spacing: 0) {
                            transport
                            if state.studioDraft != nil { StudioPassPreviewBar() }
                        }.onHover { hovered = $0 }.focusSection()
                    }
                }
                .focused($focused)
                .tint(p.playerAccent)
                .opacity(embedded || show ? 1 : 0).allowsHitTesting(embedded || show)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: show)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .foregroundStyle(p.ink)
            .background {
                if !embedded {
                    TheaterWindow(native: listening.theaterUseNativeFullScreen, visible: $visible) { event in
                        wake()
                        if event.type == .scrollWheel, listening.theaterStage == .lyricsCinema,
                           state.studioAppearance.lyricsTreatment == .standard { pausedSync = true }
                        guard event.type == .keyDown, !(event.window?.firstResponder is NSTextView) else { return false }
                        if event.keyCode == 53 { state.toggleTheater(); return true }
                        if event.keyCode == 49 && !focused && !sleeveFocused && !showSignalPath && !showPracticePopover && event.modifierFlags.intersection([.command,.option,.control]).isEmpty {
                            state.togglePlayPause()
                            return true
                        }
                        return false
                    }
                } else {
                    ListeningWindowVisibility(visible: $visible).allowsHitTesting(false)
                }
            }
            .onExitCommand {
                if embedded { state.closeEmbeddedTheater() }
            }
        }
        .onContinuousHover { if case .active = $0 { wake() } }
        .task(id: lastInput) {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            chrome = false
        }
        .onChange(of: track?.id) { pausedSync = false }
        // Also when the cover of the playing song is changed or found meanwhile, for example in another window.
        .task(id: [track?.id.uuidString, track?.artworkHash]) {
            guard let track, let hash = track.artworkHash, !hash.isEmpty else {
                sleeve = nil
                loadedSleeveHash = nil
                return
            }
            if hash == loadedSleeveHash && sleeve != nil {
                return
            }
            let image = await state.artworkCache.loadThumbnail(hash: hash, maxPixelSize: 1400, database: state.database, fallbackFilePath: track.filePath)
            guard !Task.isCancelled else { return }
            sleeve = image
            loadedSleeveHash = image != nil ? hash : nil
        }
    }

    private func header(compact: Bool) -> some View {
        HStack(spacing: compact ? 8 : 12) {
            if embedded {
                // Tab bar already supplies the tab close affordance when multiple tabs exist;
                // only show an explicit Close button when Theater is the sole tab.
                if state.tabs.count <= 1 {
                    Button {
                        state.closeEmbeddedTheater()
                    } label: {
                        Label("Close Theater", systemImage: "xmark")
                            .labelStyle(.titleAndIcon)
                    }
                    .fixedSize()
                }
                Button {
                    state.expandEmbeddedTheaterToWindow()
                } label: {
                    if compact {
                        Label("Full Window", systemImage: "arrow.up.left.and.arrow.down.right")
                            .labelStyle(.iconOnly)
                    } else {
                        Label("Full Window", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                }
                .help("Expand Theater Mode to full window")
                .accessibilityLabel("Expand Theater Mode to full window")
            } else {
                Button("Exit Theater", systemImage: "arrow.down.right.and.arrow.up.left") { state.toggleTheater() }
            }
            Spacer(minLength: 4)
            if let sideLabel = state.activeAlbumSessionSideLabel {
                TheaterAlbumSessionPillView(
                    sideLabel: sideLabel,
                    progress: state.playbackProgress,
                    onEnd: { Task { _ = await state.endAlbumSession() } }
                )
            }
            Picker("Stage", selection: state.listeningBinding(\.theaterStage, theater: true)) {
                ForEach(StudioTheaterStage.allCases) { Text($0.displayName).tag($0) }
            }.labelsHidden().fixedSize()
            if listening.theaterStage == .albumStage {
                ListeningRoomPicker(title: "Album Stage Style", key: \.stageStyle)
                    .labelsHidden().frame(maxWidth: compact ? 108 : 200)
                Picker("Backdrop", selection: state.listeningBinding(\.theaterBackdrop, theater: true)) {
                    ForEach(StudioTheaterBackdrop.allCases) { Text($0.displayName).tag($0) }
                }.labelsHidden().fixedSize()
            } else if listening.theaterStage == .lyricsCinema {
                ListeningRoomPicker(title: "Lyrics Typography", key: \.lyricsTreatment)
                    .labelsHidden().frame(maxWidth: compact ? 108 : 200)
            }
        }
        .padding(.horizontal, compact ? 12 : 22)
        .frame(height: compact ? 40 : 48)
        .background(p.surface)
    }

    @ViewBuilder private func stage(_ size: CGSize) -> some View {
        let height = size.height - (embedded ? 66 : (state.studioDraft == nil ? 132 : 174))
        switch listening.theaterStage {
        case .albumStage:
            albumStageComposition(size: size, availableHeight: max(120, height))
        case .lyricsCinema, .linerNotes:
            HStack(spacing: 38) {
                VStack(spacing: 16) {
                    cover(min(size.width * 0.27, max(80, height - 180)))
                    credits(alignment: .center, titleLines: 2)
                    if listening.theaterStage == .linerNotes, let track {
                        Text([track.composerDisplay, track.genreDisplay, track.year.map(String.init) ?? ""]
                            .filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(p.secondaryInk)
                    }
                }.frame(width: size.width * 0.3)
                Divider()
                if listening.theaterStage == .lyricsCinema {
                    if state.studioAppearance.lyricsTreatment == .libretto {
                        LibrettoView(progress: state.playbackProgress, paused: $pausedSync)
                    } else {
                        CinemaLyrics(progress: state.playbackProgress, paused: $pausedSync)
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            Text("Local Album Notes").font(.largeTitle.bold())
                            if let track { InspectorAlbumNotesSection(theater: true, track: track) }
                            Divider()
                            StudioUpNext()
                        }.padding()
                    }
                }
            }.padding(.horizontal, 32).padding(.vertical, 12)
        case .hifiConsole:
            HStack(spacing: 32) {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 16) { cover(76); credits(alignment: .leading, titleLines: 2) }
                    TheaterMeters(visible: stageVisible, capturedFrame: capturedFrame)
                }.frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 10) {
                    Text("File").font(.headline)
                    Text(state.signalPath.sourceSummary.isEmpty ? track.map { PlayerIcons.compactFormatSummary(for: $0) } ?? String(localized: "No file") : state.signalPath.sourceSummary)
                    Text("Output").font(.headline)
                    Text(state.activeOutputDevice?.name ?? String(localized: "System Output"))
                    if !state.signalPath.outputSummary.isEmpty { Text(state.signalPath.outputSummary) }
                    Divider()
                    SignalPathPopoverView(embedded: true)
                }.padding(20).frame(width: min(330, size.width * 0.37))
                    .background(p.surface, in: RoundedRectangle(cornerRadius: 16))
            }.padding(26)
        }
    }

    @ViewBuilder private func albumStageComposition(size: CGSize, availableHeight: CGFloat) -> some View {
        switch stageStyle {
        case .standard:
            let measure = max(120, size.width - 48)
            let reserve = 192 + 4 * (textSize.bodyFontSize - 13)
            if availableHeight < 480, size.width >= 540 {
                let side = max(96, min(measure * 0.42, availableHeight - 16))
                HStack(spacing: 16) {
                    cover(side)
                    albumReadout
                }
                .frame(maxWidth: min(860, measure))
            } else {
                let side = min(measure, size.height * 0.58, max(120, availableHeight - reserve))
                let columnWidth = max(side, min(measure, 320))
                VStack(alignment: .leading, spacing: 16) {
                    cover(side)
                    albumReadout
                }
                .frame(width: columnWidth, alignment: .leading)
            }

        case .editorialSplit:
            editorialSplitStage(size: size, availableHeight: availableHeight)

        case .vinylStage:
            vinylStage(size: size, availableHeight: availableHeight)

        case .minimalistPrint:
            minimalistPrintStage(size: size, availableHeight: availableHeight)

        case .reelToReel:
            OpenReelStage(available: CGSize(width: size.width, height: availableHeight), visible: stageVisible) { side in
                cover(side)
            } credits: {
                credits
            }

        case .cassetteDeck:
            CassetteDeckStage(
                available: CGSize(width: size.width, height: availableHeight),
                visible: stageVisible,
                capturedFrame: capturedFrame
            ) { side in
                cover(side)
            } credits: {
                credits
            }

        case .jogDisc:
            JogDiscStage(
                available: CGSize(width: size.width, height: availableHeight),
                visible: stageVisible,
                capturedFrame: capturedFrame,
                onSeek: { state.seek(to: $0) }
            ) { side in
                cover(side)
            } credits: {
                credits
            }
        }
    }

    @ViewBuilder private func editorialSplitStage(size: CGSize, availableHeight: CGFloat) -> some View {
        let px = SKTokens.hairlineWidth(displayScale: displayScale, increaseContrast: contrast == .increased)
        let isHorizontal = size.width >= 760
        let specText = resolvedAudioSpecLine

        let titleFont: Font = p.resolved?.typography == .editorialSerif
            ? .system(size: isHorizontal ? 38 : 28, weight: .semibold, design: .serif)
            : .system(size: isHorizontal ? 38 : 28, weight: .semibold)
        let titleTracking: CGFloat = p.resolved?.typography == .editorialSerif ? 0 : -0.35

        let metadataColumn = VStack(alignment: .leading, spacing: 8) {
            Text(shownTitle)
                .font(titleFont)
                .tracking(titleTracking)
                .foregroundStyle(p.ink)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)

            Text(shownArtist)
                .font(.system(size: isHorizontal ? 20 : 18, weight: .medium))
                .foregroundStyle(p.playerAccent)
                .lineLimit(2)

            if let album = track?.album, !album.isEmpty {
                Text(album)
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(p.secondaryInk)
                    .lineLimit(2)
            }

            if !specText.isEmpty {
                Rectangle()
                    .fill(p.hairline)
                    .frame(height: px)
                    .padding(.vertical, 16)

                signalPathLine
            }
        }
        .frame(maxWidth: 390, alignment: .leading)

        if isHorizontal {
            let usableW = max(320, size.width - 80 - 36)
            let artSide = min(560, usableW * 0.54, max(140, availableHeight - 24))
            HStack(alignment: .center, spacing: 36) {
                cover(artSide)
                metadataColumn
            }
            .padding(40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let artSide = min(380, max(120, size.width - 64), max(120, availableHeight - 200))
            VStack(alignment: .leading, spacing: 20) {
                cover(artSide)
                    .frame(maxWidth: .infinity, alignment: .center)
                metadataColumn
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func vinylStage(size: CGSize, availableHeight: CGFloat) -> some View {
        let maxByHeight = max(180, (availableHeight - 104) * 1.58)
        let stageW = min(780, max(180, size.width - 64), maxByHeight)

        return VStack(spacing: 16) {
            StudioVinylStageArtwork(
                stageWidth: stageW,
                isPlaying: state.playbackStatus == .playing,
                artworkPrimaryColor: state.activeArtworkSeed?.primary,
                accentColor: p.resolved?.accent.fill,
                labelTitle: track?.album.isEmpty == false ? (track?.album ?? "") : (track?.displayTitle ?? ""),
                labelSubtitle: track?.artistDisplay ?? "",
                isWindowVisible: stageVisible
            ) {
                rawSleeveContent(slotSize: stageW / 1.58)
            }
            .overlay(alignment: .topLeading) {
                if let track { sleeveTurn(track) }
            }
            .onHover { sleeveHovered = $0 }

            VStack(spacing: 4) {
                Text(shownTitle)
                    .font(p.resolved?.typography == .editorialSerif
                          ? .system(size: 24, weight: .semibold, design: .serif)
                          : .system(size: 24, weight: .semibold))
                    .foregroundStyle(p.ink)
                    .lineLimit(1)
                Text(shownArtist)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(p.playerAccent)
                    .lineLimit(1)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: stageW)
        }
        .padding(.horizontal, 24)
    }

    private func minimalistPrintStage(size: CGSize, availableHeight: CGFloat) -> some View {
        let px = SKTokens.hairlineWidth(displayScale: displayScale, increaseContrast: contrast == .increased)
        let stripMinH: CGFloat = 64
        let artSide = min(660, max(96, size.width - 64), max(96, availableHeight - stripMinH - 20))
        let specText = resolvedAudioSpecLine

        return VStack(spacing: 0) {
            cover(artSide)

            VStack(spacing: 0) {
                Rectangle()
                    .fill(p.hairline)
                    .frame(height: px)

                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 16) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(shownTitle)
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(p.ink)
                                .lineLimit(1)
                            Text(shownArtist)
                                .font(.system(size: 15, weight: .regular))
                                .foregroundStyle(p.secondaryInk)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 12)
                        if !specText.isEmpty {
                            Text(specText)
                                .font(.system(size: 12, weight: .regular, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(p.secondaryInk)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(shownTitle)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(p.ink)
                            .lineLimit(1)
                        Text(shownArtist)
                            .font(.system(size: 15, weight: .regular))
                            .foregroundStyle(p.secondaryInk)
                            .lineLimit(1)
                        if !specText.isEmpty {
                            Text(specText)
                                .font(.system(size: 12, weight: .regular, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(p.secondaryInk)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(minHeight: stripMinH)
                .background(p.surface)
            }
            .frame(width: artSide)
        }
        .padding(.horizontal, 24)
    }

    private var resolvedAudioSpecLine: String {
        guard let track else { return "" }
        var parts: [String] = []
        let fmt = track.format.displayName
        if !fmt.isEmpty { parts.append(fmt) }
        if track.format.isDSD {
            let rate = SonoKeepFormatters.sampleRate(track.sampleRate, isDSD: true)
            if !rate.isEmpty { parts.append(rate) }
        } else {
            if let bitDepth = track.storedBitDepth {
                parts.append("\(bitDepth)-bit")
            }
            if track.sampleRate > 0 {
                let khz = Double(track.sampleRate) / 1000.0
                let formatted = khz.truncatingRemainder(dividingBy: 1) == 0
                    ? "\(Int(khz)) kHz"
                    : shownNumber("%.1f kHz", khz)
                parts.append(formatted)
            }
        }
        if let dr = track.dynamicRangeDR {
            parts.append("DR\(dr)")
        }
        return parts.joined(separator: " · ")
    }

    private var albumReadout: some View {
        let template = state.studioWorkspace.transportMetadata
        let metadata = track.map { template.resolve(for: $0, virtualTags: state.virtualTags) }
        let title = template.preset == .custom && template.line1Tokens.isEmpty ? "" : metadata?.line1 ?? shownTitle
        let byline = metadata?.line2 ?? shownArtist
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if !title.isEmpty {
                    Text(title)
                        .font(p.headingFont(size: textSize.bodyFontSize + 19))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !byline.isEmpty {
                    Text(byline)
                        .font(p.bodyFont(size: textSize.bodyFontSize + 5))
                        .foregroundStyle(p.secondaryInk)
                        .lineLimit(1)
                }
            }
            seekBar
            signalPathLine
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var signalPathLine: some View {
        let detail = resolvedAudioSpecLine
        let warning = (state.signalPath.isResampling || state.signalPath.badge == .resampled) ? String(localized: "Resampled") + " · " : ""
        let summary = warning + (detail.isEmpty ? String(localized: "Signal Path") : detail)
        return Button { showSignalPath.toggle() } label: {
            Text(summary)
                .font(p.technicalFont(size: textSize.bodyFontSize))
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(p.secondaryInk)
                .frame(minHeight: 24, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Signal Path")
        .accessibilityLabel("Signal Path")
        .accessibilityValue(summary)
        .popover(isPresented: $showSignalPath) {
            SignalPathPopoverView()
                .environmentObject(state)
                .skThemedPresentation(appState: state)
        }
    }

    private var credits: some View { credits(alignment: .center) }

    private func credits(alignment: HorizontalAlignment, titleLines: Int = 1) -> some View {
        VStack(alignment: alignment, spacing: 4) {
            Text(shownTitle).font(.system(size: titleLines > 1 ? 24 : 28, weight: .bold))
                .lineLimit(titleLines).multilineTextAlignment(alignment == .leading ? .leading : .center).help(track == nil ? "" : shownTitle)
            Text(shownArtist).font(.title3.weight(.medium)).foregroundStyle(p.playerAccent)
            if let album = track?.album { Text(album).font(.body).foregroundStyle(p.secondaryInk) }
        }.lineLimit(1)
    }

    @ViewBuilder private func rawSleeveContent(slotSize: CGFloat) -> some View {
        if let sleeve {
            Image(nsImage: sleeve)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                p.surface
                Image(systemName: "music.note")
                    .font(.system(size: max(18, slotSize * 0.22)))
                    .foregroundStyle(p.secondaryInk)
            }
        }
    }

    private func cover(_ size: CGFloat) -> some View {
        StudioFramedArtwork(
            style: state.studioArtworkFrame,
            size: size,
            cleanCornerRadius: p.coverRadius,
            artworkPrimaryColor: state.activeArtworkSeed?.primary
        ) {
            rawSleeveContent(slotSize: size)
        }
        .overlay(alignment: .topTrailing) {
            if listening.theaterStage == .albumStage, let track { sleeveTurn(track) }
        }
        .onHover { sleeveHovered = $0 }
    }

    private func sleeveTurn(_ track: Track) -> some View {
        ReverseSleeveButton(track: track)
            .focused($sleeveFocused)
            .opacity(sleeveHovered || sleeveFocused || voiceOver ? 1 : 0)
    }

    private var seekBar: some View {
        NowPlayingScrubBarView(progress: state.playbackProgress, songID: state.currentTrack?.id, fallbackDurationSeconds: track?.effectiveDurationSeconds ?? 0,
                               onSeek: { state.seek(to: $0) }, editingChanged: { scrubbing = $0 })
            // Quiet like in the mini player: this is the place of the song that waits, not of the radio.
            .opacity(state.isRadioPlayingInMenuBar ? 0.35 : 1)
            .disabled(state.isRadioPlayingInMenuBar)
            .accessibilityHidden(state.isRadioPlayingInMenuBar)
    }

    private var transport: some View {
        HStack(spacing: 20) {
            StudioTransport()
            if listening.theaterStage != .albumStage || stageStyle != .standard {
                seekBar
            }
            let hasLoopOrSaved = state.abLoop.pointASeconds != nil || state.abLoop.pointBSeconds != nil
            Button {
                state.refreshPracticeLoopsForCurrentTrack()
                showPracticePopover.toggle()
            } label: {
                Text("A–B")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(hasLoopOrSaved ? p.playerAccent : p.secondaryInk)
                    .padding(.horizontal, 6)
                    .frame(height: 26)
                    .background(
                        hasLoopOrSaved ? p.accentSoftFill : Color.clear,
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Practice & Named A–B Loops")
            .accessibilityLabel("Practice and A–B Loops")
            .popover(isPresented: $showPracticePopover, arrowEdge: .top) {
                StudioPracticePopover()
                    .environmentObject(state)
                    .skThemedPresentation(appState: state)
            }
        }.padding(.horizontal, 26).frame(maxWidth: 740).frame(height: 70)
            .background(p.surface, in: RoundedRectangle(cornerRadius: 18)).padding(.bottom, 10)

    }
}

private struct TheaterAlbumSessionPillView: View {
    let sideLabel: String
    @ObservedObject var progress: PlaybackProgressState
    let onEnd: () -> Void
    @Environment(\.skPalette) private var p
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let remText = progress.albumSessionSideRemainingSeconds.map { String(localized: " · \(HeardInFullIndexEntry.formatDuration($0)) left") } ?? ""
        HStack(spacing: 6) {
            Text(sideLabel + remText)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(p.secondaryInk)
                .lineLimit(1)
            Button("End", action: onEnd)
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(p.playerAccent)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(p.background, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(p.hairline, lineWidth: SKTokens.hairlineWidth(displayScale: displayScale, increaseContrast: contrast == .increased))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Album Session \(sideLabel)\(remText)")
    }
}

struct StudioTransport: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var p
    var compact = false

    private var liveRadio: Bool {
        let radio = state.internetRadioPlayer
        return !state.isABXBlindSessionActive && radio.activeStation != nil && (radio.isPlaying || radio.isBuffering)
    }

    private var skipDisabled: Bool {
        state.currentTrack == nil || liveRadio || state.isABXBlindSessionActive
    }

    private var isEmptyUnplayable: Bool {
        !liveRadio && !state.isABXBlindSessionActive
            && state.currentTrack == nil && state.queueTrackIDs.isEmpty && state.shouldShowEmptyLibrary
    }

    var body: some View {
        HStack(spacing: compact ? 10 : 20) {
            if !compact {
                Button("Previous", systemImage: "backward.fill") { Task { await state.previousTrack() } }
                    .foregroundStyle(skipDisabled ? p.tertiaryInk : p.ink)
                    .disabled(skipDisabled)
            }
            let playing = state.playbackStatus == .playing
            Button(
                liveRadio ? "Stop Internet Radio" : (playing ? "Pause" : "Play"),
                systemImage: liveRadio ? "stop.fill" : (playing ? "pause.fill" : "play.fill")
            ) {
                if liveRadio {
                    state.stopInternetRadio()
                } else {
                    state.togglePlayPause()
                }
            }
            .font(.title2)
            .foregroundStyle(isEmptyUnplayable ? p.tertiaryInk : p.playerAccent)
            .disabled(isEmptyUnplayable)
            Button("Next", systemImage: "forward.fill") { Task { await state.nextTrack() } }
                .foregroundStyle(skipDisabled ? p.tertiaryInk : p.ink)
                .disabled(skipDisabled)
        }.labelStyle(.iconOnly).buttonStyle(.plain).font(.title3)
    }
}

struct StudioUpNext: View {
    @EnvironmentObject private var state: AppState
    var body: some View {
        let start = min(state.queueTrackIDs.count, (state.queueCurrentIndex ?? -1) + 1)
        LazyVStack(alignment: .leading, spacing: 10) {
            Text("Up Next").font(.headline)
            if start == state.queueTrackIDs.count { Text("Queue is empty").foregroundStyle(.secondary) }
            ForEach(start..<state.queueTrackIDs.count, id: \.self) { index in
                Button(state.queuedTrack(for: state.queueTrackIDs[index])?.displayTitle ?? String(localized: "Track \(index + 1)")) {
                    Task { await state.jumpToQueueIndex(index) }
                }.buttonStyle(.plain).lineLimit(1)
            }
        }
    }
}

private struct CinemaLyrics: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var progress: PlaybackProgressState
    @Binding var paused: Bool
    @State private var lines: [SyncedLyricLine] = []
    @State private var plain: String?
    @State private var autoResumeTask: Task<Void, Never>?

    private var adjustedTime: Double {
        max(0.0, progress.currentTimeSeconds + state.lyricsSyncOffsetSeconds)
    }

    private func show(_ lyrics: LyricsData) {
        plain = lyrics.plainText
        lines = NowPlayingLyricsEngine.parseSyncedLRC(lyrics.syncedLRC ?? "")
    }

    private func renderedLineText(_ line: SyncedLyricLine, isActive: Bool) -> Text {
        let baseWeight: Font.Weight = isActive ? .bold : .regular
        guard isActive, !line.words.isEmpty else {
            return Text(line.text.isEmpty ? "…" : line.text)
                .font(.system(size: 26, weight: baseWeight))
                .foregroundStyle(isActive ? p.ink : p.secondaryInk)
        }
        let now = adjustedTime + 0.04
        return line.words.reduce(Text("")) { acc, word in
            let sung = word.timestampSeconds <= now
            return acc + Text(word.text)
                .font(.system(size: 26, weight: sung ? .bold : .medium))
                .foregroundStyle(sung ? p.ink : p.secondaryInk.opacity(0.65))
        }
    }

    var body: some View {
        let active = NowPlayingLyricsEngine.activeLineIndex(in: lines, at: adjustedTime)
        ScrollViewReader { proxy in
            VStack(alignment: .leading) {
                if lines.isEmpty {
                    if let plain, !plain.isEmpty {
                        ScrollView { Text(plain).font(.title).lineSpacing(9).textSelection(.enabled) }
                    } else if state.songWithShownLyrics?.hasLyrics != true { // Otherwise they are being read.
                        Text("No lyrics for this track").font(.title)
                        Button("Album Stage") { state.listeningBinding(\.theaterStage, theater: true).wrappedValue = .albumStage }
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            ForEach(lines.indices, id: \.self) { i in
                                Button {
                                    paused = false
                                    autoResumeTask?.cancel()
                                    state.seek(to: max(0.0, lines[i].timestampSeconds - state.lyricsSyncOffsetSeconds))
                                } label: {
                                    renderedLineText(lines[i], isActive: i == active)
                                        .multilineTextAlignment(.leading).padding(.leading, 16)
                                        .overlay(alignment: .leading) { if i == active { Capsule().fill(p.playerAccent).frame(width: 4) } }
                                }.buttonStyle(.plain).id(i)
                            }
                        }.padding(.vertical, 24)
                    }.simultaneousGesture(DragGesture().onChanged { _ in
                        paused = true
                        autoResumeTask?.cancel()
                        autoResumeTask = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 3_500_000_000)
                            guard !Task.isCancelled else { return }
                            paused = false
                        }
                    })
                    .onChange(of: active, initial: true) { _, index in
                        if !paused, let index { withAnimation(reduceMotion ? nil : .easeOut) { proxy.scrollTo(index, anchor: .center) } }
                    }
                    HStack(spacing: 10) {
                        LyricsSyncOffsetNudgeBar()
                            .fixedSize()
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        if paused {
                            Button("Resume Sync") {
                                paused = false
                                autoResumeTask?.cancel()
                                if let active { proxy.scrollTo(active, anchor: .center) }
                            }
                        }
                    }
                }
            }.frame(maxWidth: 770, alignment: .leading)
        }
        .onChange(of: state.songWithShownLyrics?.id, initial: true) { _, _ in
            paused = false
            autoResumeTask?.cancel()
            let song = state.songWithShownLyrics
            show(LyricsData(plainText: song?.lyricsPlain, syncedLRC: song?.lyricsSyncedLRC))
        }
        .task(id: state.shownLyricsKey) {
            let lyrics = await state.lyricsOfShownSong()
            if !Task.isCancelled { show(lyrics) }
        }
        .onDisappear {
            autoResumeTask?.cancel()
            autoResumeTask = nil
        }
    }
}

private struct TheaterMeters: View {
    let visible: Bool
    let capturedFrame: AudioTelemetryFrame?
    var body: some View {
        AnalyticalMetersView(visible: visible, compact: false, capturedFrame: capturedFrame)
    }
}

/// Scope keyboard handling and visibility to the presenting window, including secondary library windows.
internal struct TheaterWindow: NSViewRepresentable {
    let native: Bool
    @Binding var visible: Bool
    let input: (NSEvent) -> Bool
    func makeNSView(context: Context) -> Host {
        let view = Host()
        view.owner = self
        return view
    }
    func updateNSView(_ view: Host, context: Context) { view.owner = self }
    static func dismantleNSView(_ view: Host, coordinator: ()) { view.restore() }

    final class Host: NSView {
        var owner: TheaterWindow!
        weak var host: NSWindow?
        weak var responder: NSResponder?
        var toolbar = false
        var title = NSWindow.TitleVisibility.visible
        var transparent = false
        var entered = false
        nonisolated(unsafe) var monitor: Any?
        nonisolated(unsafe) var removeMonitorForTesting: ((Any) -> Void)?

        deinit {
            NotificationCenter.default.removeObserver(self)
            if let monitor {
                if let removeMonitorForTesting {
                    removeMonitorForTesting(monitor)
                } else {
                    NSEvent.removeMonitor(monitor)
                }
            }
        }

        override func viewDidMoveToWindow() {
            guard let window, host == nil else { return }
            host = window
            responder = window.firstResponder
            toolbar = window.toolbar?.isVisible ?? false
            title = window.titleVisibility
            transparent = window.titlebarAppearsTransparent
            window.makeFirstResponder(nil)
            window.toolbar?.isVisible = false
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            entered = owner.native && !window.styleMask.contains(.fullScreen)
            if entered { window.toggleFullScreen(nil) }
            NotificationCenter.default.addObserver(self, selector: #selector(checkVisibility), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            DispatchQueue.main.async { [weak self] in self?.checkVisibility() }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel, .leftMouseDown]) { [weak self] event in
                guard let self, let host = self.host, event.window === host, host.attachedSheet == nil else { return event }
                return self.owner.input(event) ? nil : event
            }
        }
        @objc func checkVisibility() { owner.visible = host?.occlusionState.contains(.visible) == true }
        func restore() {
            NotificationCenter.default.removeObserver(self)
            if let monitor {
                if let removeMonitorForTesting {
                    removeMonitorForTesting(monitor)
                } else {
                    NSEvent.removeMonitor(monitor)
                }
                self.monitor = nil
            }
            guard let host else {
                entered = false
                return
            }
            self.host = nil
            let shouldExitFullScreen = entered
            entered = false
            if shouldExitFullScreen && host.styleMask.contains(.fullScreen) { host.toggleFullScreen(nil) }
            host.titleVisibility = title
            host.titlebarAppearsTransparent = transparent
            host.toolbar?.isVisible = toolbar
            if let responder { host.makeFirstResponder(responder) }
            self.responder = nil
        }
    }
}
