import SwiftUI
import UIKit
import SonoKeepCore

/// Keeps the legacy initializer while resolving Studio styling only for the player surface.
public struct NowPlayingView: View {
    @ObservedObject public var controller: MobilePlaybackController
    public var style: NowPlayingStyle
    public var onDismiss: (() -> Void)?
    public var onEditTags: ((Track) -> Void)?

    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.colorScheme) private var scheme
    private let selectedPanel: Binding<IPadNowPlayingPanel?>?

    public init(
        controller: MobilePlaybackController,
        style: NowPlayingStyle = .standard,
        onDismiss: (() -> Void)? = nil,
        onEditTags: ((Track) -> Void)? = nil,
        panel: Binding<IPadNowPlayingPanel?>? = nil
    ) {
        self.controller = controller
        self.style = style
        self.onDismiss = onDismiss
        self.onEditTags = onEditTags
        self.selectedPanel = panel
    }

    public var body: some View {
        let settings = playerSettings
        let theme = MobileStageTheme(settings: settings, dark: scheme == .dark, seed: controller.artworkSeed,
                                     flags: palette.studio.accessibility)
        NowPlayingStage(controller: controller, theme: theme, skin: settings.playerSkin,
                        stage: settings.listening.mobileStage, stageStyle: settings.look.stageStyle,
                        selectedPanel: selectedPanel,
                        onDismiss: onDismiss, onEditTags: onEditTags)
            .musicHost()
    }

    private var playerSettings: MobileStudioSettings {
        guard studio.playback == nil else { return studio.value }
        var settings = studio.value
        settings.look = palette.look
        settings.listening.mobileStage = StudioMobileStage(legacy: style)
        settings.playerSkin = StudioMobilePlayerSkin(legacyStage: settings.listening.mobileStage)
        return settings
    }
}

private struct NowPlayingStage: View {
    @ObservedObject var controller: MobilePlaybackController
    let theme: MobileStageTheme
    let skin: StudioMobilePlayerSkin
    let stage: StudioMobileStage
    let stageStyle: StudioStageStyle
    let selectedPanel: Binding<IPadNowPlayingPanel?>?
    let onDismiss: (() -> Void)?
    let onEditTags: ((Track) -> Void)?

    @Environment(\.dismiss) private var environmentDismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    @Environment(\.dynamicTypeSize) private var typeSize
    private var palette: MobileThemePalette { theme.palette }
    @Environment(\.nowPlayingLibrary) private var library
    @Environment(\.mobileStudio) private var studio
    @Environment(\.showsMusicWorkspace) private var showsMusicWorkspace
    @State private var showingSongMenuPage = false
    @State private var showingInstruments = false
    @State private var lyricsHidden = false
    @State private var localPanel: IPadNowPlayingPanel?
    private var panel: Binding<IPadNowPlayingPanel?> { selectedPanel ?? $localPanel }
    private var showingLyrics: Bool { panel.wrappedValue == .lyrics || (stage == .lyrics && !lyricsHidden) }
    private func toggleLyrics() {
        if stage == .lyrics { lyricsHidden = showingLyrics; panel.wrappedValue = nil }
        else { panel.wrappedValue = showingLyrics ? nil : .lyrics }
    }
    private var showingQueue: Binding<Bool> {
        Binding(
            get: { panel.wrappedValue == .upNext || panel.wrappedValue == .savedQueues },
            set: { visible in
                if visible { panel.wrappedValue = .upNext }
                else { panel.wrappedValue = nil }
            }
        )
    }
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @State private var queueDetent: PresentationDetent = .medium
    @State private var pageHeight: CGFloat = 0
    private var queueOpening: PresentationDetent {
        QueueAndSavedQueuesSheet.openingHeight(page: pageHeight, largeText: typeSize.isAccessibilitySize)
    }
    @State private var syncSource: MobileTapToSyncLyricsSheet.Source?
    @State private var lyricCard: UIImage?
    @State private var reverseSleeve: GroupedAlbum?
    @State private var showingDrive = false
    @State private var showingLivingRoomDisplay = false
    @State private var showingPractice = false
    @State private var showingLinerNotes = false
    @State private var showingSignalPath = false
    @State private var feedback: ArtworkFeedback?
    @State private var showingEQSheet = false
    @State private var showingSleepTimerSheet = false
    @State private var jumpDestination: NowPlayingJumpDestination?
    @State private var isScrubbingActive = false

    private var showingLyricCard: Binding<Bool> {
        Binding(get: { lyricCard != nil }, set: { if !$0 { lyricCard = nil } })
    }

    private var isCovered: Bool {
        if lyricCard != nil || reverseSleeve != nil { return true }
        return showingInstruments || showingDrive || showingLivingRoomDisplay || showingPractice
            || showingLinerNotes || showingSignalPath || showingEQSheet || showingSleepTimerSheet
            || showingQueue.wrappedValue || syncSource != nil || jumpDestination != nil
            || showingSongMenuPage || showsMusicWorkspace
    }

    private enum NowPlayingJumpDestination: Identifiable {
        case album(String)
        case artist(String)

        var id: String {
            switch self {
            case .album(let id): return "album-\(id)"
            case .artist(let key): return "artist-\(key)"
            }
        }
    }

    private func jumpToAlbum(for track: Track) {
        guard let library else { return }
        guard let album = library.album(containing: track.id) else {
            // As for the artist: a song from a server, for example.
            feedback = ArtworkFeedback(text: String(localized: "Album not found in library."), symbol: "square.stack")
            return
        }
        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        jumpDestination = .album(album.id)
    }

    private func jumpToArtist(for track: Track) {
        guard let library else { return }
        let primaryArtist = track.artists.first ?? track.artistDisplay
        let trackArtistKey = AlbumGrouper.normalizeGroupingToken(primaryArtist)
        if !trackArtistKey.isEmpty, library.artists.contains(where: { $0.id == trackArtistKey }) {
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            jumpDestination = .artist(trackArtistKey)
            return
        }
        // As "Go to Artist" in the menu of a song.
        if case .artist(let key)? = SongPage.artistPage(of: track, in: library) {
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            jumpDestination = .artist(key)
            return
        }
        // A song from a server, for example. A tap without an answer looks broken.
        let name = MobileDesignTokens.artistDisplayName(for: track)
        feedback = ArtworkFeedback(text: String(localized: "No Artist Page for “\(name)”"), symbol: "music.mic")
    }

    private var activeRouteEQSettings: EQSettings {
        controller.activeEQSettings
    }

    private var activeRouteDSPAccessibilityValue: String {
        let settings = activeRouteEQSettings
        var activeParts: [String] = []
        if controller.stereoMatrixSettings.isEffectivelyActive { activeParts.append(String(localized: "Stereo matrix on")) }
        if controller.convolutionSettings.isEffectivelyActive { activeParts.append(String(localized: "Convolution on")) }
        if controller.nightContourSettings.isEffectivelyActive { activeParts.append(String(localized: "Equal-Loudness Contour")) }
        if controller.isEQBypassedForCompare {
            return (activeParts + [String(localized: "Equalizer bypassed")]).joined(separator: ", ")
        }
        if settings.isEnabled { activeParts.append(String(localized: "Equalizer on")) }
        if controller.toneConsoleSettings.isEffectivelyActive { activeParts.append(String(localized: "Tone Console")) }
        if settings.headphoneProfileID != nil { activeParts.append(String(localized: "Headphone profile on")) }
        if settings.crossfeedPreset != .off { activeParts.append(String(localized: "Crossfeed on")) }
        return activeParts.isEmpty ? String(localized: "Off") : activeParts.joined(separator: ", ")
    }

