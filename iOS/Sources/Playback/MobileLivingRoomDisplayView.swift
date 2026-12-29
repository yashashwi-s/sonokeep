import SwiftUI
import UIKit
import SonoKeepAudio
import SonoKeepCore

// MARK: - Living-Room StandBy Kiosk Display (100% Free, iOS 17+ / iPadOS 17+)

/// Full-screen, zero-chrome Living-Room StandBy Display for an iPad propped beside a stereo/DAC
/// or an iPhone on a bedside StandBy dock. 100% free with OLED Night Mode, live Libretto lyrics,
/// album technical colophon, real-time LUFS-S / Phase telemetry, and auto-hiding tap controls.
public struct MobileLivingRoomDisplayView: View {
    @ObservedObject public var controller: MobilePlaybackController
    public let isExternalDisplay: Bool

    @AppStorage("sonokeep.livingRoom.nightMode") private var nightMode = false
    @AppStorage("sonokeep.livingRoom.keepAwake") private var keepAwake = true
    @AppStorage("sonokeep.livingRoom.showLyrics") private var showLyrics = true

    @Environment(\.dismiss) private var dismiss
    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobileThemePalette) private var environmentPalette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase

    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .largeTitle) private var titleScale: CGFloat = 1
    @ScaledMetric(relativeTo: .title2) private var artistScale: CGFloat = 1
    @State private var controlsVisible = false
    @State private var autoHideTask: Task<Void, Never>?
    @State private var idleTimerToken = UUID()

    public init(
        controller: MobilePlaybackController,
        isExternalDisplay: Bool = false
    ) {
        self.controller = controller
        self.isExternalDisplay = isExternalDisplay
    }

    private var isVoiceOverActive: Bool {
        voiceOverEnabled || UIAccessibility.isVoiceOverRunning
    }

    private var showsControls: Bool {
        !isExternalDisplay && (controlsVisible || isVoiceOverActive)
    }
    private var externalHUDBottomClearance: CGFloat {
        isExternalDisplay ? 76 : 0
    }
    /// The roomy sizes. A television is read from the sofa, whatever device feeds it.
    private var isPad: Bool { isExternalDisplay || UIDevice.current.userInterfaceIdiom == .pad }

    private var syncedLines: [SyncedLyricLine] {
        if !controller.parsedSyncedLyrics.isEmpty {
            return controller.parsedSyncedLyrics
        }
        return controller.currentLyrics.parsedSyncedLines
    }

    private var plainLyricsText: String? {
        guard let text = controller.currentLyrics.plainText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return nil
        }
        return text
    }

    private var hasAnyLyrics: Bool {
        !syncedLines.isEmpty || plainLyricsText != nil
    }

    private var upNextTrack: Track? {
        let queue = controller.queue
        guard !queue.isEmpty else { return nil }
        let nextIndex = controller.currentQueueIndex + 1
        if queue.indices.contains(nextIndex) {
            return queue[nextIndex]
        }
        if controller.repeatMode == .all, queue.count > 1 {
            return queue.first
        }
        return nil
    }

    private var canSkipForward: Bool {
        controller.currentTrack != nil
            && (controller.currentQueueIndex + 1 < controller.queue.count || controller.repeatMode == .all)
    }

    private var resolvedPalette: LivingRoomPalette {
        if nightMode {
            return .oledNight
        }
        let stageTheme = MobileStageTheme(
            settings: studio.value,
            dark: colorScheme == .dark,
            seed: controller.artworkSeed,
            flags: environmentPalette.studio.accessibility
        )
        return LivingRoomPalette(stageTheme: stageTheme)
    }

    public var body: some View {
        let palette = resolvedPalette
        let pixel = MobileDesignTokens.hairlineWidth(displayScale: displayScale, increaseContrast: contrast == .increased)

        ZStack {
            backgroundSurface(palette: palette)
                .ignoresSafeArea()

            GeometryReader { proxy in
                let size = proxy.size
                let isLandscapeWide = size.width > size.height
                    && size.width >= 560
                    && !typeSize.isAccessibilitySize

                ZStack {
                    if let track = controller.currentTrack {
                        if isLandscapeWide {
                            landscapeDisplay(track: track, size: size, palette: palette, hairline: pixel)
                        } else {
                            portraitDisplay(track: track, size: size, palette: palette, hairline: pixel)
                        }
                    } else {
                        standbyEmptyState(palette: palette)
                    }
                }
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
                .onTapGesture {
                    handleCanvasTap()
                }
                .background {
                    // The Close button hides after a while. Escape has to work all the time.
                    if !isExternalDisplay {
                        Button("Close") {
                            restoreIdleTimer()
                            dismiss()
                        }
                        .keyboardShortcut(.cancelAction)
                        .opacity(0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .top) {
                    if showsControls {
                        topControlBar(size: size, palette: palette, hairline: pixel)
                            .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
                    }
                }
                .overlay(alignment: .bottom) {
                    if showsControls {
                        bottomTransportOverlay(palette: palette, hairline: pixel)
                            .padding(.bottom, isLandscapeWide ? 82 : 96)
                            .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .bottom)))
                    }
                }
            }
        }
        .foregroundStyle(palette.primaryInk)
        .environment(\.colorScheme, palette.isDark ? .dark : .light)
        .preferredColorScheme(nightMode ? .dark : nil)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            applyIdleTimerPolicy()
            if !isExternalDisplay && isVoiceOverActive {
                autoHideTask?.cancel()
                controlsVisible = true
            }
        }
        .onChange(of: keepAwake) { _, _ in
            applyIdleTimerPolicy()
        }
        .onChange(of: controller.isPlaying) { _, _ in
            applyIdleTimerPolicy()
        }
        .onChange(of: scenePhase) { _, next in
            if next == .active || isExternalDisplay {
                applyIdleTimerPolicy()
            } else {
                restoreIdleTimer()
            }
        }
        .onChange(of: voiceOverEnabled) { _, active in
            guard !isExternalDisplay else { return }
            if active {
                autoHideTask?.cancel()
                setControlsVisible(true)
            } else if controlsVisible {
                scheduleAutoHide()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)) { _ in
            guard !isExternalDisplay else { return }
            if UIAccessibility.isVoiceOverRunning {
                autoHideTask?.cancel()
                setControlsVisible(true)
            } else if controlsVisible {
                scheduleAutoHide()
            }
        }
        .onDisappear {
            autoHideTask?.cancel()
            autoHideTask = nil
            restoreIdleTimer()
        }
    }

    // MARK: - Background Surface

    @ViewBuilder
    private func backgroundSurface(palette: LivingRoomPalette) -> some View {
        if palette.gradient.isEmpty {
            palette.canvas
        } else {
            LinearGradient(
                colors: palette.gradient,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    // MARK: - Landscape / iPad Wide Layout

    private func landscapeDisplay(
        track: Track,
        size: CGSize,
        palette: LivingRoomPalette,
        hairline: CGFloat
    ) -> some View {
        let outerHPad: CGFloat = isPad ? 32 : 20
        let topPad: CGFloat = isPad ? 32 : 16
        let columnGap: CGFloat = isPad ? 32 : 24
        let footerReserve: CGFloat = (showsControls ? 96 : 52) + externalHUDBottomClearance
        let availableHeight = max(96, size.height - topPad - footerReserve - 12)
        let contentWidth = max(64, size.width - 2 * outerHPad)
        let artEdge = max(64, min(contentWidth * 0.42, size.height * 0.78, availableHeight))
        let hasLyrics = showLyrics && hasAnyLyrics

        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: columnGap) {
                museumArtwork(track: track, edge: artEdge, palette: palette, hairline: hairline)
                    .frame(width: artEdge, height: artEdge)

                VStack(alignment: .leading, spacing: isPad ? 16 : 8) {
                    editorialHeader(
                        track: track,
                        palette: palette,
                        alignment: .leading,
                        titleSize: isPad ? 44 : 30,
                        artistSize: isPad ? 24 : 19,
                        albumSize: isPad ? 15 : 13,
                        titleLines: hasLyrics || showsControls ? 2 : 3
                    )

                    if hasLyrics && !syncedLines.isEmpty && !showsControls {
                        LivingRoomCompactLyricPair(
                            clock: controller.clock,
                            lines: syncedLines,
                            offset: controller.lyricsOffsetSeconds,
                            palette: palette,
                            compact: !isPad,
                            leading: true
                        )
                    } else if hasLyrics {
                        LivingRoomLyricsRail(
                            clock: controller.clock,
                            trackID: track.id,
                            lines: syncedLines,
                            plainText: plainLyricsText,
                            offset: controller.lyricsOffsetSeconds,
                            palette: palette,
                            wide: isPad,
                            isInteractive: !isExternalDisplay,
                            onSeek: { timestamp in
                                controller.seek(to: timestamp)
                                if controlsVisible { recordControlInteraction() }
                            }
                        )
                    } else if showsControls {
                        LivingRoomTechnicalColophon(
                            track: track,
                            telemetry: controller.telemetry,
                            palette: palette,
                            hairline: hairline,
                            compact: !isPad
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: availableHeight, alignment: .leading)
            }
            .padding(.horizontal, outerHPad)
            .padding(.top, topPad)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            bottomTelemetryFooter(
                track: track,
                palette: palette,
                hairline: hairline,
                horizontalPadding: outerHPad,
                compact: !isPad
            )
        }
    }

    // MARK: - Portrait / Compact iPhone Layout

    @ViewBuilder
    private func portraitDisplay(
        track: Track,
        size: CGSize,
        palette: LivingRoomPalette,
        hairline: CGFloat
    ) -> some View {
        let needsScroll = typeSize.isAccessibilitySize || size.height < 520
        let hPad: CGFloat = isPad ? 32 : 20
        let maxArtEdge = needsScroll
            ? max(64, min(size.width - hPad * 2, 240)) // the first layout can be asked with no width at all
            : max(140, min(size.width - hPad * 2, size.height * 0.40, 380))

        if needsScroll {
            ScrollView {
                VStack(spacing: 18) {
                    museumArtwork(track: track, edge: maxArtEdge, palette: palette, hairline: hairline)
                        .frame(width: maxArtEdge, height: maxArtEdge)

                    editorialHeader(
                        track: track,
                        palette: palette,
                        alignment: .center,
                        titleSize: 22,
                        artistSize: 16,
                        albumSize: 13
                    )

                    portraitMiddleContent(track: track, palette: palette, hairline: hairline, compactHeight: true)

                    bottomTelemetryFooter(
                        track: track,
                        palette: palette,
                        hairline: hairline,
                        horizontalPadding: 0,
                        compact: true
                    )
                }
                .padding(.horizontal, hPad)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, minHeight: size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        } else {
            VStack(spacing: 0) {
                Spacer(minLength: 16)

                museumArtwork(track: track, edge: maxArtEdge, palette: palette, hairline: hairline)
                    .frame(width: maxArtEdge, height: maxArtEdge)

                Spacer(minLength: 16)

                editorialHeader(
                    track: track,
                    palette: palette,
                    alignment: .center,
                    titleSize: size.width >= 500 ? 28 : 23,
                    artistSize: size.width >= 500 ? 19 : 16,
                    albumSize: size.width >= 500 ? 15 : 13,
                    titleLines: (showLyrics && hasAnyLyrics) || showsControls ? 2 : 3
                )
                .padding(.horizontal, hPad)

                Spacer(minLength: 14)

                portraitMiddleContent(
                    track: track,
                    palette: palette,
                    hairline: hairline,
                    compactHeight: size.height < 680
                )
                .padding(.horizontal, hPad)

                Spacer(minLength: 16)

                bottomTelemetryFooter(
                    track: track,
                    palette: palette,
                    hairline: hairline,
                    horizontalPadding: hPad,
                    compact: true
                )
            }
        }
    }

    @ViewBuilder
    private func portraitMiddleContent(
        track: Track,
        palette: LivingRoomPalette,
        hairline: CGFloat,
        compactHeight: Bool
    ) -> some View {
        if showLyrics && !syncedLines.isEmpty {
            LivingRoomCompactLyricPair(
                clock: controller.clock,
                lines: syncedLines,
                offset: controller.lyricsOffsetSeconds,
                palette: palette,
                compact: compactHeight
            )
        } else if showLyrics, let plain = plainLyricsText {
            let firstLines = LibrettoLayout.stanzas(lines: [], plainText: plain)
                .flatMap(\.lines)
                .prefix(2)
                .map(\.text)
                .joined(separator: "\n")
            if !firstLines.isEmpty {
                Text(firstLines)
                    .font(.system(size: compactHeight ? 15 : 17, design: palette.usesSerif ? .serif : .default))
                    .foregroundStyle(palette.secondaryInk)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(maxWidth: 420)
            }
        } else if showsControls {
            let whisper = compactColophonWhisper(for: track)
            if !whisper.isEmpty {
                VStack(spacing: 8) {
                    Rectangle()
                        .fill(palette.hairline)
                        .frame(width: 48, height: hairline)
                    Text(whisper)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: - Museum-Framed Album Artwork

    private func museumArtwork(
        track: Track,
        edge: CGFloat,
        palette: LivingRoomPalette,
        hairline: CGFloat
    ) -> some View {
        let frameStyle = studio.value.artworkFrame
        let cornerRadius: CGFloat = frameStyle == .clean ? 4 : environmentPalette.radius

        return MobileFramedArtwork(
            style: frameStyle,
            slotSize: edge,
            cleanCornerRadius: cornerRadius,
            artworkPrimary: nightMode ? nil : controller.artworkSeed?.primary,
            accentColor: palette.accentSRGB,
            isDarkOverride: palette.isDark,
            inkOverride: palette.primaryInkSRGB
        ) {
            if let image = controller.currentArtworkImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.canvas)
            } else {
                MobileGeometricSleeveFallback(
                    canvas: palette.canvas,
                    surface: palette.surface,
                    ink: palette.primaryInk,
                    detail: palette.secondaryInk,
                    accent: palette.accent,
                    hairline: palette.hairline,
                    typography: palette.usesSerif ? .editorialSerif : .system
                )
            }
        }
        .overlay {
            if frameStyle == .clean {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: hairline)
            }
        }
        .opacity(palette.artworkOpacity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(artworkAccessibilityLabel(for: track))
    }

    private func artworkAccessibilityLabel(for track: Track) -> String {
        let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        if !album.isEmpty {
            return String(localized: "Album artwork for \(album)")
        }
        return String(localized: "Artwork for \(track.displayTitle)")
    }

    // MARK: - Editorial Typography Header

    private func editorialHeader(
        track: Track,
        palette: LivingRoomPalette,
        alignment: HorizontalAlignment,
        titleSize: CGFloat,
        artistSize: CGFloat,
        albumSize: CGFloat,
        titleLines: Int = 2
    ) -> some View {
        let textAlignment: TextAlignment = alignment == .center ? .center : .leading
        let problem = controller.silenceReason
        let artistName = track.artistDisplay.isEmpty ? String(localized: "Unknown Artist") : track.artistDisplay
        let artist = problem ?? artistName
        let albumLine = formattedAlbumYearLine(for: track)

        return VStack(alignment: alignment, spacing: 4) {
            Text(track.displayTitle)
                .font(environmentPalette.studio.customFonts.headings.isCustom
                      ? environmentPalette.headingFont(.largeTitle, baseSize: titleSize)
                      : .system(size: titleSize * titleScale, weight: .semibold,
                                design: palette.usesSerif ? .serif : .default))
                .tracking(-0.3)
                .foregroundStyle(palette.primaryInk)
                .multilineTextAlignment(textAlignment)
                .lineLimit(typeSize.isAccessibilitySize ? nil : titleLines)

            Text(artist)
                .font(environmentPalette.studio.customFonts.body.isCustom
                      ? environmentPalette.bodyFont(.title2, baseSize: artistSize)
                      : .system(size: artistSize * artistScale, weight: .regular))
                .foregroundStyle(palette.secondaryInk)
                .multilineTextAlignment(textAlignment)
                .lineLimit(typeSize.isAccessibilitySize ? nil : (problem == nil ? 1 : 3))

            if !albumLine.isEmpty && (alignment == .center || isPad || !hasAnyLyrics) {
                Text(albumLine)
                    .font(environmentPalette.studio.customFonts.body.isCustom
                          ? environmentPalette.captionFont(.footnote, baseSize: albumSize)
                          : .system(size: albumSize * artistScale, weight: .regular))
                    .foregroundStyle(palette.tertiaryInk)
                    .multilineTextAlignment(textAlignment)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            }

            LivingRoomSessionSideLine(
                sessionController: controller.albumSessionController,
                palette: palette,
                textAlignment: textAlignment
            )
        }
        .frame(maxWidth: .infinity, alignment: alignment == .center ? .center : .leading)
        .accessibilityElement(children: .combine)
    }

    private func formattedAlbumYearLine(for track: Track) -> String {
        let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        let year = track.year.map(String.init)
        switch (album.isEmpty, year) {
        case (false, let y?): return "\(album) · \(y)"
        case (false, nil): return album
        case (true, let y?): return y
        case (true, nil): return ""
        }
    }

    private func compactColophonWhisper(for track: Track) -> String {
        let telemetry = controller.telemetry
        var parts: [String] = []
        let codec = telemetry.codecName.trimmingCharacters(in: .whitespacesAndNewlines)
        let formatName = codec.isEmpty ? track.format.displayName : codec
        if !formatName.isEmpty { parts.append(formatName) }
        let bits = telemetry.bitDepth > 0 ? telemetry.bitDepth : (track.storedBitDepth ?? 0)
        let rate = telemetry.sampleRateHz > 0 ? telemetry.sampleRateHz : track.sampleRate
        if telemetry.isDSDSource, let dsd = telemetry.dsdRateLabel, !dsd.isEmpty {
            parts.append(dsd)
        } else if bits > 0 && rate > 0 {
            parts.append("\(bits)-bit / \(MobileDesignTokens.formatSampleRate(hz: rate))")
        } else if rate > 0 {
            parts.append(MobileDesignTokens.formatSampleRate(hz: rate))
        }
        if let dr = track.dynamicRangeDR {
            parts.append("DR\(dr)")
        }
        if let label = track.recordLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            parts.append(label)
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Bottom Hairline Telemetry Footer

    private func bottomTelemetryFooter(
        track: Track,
        palette: LivingRoomPalette,
        hairline: CGFloat,
        horizontalPadding: CGFloat,
        compact: Bool
    ) -> some View {
        let telemetry = controller.telemetry
        let verdict = telemetry.signalPathVerdict
        let badge = telemetry.formattedBadge.isEmpty
            ? compactColophonWhisper(for: track)
            : telemetry.formattedBadge

        return VStack(spacing: compact ? 8 : 10) {
            LivingRoomProgressBar(
                clock: controller.clock,
                fallbackDuration: track.effectiveDurationSeconds,
                palette: palette
            )

            if showsControls && compact {
                VStack(spacing: 5) {
                    HStack(spacing: 8) {
                        signalPathLabel(badge: badge, verdict: verdict, hasRate: telemetry.sampleRateHz > 0, palette: palette)
                        Spacer(minLength: 8)
                        LivingRoomLiveMetersStrip(controller: controller, palette: palette)
                    }
                    if let next = upNextTrack {
                        upNextWhisper(next, palette: palette)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else if showsControls {
                HStack(spacing: 16) {
                    signalPathLabel(badge: badge, verdict: verdict, hasRate: telemetry.sampleRateHz > 0, palette: palette)
                    Rectangle()
                        .fill(palette.hairline)
                        .frame(width: hairline, height: 12)
                    LivingRoomLiveMetersStrip(controller: controller, palette: palette)
                    Spacer(minLength: 12)
                    if let next = upNextTrack {
                        upNextWhisper(next, palette: palette)
                    }
                }
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, 10)
        .padding(.bottom, (compact ? 14 : 20) + externalHUDBottomClearance)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(palette.hairline)
                .frame(height: hairline)
        }
    }

    private func signalPathLabel(
        badge: String,
        verdict: MobileSignalPathVerdict,
        hasRate: Bool,
        palette: LivingRoomPalette
    ) -> some View {
        let dotColor: Color = nightMode
            ? palette.accent.opacity(hasRate ? 0.85 : 0.40)
            : (hasRate ? verdict.indicatorColor : palette.secondaryInk)

        return HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)

            Text(badge.isEmpty ? String(localized: "Signal Path") : badge)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(palette.secondaryInk)
                .lineLimit(1)
                .truncationMode(.tail)

            if differentiateWithoutColor && hasRate {
                Text("· \(verdict.displayName)")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(palette.tertiaryInk)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Signal path")
        .accessibilityValue(hasRate ? "\(verdict.displayName), \(badge)" : badge)
    }

    private func upNextWhisper(_ next: Track, palette: LivingRoomPalette) -> some View {
        let artist = next.artistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = artist.isEmpty ? next.displayTitle : "\(next.displayTitle) — \(artist)"
        return HStack(spacing: 5) {
            Text("UP NEXT")
                .font(.caption2.weight(.semibold).monospaced())
                .foregroundStyle(palette.tertiaryInk)
            Text(summary)
                .font(.caption2)
                .foregroundStyle(palette.secondaryInk)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Up next, \(summary)")
    }

    // MARK: - StandBy Empty State

    private func standbyEmptyState(palette: LivingRoomPalette) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "hifispeaker.2")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(palette.secondaryInk)
                .accessibilityHidden(true)
            Text("Living-Room StandBy")
                .font(palette.usesSerif ? .system(.title2, design: .serif, weight: .semibold) : .title2.weight(.semibold))
                .foregroundStyle(palette.primaryInk)
            Text("Play a song to see its cover, live lyrics and sound levels here.")
                .font(.subheadline)
                .foregroundStyle(palette.secondaryInk)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
        .padding(32)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Auto-Hiding Translucent Control Bars

    private func topControlBar(
        size: CGSize,
        palette: LivingRoomPalette,
        hairline: CGFloat
    ) -> some View {
        let showTextLabels = size.width >= 600 && !typeSize.isAccessibilitySize

        return HStack(spacing: 8) {
            overlayButton(
                symbol: "xmark",
                label: showTextLabels ? "Close" : nil,
                accessibilityLabel: "Close Living-Room Display",
                isActive: false,
                palette: palette,
                hairline: hairline
            ) {
                restoreIdleTimer()
                dismiss()
            }

            Spacer(minLength: 8)

            overlayButton(
                symbol: nightMode ? "moon.fill" : "moon",
                label: showTextLabels ? "Night" : nil,
                accessibilityLabel: "OLED Night Mode",
                accessibilityValue: nightMode ? "On" : "Off",
                isActive: nightMode,
                palette: palette,
                hairline: hairline
            ) {
                nightMode.toggle()
                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                recordControlInteraction()
            }

            overlayButton(
                symbol: showLyrics ? "quote.bubble.fill" : "photo.artframe",
                label: showTextLabels ? (showLyrics ? "Lyrics" : "Gallery") : nil,
                accessibilityLabel: showLyrics ? "Lyrics mode, switch to Gallery colophon" : "Gallery mode, switch to Live Lyrics",
                accessibilityValue: showLyrics ? "Lyrics" : "Gallery",
                isActive: showLyrics,
                palette: palette,
                hairline: hairline
            ) {
                showLyrics.toggle()
                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                recordControlInteraction()
            }

            overlayButton(
                symbol: keepAwake ? "sun.max.fill" : "sun.max",
                label: showTextLabels ? "Awake" : nil,
                accessibilityLabel: "Keep Screen Awake",
                accessibilityValue: keepAwake ? "On" : "Off",
                isActive: keepAwake,
                palette: palette,
                hairline: hairline
            ) {
                keepAwake.toggle()
                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                recordControlInteraction()
            }
        }
        .padding(.horizontal, size.width >= 600 ? 28 : 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .background(
            LinearGradient(
                colors: [
                    palette.canvas.opacity(nightMode ? 0.96 : 0.88),
                    palette.canvas.opacity(0.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        )
    }

    private func bottomTransportOverlay(
        palette: LivingRoomPalette,
        hairline: CGFloat
    ) -> some View {
        HStack(spacing: 12) {
            Button {
                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                recordControlInteraction()
                Task { await controller.previousTrack() }
            } label: {
                Image(systemName: "backward.fill")
                    .font(.title3)
                    .foregroundStyle(palette.primaryInk)
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(controller.currentTrack == nil)
            .accessibilityLabel("Previous song")

            Button {
                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                recordControlInteraction()
                controller.togglePlayPause()
            } label: {
                Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(palette.canvas)
                    .frame(width: 52, height: 52)
                    .background(palette.primaryInk, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(controller.currentTrack == nil)
            .accessibilityLabel(controller.isPlaying ? "Pause" : "Play")

            Button {
                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                recordControlInteraction()
                Task { await controller.nextTrack() }
            } label: {
                Image(systemName: "forward.fill")
                    .font(.title3)
                    .foregroundStyle(canSkipForward ? palette.primaryInk : palette.tertiaryInk)
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canSkipForward)
            .accessibilityLabel("Next song")

            Rectangle()
                .fill(palette.hairline)
                .frame(width: hairline, height: 22)
                .accessibilityHidden(true)

            Button {
                let nextLoved = !controller.isCurrentTrackLoved
                MobileHaptics.loveToggled(isLoved: nextLoved, reduceMotion: reduceMotion)
                recordControlInteraction()
                Task { await controller.toggleLoveCurrentTrack() }
            } label: {
                Image(systemName: controller.isCurrentTrackLoved ? "heart.fill" : "heart")
                    .font(.body)
                    .foregroundStyle(controller.isCurrentTrackLoved ? palette.accent : palette.secondaryInk)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(controller.currentTrack == nil)
            .accessibilityLabel(controller.isCurrentTrackLoved ? "Remove from Loved" : "Love Song")
            .accessibilityAddTraits(controller.isCurrentTrackLoved ? [.isSelected] : [])
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background {
            if nightMode {
                Capsule().fill(palette.controlFill)
            } else {
                Capsule().fill(.ultraThinMaterial)
            }
        }
        .overlay {
            Capsule()
                .strokeBorder(palette.hairline, lineWidth: hairline)
        }
    }

    private func overlayButton(
        symbol: String,
        label: LocalizedStringKey?,
        accessibilityLabel: LocalizedStringKey,
        accessibilityValue: LocalizedStringKey? = nil,
        isActive: Bool,
        palette: LivingRoomPalette,
        hairline: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.subheadline.weight(.semibold))
                if let label {
                    Text(label)
                        .font(.caption.weight(.semibold))
                }
            }
            .foregroundStyle(isActive ? palette.primaryInk : palette.secondaryInk)
            .padding(.horizontal, label == nil ? 0 : 14)
            .frame(minWidth: 44, minHeight: 44)
            .background {
                if nightMode {
                    Capsule().fill(isActive ? palette.activeControlFill : palette.controlFill)
                } else {
                    Capsule().fill(.ultraThinMaterial)
                }
            }
            .overlay {
                Capsule()
                    .strokeBorder(
                        isActive ? palette.accent.opacity(0.65) : palette.hairline,
                        lineWidth: isActive ? max(hairline * 2, 1.0) : hairline
                    )
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue ?? LocalizedStringKey(""))
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }

    // MARK: - Interaction, Auto-Hide & Idle Timer Helpers

    private func handleCanvasTap() {
        guard !isExternalDisplay else { return }
        if isVoiceOverActive {
            autoHideTask?.cancel()
            setControlsVisible(true)
            return
        }
        let nextVisible = !controlsVisible
        setControlsVisible(nextVisible)
        if nextVisible {
            scheduleAutoHide()
        } else {
            autoHideTask?.cancel()
            autoHideTask = nil
        }
    }

    private func recordControlInteraction() {
        guard !isVoiceOverActive else {
            autoHideTask?.cancel()
            return
        }
        if !controlsVisible {
            setControlsVisible(true)
        }
        scheduleAutoHide()
    }

    private func scheduleAutoHide() {
        autoHideTask?.cancel()
        guard !isVoiceOverActive else { return }
        autoHideTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(4))
            } catch {
                return
            }
            guard !Task.isCancelled, !isVoiceOverActive else { return }
            setControlsVisible(false)
        }
    }

    private func setControlsVisible(_ visible: Bool) {
        if reduceMotion {
            controlsVisible = visible
        } else {
            withAnimation(.easeInOut(duration: 0.22)) {
                controlsVisible = visible
            }
        }
    }

    /// Another screen has no useful scene phase of its own; it counts for as long as it is plugged in.
    static func keepsAwake(wanted: Bool, playing: Bool, sceneIsActive: Bool, onOtherScreen: Bool, otherScreenIsThere: Bool) -> Bool {
        wanted && playing && (onOtherScreen ? otherScreenIsThere : sceneIsActive)
    }

    private var awakeToken: UUID {
        isExternalDisplay ? MobileExternalDisplayCoordinator.shared.awakeToken : idleTimerToken
    }

    private func applyIdleTimerPolicy() {
        let awake = Self.keepsAwake(
            wanted: keepAwake,
            playing: controller.isPlaying,
            sceneIsActive: scenePhase == .active,
            onOtherScreen: isExternalDisplay,
            otherScreenIsThere: MobileExternalDisplayCoordinator.shared.isExternalDisplayConnected
        )
        SharedIdleTimerCoordinator.shared.setKeepAwake(awake, token: awakeToken)
    }

    private func restoreIdleTimer() {
        SharedIdleTimerCoordinator.shared.release(token: awakeToken)
    }
}

// MARK: - Living-Room Palette

private struct LivingRoomPalette: Equatable {
    let canvas: Color
    let surface: Color
    let controlFill: Color
    let activeControlFill: Color
    let primaryInk: Color
    let secondaryInk: Color
    let tertiaryInk: Color
    let hairline: Color
    let accent: Color
    let accentSRGB: StudioSRGB
    let primaryInkSRGB: StudioSRGB
    let gradient: [Color]
    let isDark: Bool
    let artworkOpacity: Double
    let usesSerif: Bool

    static var oledNight: LivingRoomPalette {
        let amberPrimarySRGB = StudioSRGB(hex: "#D8C8A8") ?? StudioSRGB(r: 216, g: 200, b: 168)
        let amberSecondarySRGB = StudioSRGB(hex: "#9A8B70") ?? StudioSRGB(r: 154, g: 139, b: 112)
        return LivingRoomPalette(
            canvas: .black,
            surface: Color(red: 0.04, green: 0.036, blue: 0.03),
            controlFill: Color(red: 0.07, green: 0.062, blue: 0.052).opacity(0.94),
            activeControlFill: Color(red: 0.14, green: 0.122, blue: 0.095).opacity(0.96),
            primaryInk: amberPrimarySRGB.color,
            secondaryInk: amberSecondarySRGB.color,
            tertiaryInk: amberSecondarySRGB.color,
            hairline: amberPrimarySRGB.color.opacity(0.20),
            accent: amberPrimarySRGB.color,
            accentSRGB: amberPrimarySRGB,
            primaryInkSRGB: amberPrimarySRGB,
            gradient: [],
            isDark: true,
            artworkOpacity: 0.72,
            usesSerif: false
        )
    }

    init(
        canvas: Color,
        surface: Color,
        controlFill: Color,
        activeControlFill: Color,
        primaryInk: Color,
        secondaryInk: Color,
        tertiaryInk: Color,
        hairline: Color,
        accent: Color,
        accentSRGB: StudioSRGB,
        primaryInkSRGB: StudioSRGB,
        gradient: [Color],
        isDark: Bool,
        artworkOpacity: Double,
        usesSerif: Bool
    ) {
        self.canvas = canvas
        self.surface = surface
        self.controlFill = controlFill
        self.activeControlFill = activeControlFill
        self.primaryInk = primaryInk
        self.secondaryInk = secondaryInk
        self.tertiaryInk = tertiaryInk
        self.hairline = hairline
        self.accent = accent
        self.accentSRGB = accentSRGB
        self.primaryInkSRGB = primaryInkSRGB
        self.gradient = gradient
        self.isDark = isDark
        self.artworkOpacity = artworkOpacity
        self.usesSerif = usesSerif
    }

    init(stageTheme: MobileStageTheme) {
        let p = stageTheme.palette
        self.canvas = stageTheme.canvas
        self.surface = p.surfaceBackground
        self.controlFill = p.surfaceBackground.opacity(0.86)
        self.activeControlFill = p.selectionBackground
        self.primaryInk = stageTheme.ink
        self.secondaryInk = p.secondaryInk
        self.tertiaryInk = p.tertiaryInk
        self.hairline = p.separator
        self.accent = p.playerAccent
        self.accentSRGB = p.studio.accent.fill
        self.primaryInkSRGB = p.studio.surfaces.text
        self.gradient = stageTheme.gradient
        self.isDark = stageTheme.scheme == .dark
        self.artworkOpacity = 1.0
        self.usesSerif = stageTheme.paper || p.studio.typography == .editorialSerif
    }
}

// MARK: - Isolated Clock-Driven Progress Bar

private struct LivingRoomProgressBar: View {
    @ObservedObject var clock: MobilePlaybackClock
    let fallbackDuration: Double
    let palette: LivingRoomPalette

    private var effectiveDuration: Double {
        max(clock.duration, fallbackDuration)
    }

    private var elapsed: Double {
        min(max(0, clock.currentTime), max(0, effectiveDuration))
    }

    private var progress: Double {
        guard effectiveDuration > 0 else { return 0 }
        return min(1, max(0, elapsed / effectiveDuration))
    }

    var body: some View {
        let remaining = max(0, effectiveDuration - elapsed)

        HStack(spacing: 12) {
            Text(formatTabularTime(elapsed))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(palette.secondaryInk)
                .frame(minWidth: 36, alignment: .leading)

            GeometryReader { bar in
                let width = max(1, bar.size.width)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(palette.hairline)
                        .frame(height: 2)
                    Capsule()
                        .fill(palette.primaryInk)
                        .frame(width: max(0, width * progress), height: 2)
                }
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 12)

            Text("−\(formatTabularTime(remaining))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(palette.secondaryInk)
                .frame(minWidth: 42, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback progress")
        .accessibilityValue("\(SleepTimerSheet.spokenCountdown(elapsed)) of \(SleepTimerSheet.spokenCountdown(effectiveDuration))")
    }

    private func formatTabularTime(_ seconds: Double) -> String {
        let total = max(0, Int(clamped: seconds.rounded(.down)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Isolated Live LUFS-S & Phase Correlation Strip

private struct LivingRoomLiveMetersStrip: View {
    @ObservedObject var controller: MobilePlaybackController
    let palette: LivingRoomPalette

    var body: some View {
        MobileTelemetryDisplay(controller: controller) { frame in
            let validLufs = frame.isAvailable
                && controller.isPlaying
                && frame.shortTermLUFS.isFinite
                && frame.shortTermLUFS > -70
            let lufsText = validLufs
                ? shownNumber("%.1f LUFS-S", frame.shortTermLUFS)
                : "--.- LUFS-S"

            let validPhase = frame.isAvailable
                && controller.isPlaying
                && frame.phaseCorrelation.isFinite
            let phaseText = validPhase
                ? shownNumber("Φ %+.2f", min(1, max(-1, frame.phaseCorrelation)))
                : "Φ --"

            HStack(spacing: 10) {
                Text(lufsText)
                    .foregroundStyle(validLufs ? palette.primaryInk : palette.tertiaryInk)
                Text(phaseText)
                    .foregroundStyle(validPhase ? palette.primaryInk : palette.tertiaryInk)
            }
            .font(.caption2.monospacedDigit())
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Audio telemetry")
            .accessibilityValue(
                validLufs && validPhase
                    ? "Short-term loudness \(lufsText), phase correlation \(phaseText)"
                    : "Meters idle"
            )
        }
    }
}

// MARK: - Landscape Live Libretto Lyrics Rail

private struct LivingRoomLyricsRail: View {
    @ObservedObject var clock: MobilePlaybackClock
    let trackID: UUID
    let lines: [SyncedLyricLine]
    let plainText: String?
    let offset: Double
    let palette: LivingRoomPalette
    let wide: Bool
    var isInteractive: Bool = true
    let onSeek: (Double) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rows: [Row] = []

    private struct Row: Identifiable, Equatable {
        let line: LibrettoLine
        let startsStanza: Bool
        var id: Int { line.id }
    }

    private var activeIndex: Int? {
        LyricsView.activeLineIndex(in: lines, at: clock.currentTime + offset)
    }

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                let active = activeIndex
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: wide ? 12 : 8) {
                        ForEach(rows) { row in
                            lyricRow(row.line, isActive: active == row.id, isPast: active.map { row.id < $0 } ?? false)
                                .padding(.top, row.startsStanza ? (wide ? 16 : 12) : 0)
                                .id(row.id)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, lines.isEmpty ? 8 : viewport.size.height * 0.24)
                    .padding(.bottom, lines.isEmpty ? 16 : viewport.size.height * 0.56)
                }
                .scrollIndicators(.hidden)
                .onChange(of: active) { _, next in
                    scroll(to: next, proxy: proxy, animate: !reduceMotion)
                }
                .onChange(of: rows) { _, _ in
                    scroll(to: active, proxy: proxy, animate: false)
                }
                .onChange(of: trackID) { _, _ in
                    reloadRows()
                    scroll(to: active, proxy: proxy, animate: false)
                }
            }
        }
        .onChange(of: lines, initial: true) { _, _ in reloadRows() }
        .onChange(of: plainText) { _, _ in reloadRows() }
    }

    private func reloadRows() {
        rows = LibrettoLayout.stanzas(lines: lines, plainText: plainText).flatMap { stanza in
            stanza.lines.map { line in
                Row(line: line, startsStanza: stanza.id > 0 && line.id == stanza.lines.first?.id)
            }
        }
    }

    private func scroll(to index: Int?, proxy: ScrollViewProxy, animate: Bool) {
        guard !lines.isEmpty, let targetID = index ?? rows.first?.id else { return }
        withAnimation(animate ? .easeOut(duration: 0.28) : nil) {
            proxy.scrollTo(targetID, anchor: UnitPoint(x: 0.5, y: 0.32))
        }
    }

    @ViewBuilder
    private func lyricRow(_ line: LibrettoLine, isActive: Bool, isPast: Bool) -> some View {
        let activeFontSize: CGFloat = wide ? 26 : 20
        let inactiveFontSize: CGFloat = wide ? 22 : 17

        if isInteractive, let timestamp = line.timestampSeconds {
            Button {
                onSeek(max(0, timestamp - offset))
            } label: {
                Text(line.text)
                    .font(
                        .system(
                            size: isActive ? activeFontSize : inactiveFontSize,
                            weight: isActive ? .semibold : .regular,
                            design: palette.usesSerif ? .serif : .default
                        )
                    )
                    .foregroundStyle(
                        isActive
                            ? palette.primaryInk
                            : palette.secondaryInk.opacity(isPast ? 0.85 : 1)
                    )
                    .lineSpacing(wide ? 6 : 4)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(line.text)
            .accessibilityValue(isActive ? "Current line" : "")
            .accessibilityHint("Double tap to jump to this lyric")
            .accessibilityAddTraits(isActive ? [.isSelected] : [])
        } else if line.timestampSeconds != nil {
            Text(line.text)
                .font(
                    .system(
                        size: isActive ? activeFontSize : inactiveFontSize,
                        weight: isActive ? .semibold : .regular,
                        design: palette.usesSerif ? .serif : .default
                    )
                )
                .foregroundStyle(
                    isActive
                        ? palette.primaryInk
                        : palette.secondaryInk.opacity(isPast ? 0.85 : 1)
                )
                .lineSpacing(wide ? 6 : 4)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(line.text)
                .font(.system(size: wide ? 21 : 17, design: palette.usesSerif ? .serif : .default))
                .foregroundStyle(palette.primaryInk.opacity(0.88))
                .lineSpacing(wide ? 6 : 4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Portrait Active + Next Synced Lyric Strip

private struct LivingRoomCompactLyricPair: View {
    @ObservedObject var clock: MobilePlaybackClock
    let lines: [SyncedLyricLine]
    let offset: Double
    let palette: LivingRoomPalette
    let compact: Bool
    var leading = false

    @ScaledMetric(relativeTo: .body) private var lyricScale: CGFloat = 1

    private var activeIndex: Int? {
        LyricsView.activeLineIndex(in: lines, at: clock.currentTime + offset)
    }

    var body: some View {
        let currentIdx = activeIndex
        let activeText: String? = currentIdx.flatMap { idx in
            lines.indices.contains(idx) ? lines[idx].text.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        }
        let nextIndex = currentIdx.map { $0 + 1 } ?? 0
        let nextText: String? = lines.indices.contains(nextIndex)
            ? lines[nextIndex].text.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil

        VStack(alignment: leading ? .leading : .center, spacing: 4) {
            lyric(activeText, active: true)
            lyric(nextText, active: false)
        }
        .frame(maxWidth: leading ? .infinity : 440, alignment: leading ? .leading : .center)
        .accessibilityElement(children: .combine)
    }

    // Reserve the same line boxes through intros, stanza breaks and the last line.
    private func lyric(_ value: String?, active: Bool) -> some View {
        let text = value ?? ""
        let size: CGFloat = active ? (compact ? 17 : 24) : (compact ? 15 : 19)
        return Text(text.isEmpty ? " " : text)
            .font(.system(size: size * lyricScale, weight: active ? .semibold : .regular,
                          design: palette.usesSerif ? .serif : .default))
            .foregroundStyle(active ? palette.primaryInk : palette.secondaryInk)
            .multilineTextAlignment(leading ? .leading : .center)
            .lineLimit(leading && compact ? 1 : 2, reservesSpace: true)
            .accessibilityHidden(text.isEmpty)
    }
}

// MARK: - Album Technical Colophon (Instrumental / Gallery Mode)

private struct LivingRoomTechnicalColophon: View {
    let track: Track
    let telemetry: MobilePlaybackTelemetry
    let palette: LivingRoomPalette
    let hairline: CGFloat
    let compact: Bool

    private struct SpecEntry: Identifiable {
        let id: String
        let label: String
        let value: String
    }

    private var specs: [SpecEntry] {
        var entries: [SpecEntry] = []

        let codec = telemetry.codecName.trimmingCharacters(in: .whitespacesAndNewlines)
        let formatName = codec.isEmpty ? track.format.displayName : codec
        let bits = telemetry.bitDepth > 0 ? telemetry.bitDepth : (track.storedBitDepth ?? 0)
        let rate = telemetry.sampleRateHz > 0 ? telemetry.sampleRateHz : track.sampleRate

        var masterParts: [String] = []
        if !formatName.isEmpty { masterParts.append(formatName) }
        if telemetry.isDSDSource, let dsd = telemetry.dsdRateLabel, !dsd.isEmpty {
            masterParts.append(dsd)
        } else {
            if bits > 0 { masterParts.append("\(bits)-bit") }
            if rate > 0 { masterParts.append(MobileDesignTokens.formatSampleRate(hz: rate)) }
        }
        if !masterParts.isEmpty {
            entries.append(SpecEntry(id: "format", label: String(localized: "SOURCE MASTER"), value: masterParts.joined(separator: " · ")))
        }

        let route = telemetry.outputRouteName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !route.isEmpty {
            let outRate = telemetry.outputSampleRateHz > 0
                ? " · \(MobileDesignTokens.formatSampleRate(hz: Int(clamped: telemetry.outputSampleRateHz.rounded())))"
                : ""
            entries.append(SpecEntry(id: "route", label: String(localized: "OUTPUT"), value: route + outRate))
        }

        let verdict = telemetry.signalPathVerdict
        if telemetry.sampleRateHz > 0 {
            entries.append(SpecEntry(id: "path", label: String(localized: "SIGNAL PATH"), value: verdict.displayName))
        }

        if let dr = track.dynamicRangeDR {
            entries.append(SpecEntry(id: "dr", label: String(localized: "DYNAMIC RANGE"), value: "DR\(dr)"))
        }

        if let gain = telemetry.replayGainDB {
            entries.append(SpecEntry(id: "rg", label: "REPLAYGAIN", value: shownNumber("%+.1f dB", gain)))
        }

        if let trackNum = track.trackNumber {
            let trackText = track.trackTotal.map { String(localized: "\(trackNum) of \($0)") } ?? "\(trackNum)"
            entries.append(SpecEntry(id: "track", label: String(localized: "TRACK"), value: trackText))
        }

        if !track.composers.isEmpty {
            entries.append(SpecEntry(id: "composer", label: String(localized: "COMPOSER"), value: track.composerDisplay))
        }

        if !track.conductors.isEmpty {
            entries.append(SpecEntry(id: "conductor", label: String(localized: "CONDUCTOR"), value: track.conductorDisplay))
        }

        if !track.genres.isEmpty {
            entries.append(SpecEntry(id: "genre", label: String(localized: "GENRE"), value: track.genreDisplay))
        }

        if let label = track.recordLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            let cat = track.catalogNumber?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            entries.append(SpecEntry(id: "label", label: String(localized: "EDITION"), value: cat.isEmpty ? label : "\(label) · \(cat)"))
        }

        return entries
    }

    var body: some View {
        let columns = [
            GridItem(.flexible(), spacing: compact ? 16 : 24, alignment: .topLeading),
            GridItem(.flexible(), spacing: compact ? 16 : 24, alignment: .topLeading)
        ]

        ScrollView {
            VStack(alignment: .leading, spacing: compact ? 12 : 16) {
                Text("TECHNICAL COLOPHON")
                    .font(.caption2.weight(.semibold).monospaced())
                    .tracking(1.1)
                    .foregroundStyle(palette.tertiaryInk)

                Rectangle()
                    .fill(palette.hairline)
                    .frame(width: 40, height: hairline)

                LazyVGrid(columns: columns, alignment: .leading, spacing: compact ? 12 : 16) {
                    ForEach(specs) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.label)
                                .font(.caption2.weight(.medium).monospaced())
                                .foregroundStyle(palette.tertiaryInk)
                            Text(entry.value)
                                .font(compact ? .footnote.monospacedDigit() : .subheadline.monospacedDigit())
                                .foregroundStyle(palette.primaryInk)
                                .lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .padding(.top, 4)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }
}

private struct LivingRoomSessionSideLine: View {
    @ObservedObject var sessionController: MobileAlbumSessionController
    let palette: LivingRoomPalette
    let textAlignment: TextAlignment

    var body: some View {
        if let glance = sessionController.formattedGlanceLine {
            Text(glance.uppercased())
                .font(.caption2.weight(.medium).monospaced())
                .monospacedDigit()
                .tracking(0.8)
                .foregroundStyle(palette.tertiaryInk)
                .multilineTextAlignment(textAlignment)
                .lineLimit(1)
                .padding(.top, 2)
                .accessibilityLabel("Album session, \(glance)")
        }
    }
}