    var body: some View {
        ZStack {
            theme.background.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                if theme.oled { Rectangle().fill(palette.separator).frame(height: palette.hairlineWidth) }

                if let errorMessage = controller.lastPlaybackError, !errorMessage.isEmpty {
                    errorBanner(errorMessage)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 8)
                }

                NowPlayingSideBreakBanner(
                    sessionController: controller.albumSessionController,
                    palette: palette,
                    onContinue: {
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                        controller.albumSessionController.resumeAfterSideBreak(playback: controller)
                    }
                )
                .padding(.horizontal, 20)

                if let track = controller.currentTrack {
                    GeometryReader { space in
                        playerBody(track, size: space.size)
                    }
                } else {
                    ContentUnavailableView {
                        Label("Not Playing", systemImage: "music.note")
                    } description: {
                        Text("Select an album, playlist, or song to start listening.")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                pageHeight = height
                if !showingQueue.wrappedValue { queueDetent = queueOpening }
            }
        }
        .foregroundStyle(theme.ink)
        .tint(palette.playerAccent)
        .environment(\.mobileThemePalette, palette)
        .environment(\.colorScheme, theme.scheme)
        .interactiveDismissDisabled(isScrubbingActive)
        .scrollDisabled(isScrubbingActive) // for every page below: the disc and the timeline own the finger
        .onChange(of: stage) { _, _ in lyricsHidden = false; panel.wrappedValue = nil }
        .safeAreaInset(edge: .bottom, spacing: 0) { MobilePreviewBar() }
        .modifier(ShowsArtworkFeedback(feedback: $feedback))
        .sheet(item: $syncSource) { source in
            MobileTapToSyncLyricsSheet(controller: controller, source: source).mobileSheetTheme()
        }
        .sheet(isPresented: showingLyricCard) {
            if let lyricCard {
                LyricShareCardSheet(image: lyricCard).modifier(HoldsWindowLayout(isActive: true))
            }
        }
        .reverseSleeveSheet($reverseSleeve, store: library)
        .fullScreenCover(isPresented: $showingDrive) {
            MobileDriveModeView(controller: controller)
        }
        .fullScreenCover(isPresented: $showingLivingRoomDisplay) {
            MobileLivingRoomDisplayView(controller: controller)
        }
        .sheet(isPresented: $showingPractice) {
            MobileStudyPracticeSheet(controller: controller).mobileSheetTheme()
        }
        .sheet(isPresented: $showingLinerNotes) {
            NavigationStack {
                ScrollView {
                    if let track = controller.currentTrack { MobileLinerNotes(track: track).padding() }
                }
                .navigationTitle("Liner Notes")
                .toolbar { Button("Done") { showingLinerNotes = false } }
            }
            .mobileSheetTheme()
        }
        .sheet(isPresented: $showingInstruments) {
            MobileReferenceMeterFaces(controller: controller)
        }
        .sheet(isPresented: $showingSignalPath) {
            SignalPathSheet(controller: controller).mobileSheetTheme()
        }
        .sheet(isPresented: showingQueue, onDismiss: { queueDetent = queueOpening }) {
            QueueAndSavedQueuesSheet(controller: controller,
                                     initialTab: panel.wrappedValue == .savedQueues ? .savedQueues : .upNext)
                .presentationDetents([.fraction(0.42), .medium, .large], selection: $queueDetent)
                .presentationBackground(.regularMaterial)
                .mobileSheetTheme(holdsWindowLayout: false)
        }
        .sheet(isPresented: $showingEQSheet) {
            PerRouteEQSheet(controller: controller)
                .presentationDetents([.large])
                .presentationBackground(.regularMaterial)
                .mobileSheetTheme()
        }
        .sheet(isPresented: $showingSleepTimerSheet) {
            SleepTimerSheet(controller: controller)
                .presentationDetents([.medium, .large])
                .mobileSheetTheme()
        }
        .sheet(item: $jumpDestination) { destination in
            if let library {
                NavigationStack {
                    Group {
                        switch destination {
                        case .album(let albumID):
                            AlbumDetailView(albumID: albumID, store: library)
                        case .artist(let artistKey):
                            ArtistDetailView(artistKey: artistKey, store: library)
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { jumpDestination = nil }
                        }
                    }
                }
                .mobileSheetTheme()
                .mobilePresentationSizingPage()
            }
        }
    }

    @ViewBuilder
    private func playerBody(_ track: Track, size: CGSize) -> some View {
        let sideBySide = size.width >= 540 && size.width > size.height && !typeSize.isAccessibilitySize
        let usesBespokeStage = stage != .linerNotes
            && (skin != .compactStudio || stageStyle == .reelToReel || stageStyle == .cassetteDeck || stageStyle == .jogDisc)
            && stageStyle != .standard
        if sideBySide {
            let isEditorial = usesBespokeStage && stageStyle == .editorialSplit
            let artFraction: CGFloat = isEditorial ? 0.44 : 0.40
            let gap: CGFloat = isEditorial ? 20 : 22
            HStack(spacing: gap) {
                Group {
                    if showingLyrics {
                        liveLyrics
                    } else if usesBespokeStage && stageStyle == .reelToReel && size.height >= 280 {
                        VStack(spacing: 8) {
                            MobileOpenReelStage(controller: controller, isCovered: isCovered)
                                .frame(maxHeight: size.height - 80)
                            artworkSquare(cornerRadius: 3, maxDimension: 60).frame(width: 60, height: 60)
                        }
                    } else if usesBespokeStage && stageStyle == .cassetteDeck && size.height >= 260 {
                        VStack(spacing: 8) {
                            MobileCassetteDeckStage(
                                controller: controller,
                                programSeconds: library?.album(containing: track.id)?.totalDurationSeconds,
                                isCovered: isCovered
                            )
                            .frame(maxHeight: size.height - 80)
                            artworkSquare(cornerRadius: 3, maxDimension: 56).frame(width: 56, height: 56)
                        }
                    } else if usesBespokeStage && stageStyle == .jogDisc && size.height >= 260 {
                        VStack(spacing: 8) {
                            MobileJogDiscStage(
                                controller: controller,
                                isCovered: isCovered,
                                onScrubbingChanged: { isScrubbingActive = $0 },
                                onSeek: { controller.seek(to: $0) }
                            )
                            .frame(maxHeight: size.height - 80)
                            artworkSquare(cornerRadius: 3, maxDimension: 56).frame(width: 56, height: 56)
                        }
                    } else if skin == .compactStudio {
                        ScrollView {
                            artworkSection(for: track, maxEdge: size.height - 16)
                                .frame(minHeight: size.height)
                        }.scrollBounceBehavior(.basedOnSize)
                    } else if usesBespokeStage && stageStyle == .vinylStage {
                        let stageW = max(180, min(size.width * artFraction, (size.height - 20) * 1.58))
                        vinylStageHero(width: stageW)
                    } else {
                        artworkSection(for: track, maxEdge: min(size.height - 16, size.width * artFraction))
                    }
                }
                .frame(width: size.width * artFraction)
                ScrollView {
                    // A phone on its side is low: long names take fewer lines, so every button stays on the screen.
                    let low = size.height < 375
                    let titleLines = size.height < 330 ? 1 : 2
                    VStack(spacing: low ? 4 : 8) {
                        if isEditorial {
                            editorialMetadataBlock(for: track, titleLines: titleLines, oneCreditLine: low)
                        } else {
                            trackMetadataAndLoveRow(for: track, titleLines: titleLines, oneCreditLine: low)
                            formatTelemetryBadge
                        }
                        controls(track, compact: true, allowSwipeUpQueue: false)
                    }
                    .padding(.vertical, low ? 2 : 6)
                    .frame(minHeight: size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .padding(.horizontal, 20)
        } else if typeSize.isAccessibilitySize || size.height < 380 {
            if showingLyrics {
                // Keep LyricsView as the sole vertical ScrollView at Accessibility Dynamic Type sizes.
                VStack(spacing: 8) {
                    liveLyrics
                    if size.height >= 500 {
                        controls(track, compact: true, allowSwipeUpQueue: true).padding(.horizontal, 16)
                    } else {
                        transportAndUtility(compact: true, allowSwipeUpQueue: true).padding(.horizontal, 16)
                    }
                }
            } else {
                ScrollView {
                    VStack(spacing: 16) {
                        trackMetadataAndLoveRow(for: track)
                        formatTelemetryBadge
                        controls(track, compact: false, allowSwipeUpQueue: false)
                        if usesBespokeStage && stageStyle == .vinylStage {
                            vinylStageHero(width: max(180, min(size.width - 32, 280)))
                        } else if usesBespokeStage && stageStyle == .reelToReel {
                            MobileOpenReelStage(controller: controller, isCovered: isCovered)
                                .frame(maxWidth: max(180, min(size.width - 32, 340)))
                        } else if usesBespokeStage && stageStyle == .cassetteDeck {
                            MobileCassetteDeckStage(
                                controller: controller,
                                programSeconds: library?.album(containing: track.id)?.totalDurationSeconds,
                                isCovered: isCovered
                            )
                            .frame(maxWidth: max(180, min(size.width - 32, 340)))
                        } else if usesBespokeStage && stageStyle == .jogDisc {
                            MobileJogDiscStage(
                                controller: controller,
                                isCovered: isCovered,
                                onScrubbingChanged: { isScrubbingActive = $0 },
                                onSeek: { controller.seek(to: $0) }
                            )
                            .frame(maxWidth: max(180, min(size.width - 32, 300)))
                        } else {
                            artworkSection(for: track, maxEdge: 200)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
        } else {
            // The transport and the text keep their own height; the artwork takes what is left.
            VStack(spacing: 8) {
                if showingLyrics {
                    compactHeaderForLyrics(track: track)
                        .padding(.horizontal, 20)
                    formatTelemetryBadge
                    liveLyrics
                } else {
                    GeometryReader { remaining in
                        if usesBespokeStage {
                            bespokePortraitStage(for: track, remaining: remaining.size)
                        } else {
                            let isFullBleed = (skin == .ultraBlur)
                            let isCard = stage == .linerNotes || skin == .compactStudio
                            ScrollView {
                                MobileStageStack(height: remaining.size.height - (isFullBleed ? 8 : 16),
                                                 spacing: 14, ratio: isCard ? .infinity : 1) {
                                    artworkSection(for: track, maxEdge: isFullBleed ? remaining.size.width : remaining.size.height)
                                    trackMetadataAndLoveRow(for: track)
                                        .padding(.horizontal, isFullBleed ? 22 : 0)
                                    formatTelemetryBadge
                                        .padding(.horizontal, isFullBleed ? 22 : 0)
                                }
                                .padding(.vertical, isFullBleed ? 4 : 8)
                                .frame(minHeight: remaining.size.height)
                            }
                            .scrollBounceBehavior(.basedOnSize)
                            .padding(.horizontal, skin == .ultraBlur ? 0 : 22)
                        }
                    }
                }
                controls(track, compact: size.height < 620)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
            }
        }
    }

    @ViewBuilder
    private func bespokePortraitStage(for track: Track, remaining: CGSize) -> some View {
        switch stageStyle {
        case .standard:
            EmptyView()

        case .reelToReel:
            machineStage(for: track, remaining: remaining, ratio: 480.0 / 304, minimumWidth: 220) {
                MobileOpenReelStage(controller: controller, isCovered: isCovered)
            }

        case .editorialSplit:
            ScrollView {
                MobileStageStack(height: remaining.height - 16, spacing: 14, leadingStage: true) {
                    artworkSquare(cornerRadius: palette.radius, maxDimension: remaining.width - 44)
                    editorialMetadataBlock(for: track)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 8)
                .frame(minHeight: remaining.height)
            }
            .scrollBounceBehavior(.basedOnSize)

        case .vinylStage:
            ScrollView {
                MobileStageStack(height: remaining.height - 16, spacing: 16, ratio: 1.58) {
                    GeometryReader { vinylStageHero(width: $0.size.width) }
                        .aspectRatio(1.58, contentMode: .fit)
                    VStack(spacing: 4) {
                        HStack(spacing: 8) {
                            Spacer(minLength: 0)
                            Text(resolvedMetadata(for: track).line1)
                                .font(theme.paper ? .system(.title3, design: .serif, weight: .semibold) : palette.headingFont(.title3, baseSize: 21))
                                .foregroundStyle(theme.ink)
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                            if studio.value.badges.love { loveButton }
                            Spacer(minLength: 0)
                        }
                        if let line2 = resolvedMetadata(for: track).line2 {
                            Button {
                                jumpToArtist(for: track)
                            } label: {
                                MobileCreditLine(text: line2, alignment: .center)
                                    .font(palette.bodyFont(.body, baseSize: 16))
                                    .foregroundStyle(palette.secondaryInk)
                            }
                            .buttonStyle(CreditButtonStyle())
                            .disabled(library == nil)
                            .accessibilityHint("Opens artist page")
                        }
                    }
                    .padding(.horizontal, 16)
                    formatTelemetryBadge
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(minHeight: remaining.height)
            }
            .scrollBounceBehavior(.basedOnSize)

        case .minimalistPrint:
            let hairline = 1.0 / max(1.0, displayScale)
            ScrollView {
                MobileStageStack(height: remaining.height, spacing: 12) {
                    // The cover lines up with the text on the strip.
                    artworkSquare(cornerRadius: palette.radius, maxDimension: remaining.width - 40)
                    minimalistPrintStrip(for: track, width: remaining.width, hairline: hairline)
                    if studio.value.meters {
                        inlineAnalyticalLab.frame(maxWidth: 360)
                    }
                }
                .frame(minHeight: remaining.height)
            }
            .scrollBounceBehavior(.basedOnSize)

        case .cassetteDeck:
            machineStage(for: track, remaining: remaining, ratio: 500.0 / 318, minimumWidth: 220) {
                MobileCassetteDeckStage(
                    controller: controller,
                    programSeconds: library?.album(containing: track.id)?.totalDurationSeconds,
                    isCovered: isCovered
                )
            }

        case .jogDisc:
            machineStage(for: track, remaining: remaining, ratio: 340.0 / 388, minimumWidth: 200) {
                MobileJogDiscStage(
                    controller: controller,
                    isCovered: isCovered,
                    onScrubbingChanged: { isScrubbingActive = $0 },
                    onSeek: { controller.seek(to: $0) }
                )
            }
        }
    }

    /// A machine above the small cover, the title and the signal path. A very short page shows the cover alone.
    private func machineStage<Machine: View>(
        for track: Track, remaining: CGSize, ratio: CGFloat, minimumWidth: CGFloat,
        @ViewBuilder machine: () -> Machine
    ) -> some View {
        let fits = min(remaining.width - 32, (remaining.height - 134) * ratio) >= minimumWidth
        let content = machine()
        return ScrollView {
            MobileStageStack(height: remaining.height, spacing: 12, ratio: fits ? ratio : 1) {
                if fits {
                    content
                    HStack(spacing: 12) {
                        artworkSquare(cornerRadius: 3, maxDimension: 60).frame(width: 60, height: 60)
                        trackMetadataAndLoveRow(for: track)
                    }
                } else {
                    artworkSquare(cornerRadius: palette.radius, maxDimension: remaining.width - 32)
                    trackMetadataAndLoveRow(for: track)
                }
                formatTelemetryBadge
            }
            .padding(.horizontal, 16)
            .frame(minHeight: remaining.height)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func resolvedMetadata(for track: Track) -> (line1: String, line2: String?) {
        let tpl = studio.value.metadataTemplate
        let resolved = tpl.resolve(for: track)
        let line1 = resolved.line1.isEmpty ? track.displayTitle : resolved.line1
        let line2IntentionallyEmpty = (tpl.preset == .custom && tpl.line2Tokens.isEmpty)
        if line2IntentionallyEmpty {
            return (line1, nil)
        }
        let line2 = resolved.line2.isEmpty
            ? (track.artistDisplay.isEmpty ? String(localized: "Unknown Artist") : track.artistDisplay)
            : resolved.line2
        return (line1, line2)
    }

    private func audioSpecificationLine(for track: Track) -> String {
        let telemetry = controller.telemetry
        let codec = telemetry.codecName.trimmingCharacters(in: .whitespacesAndNewlines)
        let format = codec.isEmpty ? track.format.displayName : codec
        let bits = telemetry.bitDepth > 0 ? telemetry.bitDepth : (track.storedBitDepth ?? 0)
        let rate = telemetry.sampleRateHz > 0 ? telemetry.sampleRateHz : track.sampleRate
        var parts: [String] = []
        if !format.isEmpty { parts.append(format) }
        if bits > 0 { parts.append("\(bits)-bit") }
        if rate > 0 { parts.append(MobileDesignTokens.formatSampleRate(hz: rate)) }
        return parts.joined(separator: " · ")
    }

    private func editorialMetadataBlock(for track: Track, titleLines: Int = 2, oneCreditLine: Bool = false) -> some View {
        let meta = resolvedMetadata(for: track)
        let spec = audioSpecificationLine(for: track)
        let hairline = 1.0 / max(1.0, displayScale)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(meta.line1)
                        .font(theme.paper ? .system(size: 24, weight: .semibold, design: .serif) : palette.headingFont(.title2, baseSize: 24))
                        .tracking(palette.studio.typography == .system ? -0.35 : 0)
                        .foregroundStyle(theme.ink)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : titleLines)
                        .minimumScaleFactor(titleLines == 1 ? 0.8 : 1)
                    if let line2 = meta.line2 {
                        Button {
                            jumpToArtist(for: track)
                        } label: {
                            MobileCreditLine(text: line2, oneLine: oneCreditLine)
                                .font(palette.bodyFont(.body, baseSize: 17))
                                .foregroundStyle(palette.secondaryInk)
                        }
                        .buttonStyle(CreditButtonStyle())
                        .disabled(library == nil)
                        .accessibilityHint("Opens artist page")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if studio.value.badges.love { loveButton }
            }
            Rectangle()
                .fill(palette.separator)
                .frame(height: max(hairline, 0.5))
            let specLine = Text(spec)
                .font(palette.technicalFont(.footnote, baseSize: 13))
                .foregroundStyle(palette.secondaryInk)
                .lineLimit(1)
            // The format stands in the line itself, so the button only names the output.
            let output = studio.value.badges.route ? controller.telemetry.outputRouteName : ""
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    specLine.fixedSize()
                    Spacer(minLength: 0)
                    signalPathButton(output).fixedSize()
                }
                VStack(alignment: .leading, spacing: 0) {
                    specLine
                    signalPathButton(output)
                }
            }
            .padding(.vertical, -6) // the button's touch area already brings its own air
            signalPathExtras
        }
    }

    private func minimalistPrintStrip(for track: Track, width: CGFloat, hairline: CGFloat) -> some View {
        let meta = resolvedMetadata(for: track)
        let spec = audioSpecificationLine(for: track)
        let stackSpec = width < 500 || typeSize.isAccessibilitySize

        return VStack(spacing: 0) {
            Rectangle()
                .fill(palette.separator)
                .frame(height: max(hairline, 0.5))

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(meta.line1)
                            .font(palette.headingFont(.title3, baseSize: 20))
                            .foregroundStyle(theme.ink)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        if let line2 = meta.line2 {
                            Button {
                                jumpToArtist(for: track)
                            } label: {
                                Text(line2)
                                    .font(palette.bodyFont(.callout, baseSize: 16))
                                    .foregroundStyle(palette.secondaryInk)
                                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                            }
                            .buttonStyle(CreditButtonStyle())
                            .disabled(library == nil)
                            .accessibilityHint("Opens artist page")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if !stackSpec && !spec.isEmpty {
                        Button { showingSignalPath = true } label: {
                            Text(spec)
                                .font(.system(size: 12, weight: .regular, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(palette.secondaryInk)
                                .multilineTextAlignment(.trailing)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Signal path, \(spec)")
                    }

                    if studio.value.badges.love { loveButton }
                }

                if stackSpec && !spec.isEmpty {
                    Button { showingSignalPath = true } label: {
                        Text(spec)
                            .font(.system(size: 12, weight: .regular, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(palette.secondaryInk)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Signal path, \(spec)")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
            .background(palette.surfaceBackground)
        }
    }

    private func vinylStageHero(width: CGFloat) -> some View {
        MobileVinylStageArtwork(
            stageWidth: width,
            isPlaying: controller.isPlaying && !isCovered,
            artworkPrimary: controller.artworkSeed?.primary,
            accentColor: palette.studio.accent.fill
        ) {
            if let image = controller.currentArtworkImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                MobileGeometricSleeveFallback(
                    canvas: palette.canvasBackground,
                    surface: palette.surfaceBackground,
                    ink: theme.ink,
                    detail: palette.secondaryInk,
                    accent: palette.accentButtonFill,
                    hairline: palette.separator,
                    typography: palette.studio.typography
                )
            }
        }
        .modifier(ArtworkGestures(preferences: controller.gesturePreferences, perform: performArtworkAction))
        .mobileSleeveCorner(track: controller.currentTrack, store: library) { reverseSleeve = $0 }
    }

    private var liveLyrics: some View {
        NowPlayingLiveLyricsView(
            clock: controller.clock, controller: controller, onShareCard: { lyricCard = $0 }
        ) {
            guard let track = controller.currentTrack else { return }
            syncSource = .init(track: track, lyrics: controller.currentLyrics, syncedLines: controller.parsedSyncedLyrics)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func controls(_ track: Track, compact: Bool, allowSwipeUpQueue: Bool = true) -> some View {
        VStack(spacing: compact ? 6 : 14) {
            NowPlayingScrubberView(
                clock: controller.clock,
                trackIdentity: "\(controller.currentQueueIndex)-\(track.id.uuidString)",
                fallbackDuration: track.effectiveDurationSeconds,
                playbackRate: controller.playbackRate, isLooping: controller.isABLoopActive,
                abLoopStart: controller.abLoopStartSeconds, abLoopEnd: controller.abLoopEndSeconds,
                bookmarkPositions: controller.currentTrackBookmarks.map(\.positionSeconds),
                onPractice: { showingPractice = true },
                onScrubbingChanged: { isScrubbingActive = $0 },
                onSeek: { controller.seek(to: $0) }
            )
            transportAndUtility(compact: compact, allowSwipeUpQueue: allowSwipeUpQueue)
        }
        .frame(maxWidth: 430)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func transportAndUtility(compact: Bool, allowSwipeUpQueue: Bool = true) -> some View {
        VStack(spacing: compact ? 6 : 14) {
            transportControls
            utilityActionBar
        }
        // Their frames are fixed. Larger symbols would grow into each other on a 320 point wide screen.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .simultaneousGesture(
            DragGesture(minimumDistance: 24).onEnded { drag in
                let delta = drag.translation
                guard allowSwipeUpQueue,
                      controller.gesturePreferences.swipeUpForQueuePeek,
                      delta.height < -56, -delta.height > abs(delta.width) * 1.5 else { return }
                queueDetent = queueOpening == .large ? .large : .fraction(0.42)
                panel.wrappedValue = .upNext
                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            },
            including: allowSwipeUpQueue ? .all : .subviews
        )
    }

    // MARK: - Top Bar & Error Banner

    private var topBar: some View {
        HStack(spacing: 0) {
            // Both sides take the same width, so the album title sits in the middle of the screen.
            topBarLeading.frame(width: 90, alignment: .leading)
            topBarTitle.frame(maxWidth: .infinity)
            topBarTrailing.frame(width: 90, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    private var topBarLeading: some View {
        HStack(spacing: 2) {
            Button {
                if let onDismiss {
                    onDismiss()
                } else {
                    environmentDismiss()
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.headline)
                    .foregroundStyle(palette.secondaryInk)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Now Playing")

            if controller.currentTrack != nil {
                Menu {
                    Button("Living-Room Display", systemImage: "display") { showingLivingRoomDisplay = true }
                    Button("Study / Practice", systemImage: "repeat") { showingPractice = true }
                    Button("Drive Mode", systemImage: "car") { showingDrive = true }
                    Button("Reference Instruments", systemImage: "gauge.with.needle") { showingInstruments = true }
                    Button("Signal Path", systemImage: "waveform.path") { showingSignalPath = true }
                    Button("Liner Notes", systemImage: "book") { showingLinerNotes = true }
                } label: {
                    Image(systemName: "speedometer")
                        .font(.headline)
                        .foregroundStyle(palette.secondaryInk)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Listening modes and signal path")
            }
        }
    }

    private var topBarTitle: some View {
        Group {
            if let track = controller.currentTrack, !track.album.isEmpty {
                Button {
                    jumpToAlbum(for: track)
                } label: {
                    Text(track.album)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(library == nil)
                .accessibilityLabel("Album: \(track.album)")
                .accessibilityHint("Opens album")
            } else {
                Text("Now Playing")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.secondaryInk)
            }
        }
    }

    private var topBarTrailing: some View {
        Group {
            if let track = controller.currentTrack, let library {
                NowPlayingSongMenu(track: track, store: library, coversPlayer: $showingSongMenuPage)
            } else if let track = controller.currentTrack, let onEditTags {
                Menu {
                    Button {
                        onEditTags(track)
                    } label: {
                        Label("Edit Tags", systemImage: "tag")
                    }
                    Button {
                        Task { await controller.toggleLoveCurrentTrack() }
                    } label: {
                        Label(
                            controller.isCurrentTrackLoved ? "Remove from Loved" : "Love Song",
                            systemImage: controller.isCurrentTrackLoved ? "heart.slash" : "heart"
                        )
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.headline)
                        .foregroundStyle(palette.secondaryInk)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More song actions")
            } else {
                Color.clear
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
            }
        }
    }

    private func errorBanner(_ message: String) -> some View {
        let canSkip = controller.currentQueueIndex + 1 < controller.queue.count
            || (controller.repeatMode == .all && controller.queue.count > 1)
        // A longer reason needs the whole width, or a small phone cuts it off in the middle.
        let skipBelow = typeSize.isAccessibilitySize || message.utf8.count > 70
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(palette.cautionColor)
                    .accessibilityHidden(true)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(palette.primaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if canSkip && !skipBelow { errorSkipButton }
                Button {
                    controller.clearPlaybackError()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.secondaryInk)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss error")
            }
            if canSkip && skipBelow { errorSkipButton }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1) // the player below still needs room
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.surfaceBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var errorSkipButton: some View {
        Button("Skip") {
            Task { await controller.nextTrack() }
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }

    // MARK: - Signature artwork stages

    @ViewBuilder
    private func artworkSection(for track: Track, maxEdge: CGFloat) -> some View {
        let edge = max(56, maxEdge)
        if stage == .linerNotes {
            MobileLinerNotes(track: track)
        } else {
            switch skin {
            case .editorial, .oledPureBlack, .daylightPaper:
                artworkSquare(cornerRadius: palette.radius, maxDimension: min(edge, 320))
            case .ultraBlur:
                artworkSquare(cornerRadius: 0, maxDimension: edge)
            case .compactStudio:
                compactStudio(track, edge: edge)
            case .vinylTurntable:
                GeometryReader {
                    MobileVinylPlatter(image: controller.currentArtworkImage, diameter: $0.size.width,
                                       playing: controller.isPlaying && !reduceMotion, isCovered: isCovered)
                }
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: min(edge, 280), maxHeight: min(edge, 280))
                    .modifier(ArtworkGestures(preferences: controller.gesturePreferences, perform: performArtworkAction))
                    .mobileSleeveCorner(track: controller.currentTrack, store: library) { reverseSleeve = $0 }
            }
        }
    }

    private func compactStudio(_ track: Track, edge: CGFloat) -> some View {
        let telemetry = controller.telemetry
        let bits = telemetry.bitDepth > 0 ? telemetry.bitDepth : (track.storedBitDepth ?? 0)
        let rate = telemetry.sampleRateHz > 0 ? telemetry.sampleRateHz : track.sampleRate
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 14))
        return VStack(spacing: 8) {
            layout {
                artworkSquare(cornerRadius: 8, maxDimension: min(edge, 104))
                VStack(alignment: .leading, spacing: 5) {
                    Text(telemetry.codecName.isEmpty ? track.format.displayName : telemetry.codecName)
                        .font(.headline.monospaced()).foregroundStyle(theme.ink)
                    if bits > 0 || rate > 0 {
                        Text([bits > 0 ? "\(bits)-bit" : nil,
                              rate > 0 ? MobileDesignTokens.formatSampleRate(hz: rate) : nil]
                            .compactMap { $0 }.joined(separator: " · "))
                    }
                    Label(telemetry.outputRouteName, systemImage: telemetry.outputRouteKind.systemImage)
                    if let gain = telemetry.replayGainDB {
                        Text(shownNumber("ReplayGain %+.1f dB", gain))
                    }
                    if let dr = track.dynamicRangeDR { Text("DR\(dr)") }
                }
                .font(palette.technicalFont())
                .foregroundStyle(palette.secondaryInk)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: 14))
            if studio.value.meters { inlineAnalyticalLab }
        }
    }

    private func performArtworkAction(_ action: MobileArtworkGestureAction, previous: Bool) {
        switch action {
        case .none: break
        case .nextPreviousTrack:
            // The Next button is off after the last song. Swiping the cover would stop the music there.
            // "Next Album" must not stand there either when no other album follows.
            let hasNext = controller.artworkSwipeNavigatesAlbums
                ? controller.nextAlbumIndex != nil : controller.hasSongToSkipTo
            guard previous || hasNext else { return }
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            if controller.artworkSwipeNavigatesAlbums {
                feedback = ArtworkFeedback(
                    text: previous ? String(localized: "Previous Album") : String(localized: "Next Album"),
                    symbol: "square.stack"
                )
                Task {
                    if previous { await controller.previousAlbum() }
                    else { await controller.nextAlbum() }
                }
            } else {
                Task {
                    if previous { await controller.previousTrack() }
                    else { await controller.nextTrack() }
                }
            }
        case .playPause: controller.togglePlayPause()
        case .toggleLyrics: toggleLyrics()
        case .showSignalPath: showingSignalPath = true
        case .loveTrack:
            let trackID = controller.currentTrack?.id
            let loved = !controller.isCurrentTrackLoved
            Task {
                await controller.toggleLoveCurrentTrack()
                guard controller.currentTrack?.id == trackID, controller.isCurrentTrackLoved == loved else { return }
                MobileHaptics.loveToggled(isLoved: loved, reduceMotion: reduceMotion)
                feedback = ArtworkFeedback(text: loved ? String(localized: "Loved") : String(localized: "Removed from Loved"),
                                           symbol: loved ? "heart.fill" : "heart")
            }
        case .addBookmark:
            let position = controller.currentTime
            Task {
                if let answer = await ArtworkFeedback.addingBookmark(at: position, in: controller) { feedback = answer }
            }
        }
    }

    private func artworkSquare(cornerRadius: CGFloat, maxDimension: CGFloat) -> some View {
        MobileStageCover(
            image: controller.currentArtworkImage,
            frameStyle: studio.value.artworkFrame,
            radius: cornerRadius,
            ink: theme.ink,
            artworkPrimary: controller.artworkSeed?.primary,
            accentOverride: palette.studio.accent.fill
        )
        .frame(maxWidth: maxDimension, maxHeight: maxDimension)
        .modifier(ArtworkGestures(preferences: controller.gesturePreferences, perform: performArtworkAction))
        .mobileSleeveCorner(track: controller.currentTrack, store: library, compact: maxDimension <= 110) {
            reverseSleeve = $0
        }
    }

    private func compactHeaderForLyrics(track: Track) -> some View {
        let tpl = studio.value.metadataTemplate
        let resolved = tpl.resolve(for: track)
        let line2IntentionallyEmpty = (tpl.preset == .custom && tpl.line2Tokens.isEmpty)
        return HStack(spacing: 12) {
            artworkSquare(cornerRadius: 8, maxDimension: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(resolved.line1.isEmpty ? track.displayTitle : resolved.line1)
                    .font(palette.headingFont(.headline, baseSize: 17))
                    .lineLimit(1)
                if !line2IntentionallyEmpty {
                    let artistLine = resolved.line2.isEmpty
                        ? (track.artistDisplay.isEmpty ? String(localized: "Unknown Artist") : track.artistDisplay)
                        : resolved.line2
                    Button {
                        jumpToArtist(for: track)
                    } label: {
                        Text(artistLine)
                            .font(palette.bodyFont(.subheadline, baseSize: 15))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                    }
                    .buttonStyle(CreditButtonStyle())
                    .disabled(library == nil)
                    .accessibilityHint("Opens artist page")
                }
            }
            Spacer()
            if studio.value.badges.love { loveButton }
        }
    }

    // MARK: - Track Metadata, Love Button & Real Format Telemetry Badge

    private func trackMetadataAndLoveRow(for track: Track, titleLines: Int = 2, oneCreditLine: Bool = false) -> some View {
        let tpl = studio.value.metadataTemplate
        let resolved = tpl.resolve(for: track)
        let line2IntentionallyEmpty = (tpl.preset == .custom && tpl.line2Tokens.isEmpty)
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(resolved.line1.isEmpty ? track.displayTitle : resolved.line1)
                    .font(theme.paper ? .system(.title3, design: .serif, weight: .semibold) : palette.headingFont(.title3, baseSize: 20))
                    .foregroundStyle(theme.ink)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : titleLines)
                    .minimumScaleFactor(titleLines == 1 ? 0.8 : 1)

                if !line2IntentionallyEmpty {
                    let artistLine = resolved.line2.isEmpty
                        ? (track.artistDisplay.isEmpty ? String(localized: "Unknown Artist") : track.artistDisplay)
                        : resolved.line2
                    Button {
                        jumpToArtist(for: track)
                    } label: {
                        MobileCreditLine(text: artistLine, oneLine: oneCreditLine)
                            .font(palette.bodyFont(.body, baseSize: 17))
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .buttonStyle(CreditButtonStyle())
                    .disabled(library == nil)
                    .accessibilityHint("Opens artist page")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if studio.value.badges.love { loveButton }
        }
    }

    private var loveButton: some View {
        Button {
            MobileHaptics.loveToggled(isLoved: !controller.isCurrentTrackLoved, reduceMotion: reduceMotion)
            Task {
                await controller.toggleLoveCurrentTrack()
            }
        } label: {
            Image(systemName: controller.isCurrentTrackLoved ? "heart.fill" : "heart")
                .font(.title3)
                .foregroundStyle(controller.isCurrentTrackLoved ? palette.playerAccent : palette.secondaryInk)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(controller.isCurrentTrackLoved ? "Remove from Loved" : "Love Song")
        .accessibilityAddTraits(controller.isCurrentTrackLoved ? [.isSelected] : [])
    }

    private var formatTelemetryBadge: some View {
        VStack(spacing: 0) {
            signalPathButton(signalLabel)
            signalPathExtras
        }
    }

    private func signalPathButton(_ name: String) -> some View {
        let telemetry = controller.telemetry
        let verdict = telemetry.signalPathVerdict
        let label = name.isEmpty ? String(localized: "Signal Path") : name
        return Button { showingSignalPath = true } label: {
            HStack(spacing: 6) {
                Circle().fill(telemetry.sampleRateHz > 0 ? verdict.indicatorColor : palette.secondaryInk)
                    .frame(width: 8, height: 8)
                VStack(spacing: 2) {
                    // A line may end in the dot, but never start with it.
                    Text(label.replacingOccurrences(of: " · ", with: "\u{00A0}· ")).font(.caption.monospacedDigit())
                    if differentiateWithoutColor && telemetry.sampleRateHz > 0 {
                        Text(verdict.displayName).font(.caption.weight(.semibold))
                    }
                }
                .multilineTextAlignment(.center)
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(palette.surfaceBackground, in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Signal path")
        .accessibilityValue(telemetry.sampleRateHz > 0 ? verdict.displayName + ", " + label : label)
    }

    /// What stands under the signal path button, when it is switched on.
    @ViewBuilder private var signalPathExtras: some View {
        let telemetry = controller.telemetry
        let flags = studio.value.badges
        if controller.stopAfterCurrentTrack {
            Button {
                controller.stopAfterCurrentTrack = false
                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            } label: {
                Label("Stop After Current", systemImage: "stop.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.playerAccent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(palette.playerSoftFill, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop after current song enabled")
            .accessibilityHint("Tap to cancel")
        }
        let hasConsole = skin == .compactStudio && !showingLyrics
        if let track = controller.currentTrack, (flags.dr && !hasConsole) || flags.rating {
            MobilePlayerBadges(track: track, telemetry: telemetry, technical: true, showsDR: !hasConsole)
        }
        if studio.value.meters && !hasConsole && !showingLyrics {
            inlineAnalyticalLab.frame(maxWidth: 360)
        }
    }

    private var inlineAnalyticalLab: some View {
        MobileInlineAnalyticalLab(
            controller: controller,
            face: studio.value.look.meterFace,
            palette: studio.value.spectrogramPalette,
            hasStudioPass: studio.owned || studio.isLockedPreview,
            isCovered: isCovered,
            onOpenReferenceLab: { showingInstruments = true }
        )
    }

    private var signalLabel: String {
        if skin == .compactStudio && !showingLyrics { return String(localized: "Signal Path") }
        var telemetry = controller.telemetry
        let flags = studio.value.badges
        if !flags.route { telemetry.outputRouteName = "" }
        return flags.file ? telemetry.formattedBadge : telemetry.outputRouteName
    }

    // MARK: - Transport Controls (Shuffle, Previous, Play/Pause, Next, Repeat)

    /// During an Album Session the order is fixed. The button answered as if it had worked, and nothing changed.
    private func changeShuffle(_ change: () -> Void) {
        let before = controller.shuffleMode
        if let refusal = ArtworkFeedback.changingOrder(of: controller, change) { feedback = refusal }
        if controller.shuffleMode != before { MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion) }
    }

    private var transportControls: some View {
        let nothingToShuffle = controller.queue.count < 2 && controller.shuffleMode == .off
        return HStack(spacing: 0) {
            Button {
                changeShuffle { controller.cycleShuffleMode() }
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    Image(systemName: "shuffle")
                        .font(.body)
                        .foregroundStyle(controller.isShuffled ? palette.playerAccent : palette.secondaryInk)
                    if controller.shuffleMode == .albums {
                        Image(systemName: "square.stack.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(palette.playerAccent)
                            .offset(x: 4, y: 4)
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .opacity(nothingToShuffle ? 0.35 : 1)
            }
            .buttonStyle(.plain)
            .disabled(nothingToShuffle)
            .background(controller.isShuffled ? palette.playerAccent.opacity(0.13) : .clear, in: Circle())
            .contextMenu {
                Button {
                    changeShuffle { controller.setShuffleMode(.off) }
                } label: {
                    Label("Shuffle Off", systemImage: controller.shuffleMode == .off ? "checkmark" : "arrow.right")
                }
                Button {
                    changeShuffle { controller.setShuffleMode(.tracks) }
                } label: {
                    Label("Shuffle Songs", systemImage: controller.shuffleMode == .tracks ? "checkmark" : "shuffle")
                }
                Button {
                    changeShuffle { controller.setShuffleMode(.albums) }
                } label: {
                    Label("Shuffle Albums", systemImage: controller.shuffleMode == .albums ? "checkmark" : "square.stack")
                }
            }
            .accessibilityLabel(shuffleAccessibilityLabel)
            .accessibilityAddTraits(controller.isShuffled ? [.isSelected] : [])

            Spacer(minLength: 0)

            Button {
                Task {
                    await controller.previousTrack()
                }
            } label: {
                Image(systemName: "backward.fill")
                    .font(.title2)
                    .foregroundStyle(theme.ink)
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Previous song")

            Spacer(minLength: 0)

            Button {
                controller.togglePlayPause()
            } label: {
                Image(systemName: controller.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(theme.ink)
                    .frame(width: 64, height: 64)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(controller.isPlaying ? "Pause" : "Play")

            Spacer(minLength: 0)

            Button {
                Task {
                    await controller.nextTrack()
                }
            } label: {
                Image(systemName: "forward.fill")
                    .font(.title2)
                    .foregroundStyle(theme.ink.opacity(controller.hasSongToSkipTo ? 1 : 0.35)) // as in the small player
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!controller.hasSongToSkipTo)
            .accessibilityLabel("Next song")

            Spacer(minLength: 0)

            Button {
                if let refusal = ArtworkFeedback.changingOrder(of: controller, { controller.cycleRepeatMode() }) {
                    feedback = refusal
                }
            } label: {
                Image(systemName: repeatSymbolName)
                    .font(.body)
                    .foregroundStyle(controller.repeatMode == .off ? palette.secondaryInk : palette.playerAccent)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(controller.repeatMode == .off ? .clear : palette.playerAccent.opacity(0.13), in: Circle())
            .accessibilityLabel(repeatAccessibilityLabel)
            .accessibilityAddTraits(controller.repeatMode == .off ? [] : [.isSelected])
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Bottom Utility Bar (Lyrics, AirPlay, EQ, Sleep Timer, Queue — each once)

    private var utilityActionBar: some View {
        HStack(spacing: 0) {
            Button {
                if reduceMotion {
                    toggleLyrics()
                } else {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        toggleLyrics()
                    }
                }
            } label: {
                Image(systemName: showingLyrics ? "quote.bubble.fill" : "quote.bubble")
                    .font(.body)
                    .foregroundStyle(showingLyrics ? palette.playerAccent : palette.secondaryInk)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showingLyrics ? "Hide lyrics" : "Show lyrics")
            .accessibilityAddTraits(showingLyrics ? [.isSelected] : [])

            Spacer(minLength: 0)

            AirPlayRoutePickerRepresentable(
                tintColor: UIColor(palette.secondaryInk),
                activeTintColor: UIColor(palette.playerAccent)
            )
            .frame(width: 44, height: 44)

            Spacer(minLength: 0)

            Button {
                showingEQSheet = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.body)
                    .foregroundStyle(controller.changesSound ? palette.playerAccent : palette.secondaryInk)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Equalizer and Audio Lab")
            .accessibilityValue(activeRouteDSPAccessibilityValue)

            Spacer(minLength: 0)

            NowPlayingSleepTimerButton(
                clock: controller.clock,
                mode: controller.sleepTimerMode,
                remainingSongs: controller.sleepTimerRemainingSongs,
                isAccessibilitySize: typeSize.isAccessibilitySize,
                accentColor: palette.playerAccent,
                secondaryColor: palette.secondaryInk
            ) {
                showingSleepTimerSheet = true
            }

            Spacer(minLength: 0)

            Button {
                queueDetent = queueOpening
                panel.wrappedValue = .upNext
            } label: {
                Image(systemName: "list.bullet.rectangle")
                    .font(.body)
                    .foregroundStyle(palette.secondaryInk)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Queue and saved queues")
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Formatting Helpers

    private var shuffleAccessibilityLabel: String {
        switch controller.shuffleMode {
        case .off: return String(localized: "Shuffle off")
        case .tracks: return String(localized: "Shuffle songs on")
        case .albums: return String(localized: "Shuffle albums on")
        }
    }

    private var repeatSymbolName: String {
        switch controller.repeatMode {
        case .off, .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    private var repeatAccessibilityLabel: String {
        switch controller.repeatMode {
        case .off: return String(localized: "Repeat off")
        case .all: return String(localized: "Repeat queue")
        case .one: return String(localized: "Repeat current song")
        }
    }
}

/// Sleep timer button isolated onto `MobilePlaybackClock` so 1-second countdown ticks
/// never invalidate `NowPlayingView` or the root shell.
private struct NowPlayingSleepTimerButton: View {
    @ObservedObject var clock: MobilePlaybackClock
    let mode: MobileSleepTimerMode
    let remainingSongs: Int?
    let isAccessibilitySize: Bool
    let accentColor: Color
    let secondaryColor: Color
    let onTap: () -> Void

    private var hasActiveTimer: Bool {
        mode != .off || remainingSongs != nil
    }

    private var accessibilityLabelText: String {
        if let songs = remainingSongs, songs > 0 {
            return String(localized: "Sleep timer, \(countText(songs, "song")) remaining")
        }
        if mode != .timed && mode != .off {
            return String(localized: "Sleep timer, \(mode.shortLabel)")
        }
        if let rem = clock.sleepTimerRemainingSeconds {
            return String(localized: "Sleep timer, \(SleepTimerSheet.spokenCountdown(rem)) remaining")
        }
        return String(localized: "Sleep timer")
    }

    var body: some View {
        Button(action: onTap) {
            Group {
                if let rem = clock.sleepTimerRemainingSeconds, !isAccessibilitySize {
                    Text(SleepTimerSheet.formatCountdown(rem))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(accentColor)
                        .frame(minWidth: 44, minHeight: 44)
                } else if let songs = remainingSongs, songs > 0, !isAccessibilitySize {
                    Text("\(songs) trk")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(accentColor)
                        .frame(minWidth: 44, minHeight: 44)
                } else if hasActiveTimer && !isAccessibilitySize {
                    Text("End")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(accentColor)
                        .frame(minWidth: 44, minHeight: 44)
                } else {
                    Image(systemName: hasActiveTimer ? "moon.zzz.fill" : "moon.zzz")
                        .font(.body)
                        .foregroundStyle(hasActiveTimer ? accentColor : secondaryColor)
                        .frame(width: 44, height: 44)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabelText)
    }
}

/// Scrubber isolated onto `MobilePlaybackClock` so 10 Hz playback updates never re-render parent chrome.
private struct NowPlayingScrubberView: View {
    @ObservedObject var clock: MobilePlaybackClock
    let trackIdentity: String
    let fallbackDuration: Double
    let playbackRate: Double
    let isLooping: Bool
    let abLoopStart: Double?
    let abLoopEnd: Double?
    let bookmarkPositions: [Double]
    let onPractice: () -> Void
    var onScrubbingChanged: ((Bool) -> Void)? = nil
    let onSeek: (Double) -> Void

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("audio.sonokeep.mobile.showTotalDuration.v1") private var showTotalDuration = false
    @State private var isScrubbing = false
    @State private var scrubTime: Double = 0.0

    private var effectiveDuration: Double {
        max(clock.duration, fallbackDuration)
    }

    private var displayedTime: Double {
        min(max(0.0, isScrubbing ? scrubTime : clock.currentTime), max(0.0, effectiveDuration))
    }

    var body: some View {
        VStack(spacing: -8) {
            StudioTimeline(
                value: Binding(
                    get: { displayedTime },
                    set: { scrubTime = $0 }
                ),
                in: 0...max(1.0, effectiveDuration),
                abLoopStart: abLoopStart, abLoopEnd: abLoopEnd,
                bookmarkPositions: bookmarkPositions,
                onEditingChanged: { editing in
                    isScrubbing = editing
                    onScrubbingChanged?(editing)
                    if editing {
                        scrubTime = clock.currentTime
                    }
                },
                onCommit: { target in
                    onSeek(target)
                }
            )
            .disabled(effectiveDuration <= 0)
            .accessibilityLabel("Playback position")
            .accessibilityAdjustableAction { direction in
                onSeek(min(effectiveDuration, max(0, displayedTime + (direction == .increment ? 15 : -15))))
            }
            .accessibilityValue("\(formatTime(displayedTime)) of \(formatTime(effectiveDuration))")

            HStack {
                Text(formatTime(displayedTime))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
                    .accessibilityLabel("Elapsed \(formatSpokenTime(displayedTime))")
                Spacer(minLength: 4)
                if playbackRate != 1 || isLooping || !bookmarkPositions.isEmpty {
                    Button(action: onPractice) {
                        HStack(spacing: 6) {
                            if playbackRate != 1 { Text(playbackRate.formatted() + "×") }
                            if isLooping { Text("A–B") }
                            if !bookmarkPositions.isEmpty {
                                Label("\(bookmarkPositions.count)", systemImage: "bookmark.fill")
                            }
                        }
                        .font(.caption.weight(.medium).monospacedDigit())
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(.quaternary, in: Capsule())
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Study and practice")
                    .accessibilityValue([
                        String(localized: "\(playbackRate.formatted()) times"),
                        isLooping ? String(localized: "Loop") : "",
                        countText(bookmarkPositions.count, "bookmark"),
                    ].filter { !$0.isEmpty }.joined(separator: ", "))
                    Spacer(minLength: 4)
                }
                Button {
                    showTotalDuration.toggle()
                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                } label: {
                    Text(showTotalDuration
                         ? formatTime(effectiveDuration)
                         : "-\(formatTime(max(0.0, effectiveDuration - displayedTime)))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showTotalDuration
                    ? "Total duration \(formatSpokenTime(effectiveDuration))"
                    : "Remaining \(formatSpokenTime(max(0.0, effectiveDuration - displayedTime)))")
                .accessibilityHint("Tap to toggle remaining time and total duration")
            }
            .padding(.horizontal, 9) // as far in as the timeline's own ends
        }
        .onChange(of: trackIdentity) { _, _ in
            isScrubbing = false
            onScrubbingChanged?(false)
            scrubTime = 0.0
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = max(0, Int(clamped: seconds.rounded(.down)))
        let mins = total / 60
        let secs = total % 60
        return secs < 10 ? "\(mins):0\(secs)" : "\(mins):\(secs)"
    }

    private func formatSpokenTime(_ seconds: Double) -> String {
        SleepTimerSheet.spokenCountdown(seconds)
    }
}

/// Dedicated Album Session side-break banner observing `MobileAlbumSessionController`
/// directly so side-progress ticks never invalidate `NowPlayingStage`.
private struct NowPlayingSideBreakBanner: View {
    @ObservedObject var sessionController: MobileAlbumSessionController
    let palette: MobileThemePalette
    let onContinue: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if let label = sessionController.pendingSideBreakLabel {
            // Beside the button, large text has room for a few letters on each line.
            let layout = typeSize >= .xxLarge
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 10))
            layout {
                HStack(spacing: 10) {
                    Image(systemName: "record.circle")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(palette.playerAccent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("End of side · Ready for \(label)")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(palette.primaryInk)
                            .lineLimit(typeSize >= .xxLarge ? nil : 3)
                            .fixedSize(horizontal: false, vertical: true)
                        if let glance = sessionController.formattedGlanceLine {
                            Text(glance)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button("Continue", action: onContinue)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .mobileProminentButtonTint()
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1) // like the message about an error
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(palette.separator, lineWidth: palette.hairlineWidth)
            )
            .padding(.bottom, 8)
            .accessibilityElement(children: .contain)
        }
    }
}

private struct NowPlayingLiveLyricsView: View {
    @ObservedObject var clock: MobilePlaybackClock
    @ObservedObject var controller: MobilePlaybackController
    let onShareCard: (UIImage) -> Void
    let onOpenTapSync: () -> Void

    var body: some View {
        LyricsView(
            lyrics: controller.currentLyrics,
            syncedLines: controller.parsedSyncedLyrics,
            currentTime: clock.currentTime,
            onSeek: { controller.seek(to: $0) },
            lyricsOffsetSeconds: controller.lyricsOffsetSeconds,
            onNudgeOffset: { controller.nudgeLyricsOffset(by: $0) },
            onResetOffset: { controller.resetLyricsOffset() },
            onOpenTapSync: onOpenTapSync,
            trackTitle: controller.currentTrack?.displayTitle,
            trackArtist: controller.currentTrack?.artistDisplay,
            trackID: controller.currentTrack?.id,
            onShareCard: onShareCard
        )
    }
}

/// "Artist · Album" on one line, or one under the other when that is too long. Never a line that ends in the dot.
struct MobileCreditLine: View {
    let text: String
    var alignment: HorizontalAlignment = .leading
    var oneLine = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let parts = text.components(separatedBy: " · ")
        let multiline: TextAlignment = alignment == .center ? .center : .leading
        if oneLine {
            // The album's name also stands at the top of the player, so the artist alone is enough when space is short.
            ViewThatFits(in: .horizontal) {
                Text(text).lineLimit(1)
                Text(parts[0]).lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
        } else if parts.count == 2 {
            let limit = typeSize.isAccessibilitySize ? nil : 1
            ViewThatFits(in: .horizontal) {
                Text(text).lineLimit(1)
                VStack(alignment: alignment, spacing: 1) {
                    Text(parts[0]).lineLimit(limit).fixedSize(horizontal: false, vertical: true)
                    Text(parts[1]).lineLimit(limit).fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(multiline)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
        } else {
            Text(text)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                .multilineTextAlignment(multiline)
        }
    }
}

/// The artist under the title is one line of text. It answers to a finger around it too, without taking more room.
private struct CreditButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
            .padding(.vertical, -11)
    }
}

/// A short answer over the player that goes away by itself.
struct ArtworkFeedback: Identifiable {
    let id = UUID()
    let text: String
    let symbol: String

    /// Changes shuffle or repeat. During an Album Session both are locked, and the answer says so.
    @MainActor
    static func changingOrder(of player: MobilePlaybackController, _ change: () -> Void) -> ArtworkFeedback? {
        let shuffle = player.shuffleMode, repeats = player.repeatMode
        change()
        guard player.albumSessionController.isSessionActive,
              player.shuffleMode == shuffle, player.repeatMode == repeats else { return nil }
        return ArtworkFeedback(text: String(localized: "An Album Session plays in order."), symbol: "record.circle")
    }

    @MainActor
    static func addingBookmark(at seconds: Double, in player: MobilePlaybackController) async -> ArtworkFeedback? {
        if let bookmark = await player.addBookmark(at: seconds),
           player.currentTrackBookmarks.contains(where: { $0.id == bookmark.id }) {
            return ArtworkFeedback(text: String(localized: "Bookmark added"), symbol: "bookmark.fill")
        }
        return player.markProblem.map { ArtworkFeedback(text: $0, symbol: "exclamationmark.triangle") }
    }
}

struct ShowsArtworkFeedback: ViewModifier {
    @Binding var feedback: ArtworkFeedback?
    var isShown = true

    func body(content: Content) -> some View {
        content.overlay {
            if isShown, let feedback {
                Label(feedback.text, systemImage: feedback.symbol)
                    .font(.headline)
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(.regularMaterial, in: Capsule())
                    .allowsHitTesting(false)
                    .task(id: feedback.id) {
                        UIAccessibility.post(notification: .announcement, argument: feedback.text)
                        do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
                        self.feedback = nil
                    }
            }
        }
    }
}

/// The same for an iPad window: its player, the small player and the keyboard all answer in one place.
struct ShowsPlayerAnswers: ViewModifier {
    @Bindable var workspace: IPadWorkspacePresentation
    var isShown = true

    func body(content: Content) -> some View {
        content.modifier(ShowsArtworkFeedback(feedback: $workspace.playerAnswer, isShown: isShown))
    }
}

struct ArtworkGestures: ViewModifier {
    let preferences: MobileGesturePreferences
    let perform: (MobileArtworkGestureAction, Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var motion = Motion()

    private struct Motion {
        var horizontal: Bool?
        var offset: CGFloat = 0
    }

    func body(content: Content) -> some View {
        content
            .offset(x: reduceMotion ? 0 : motion.offset)
            .animation(reduceMotion || motion.horizontal != nil ? nil : .spring(duration: 0.28), value: motion.offset)
            .contentShape(Rectangle())
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.55, maximumDistance: 12)
                    .onEnded { _ in perform(preferences.longPressAction, false) }
                    .exclusively(before: swipe)
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { perform(preferences.doubleTapAction, false) })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Album artwork")
            .accessibilityActions {
                if preferences.doubleTapAction != .none {
                    Button(preferences.doubleTapAction.displayName) { perform(preferences.doubleTapAction, false) }
                }
                if preferences.longPressAction != .none && preferences.longPressAction != preferences.doubleTapAction {
                    Button(preferences.longPressAction.displayName) { perform(preferences.longPressAction, false) }
                }
            }
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .global)
            .updating($motion) { drag, state, _ in
                guard preferences.swipeHorizontalAction != .none else { return }
                let delta = drag.translation
                if state.horizontal == nil { state.horizontal = abs(delta.width) > abs(delta.height) * 1.4 }
                if state.horizontal == true { state.offset = min(36, max(-36, delta.width * 0.28)) }
            }
            .onEnded { drag in
                let delta = drag.translation
                // `motion` is already back at its start here, so the direction is judged again.
                guard preferences.swipeHorizontalAction != .none, abs(delta.width) >= 64,
                      abs(delta.width) > abs(delta.height) * 1.4 else { return }
                perform(preferences.swipeHorizontalAction, delta.width > 0)
            }
    }
}
