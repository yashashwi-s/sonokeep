import Foundation
import SwiftUI
import SonoKeepCore

private struct MusicEntryKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (MusicSurface) -> Void)? = nil
}

extension EnvironmentValues {
    var musicEntry: (@MainActor @Sendable (MusicSurface) -> Void)? {
        get { self[MusicEntryKey.self] }
        set { self[MusicEntryKey.self] = newValue }
    }
}

/// The song in which a drag of a seek bar began. When the next song starts meanwhile, the drag is no wish for that one.
struct SeekDrag: Equatable {
    private var isOn = false
    private var song: UUID?

    mutating func move(in current: UUID?) {
        guard !isOn else { return }
        isOn = true
        song = current
    }

    mutating func end() {
        isOn = false
        song = nil
    }

    func isMeant(for current: UUID?) -> Bool { !isOn || song == current }
}

/// High-DPI interactive monochrome/spectral waveform seekbar with drag scrubbing,
/// subtle hover crosshair + monospaced timestamp tooltip, CUE boundary hairlines,
/// A-B loop region & bracket markers, flat-bar fallback, and VoiceOver adjustable scrubbing.
public struct WaveformSeekbarView: View {
    @Environment(\.musicEntry) private var musicEntry
    public let peaks: [Float]
    let rms: [Float]
    let spectralBins: [SpectralWaveformBin]?
    let presentation: WaveformPresentation
    let archivalPreset: StudioAccentPresetID?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var scheme
    private var printStyle: SpectralWaveformPrint {
        .init(scale: displayScale, dark: scheme == .dark, presentation: presentation, archivalPreset: archivalPreset)
    }
    let style: StudioSeekbarStyle
    let spectrum: [Float]
    let songID: UUID?
    public let currentTime: Double
    public let duration: Double
    public let cueMarkerProgresses: [Double]
    public let bookmarks: [TrackBookmark]
    public let marginalia: [TrackMarginalia]
    public let abLoop: ABLoopState
    public let onSeek: (Double) -> Void
    public let onSelectBookmark: ((TrackBookmark) -> Void)?
    public let onSelectMarginalia: ((TrackMarginalia) -> Void)?
    public let onOpenAnnotatedFolio: (() -> Void)?

    public struct BookmarkCluster: Equatable, Sendable {
        public let centerX: CGFloat
        public let progress: Double
        public let bookmarks: [TrackBookmark]

        public var primary: TrackBookmark { bookmarks[0] }
        public var hoverLabel: String {
            if bookmarks.count == 1 {
                return "\(primary.name) · \(primary.formattedTimestamp)"
            }
            return String(localized: "\(bookmarks.count) bookmarks · \(primary.formattedTimestamp)")
        }
    }

    public static func clusterBookmarks(
        _ bookmarks: [TrackBookmark],
        duration: Double,
        width: CGFloat,
        minSeparationPoints: CGFloat = 10
    ) -> [BookmarkCluster] {
        guard duration > 0, width > 1, !bookmarks.isEmpty else { return [] }
        let sorted = bookmarks.sorted { $0.positionSeconds < $1.positionSeconds }
        var clusters: [BookmarkCluster] = []
        var bucket: [TrackBookmark] = []
        var bucketAnchorX: CGFloat = 0

        func flush() {
            guard !bucket.isEmpty else { return }
            let avgPos = bucket.reduce(0.0) { $0 + $1.positionSeconds } / Double(bucket.count)
            let prog = max(0.0, min(1.0, avgPos / duration))
            let cx = CGFloat(prog) * width
            clusters.append(BookmarkCluster(centerX: cx, progress: prog, bookmarks: bucket))
            bucket = []
        }

        for bm in sorted {
            let prog = max(0.0, min(1.0, bm.positionSeconds / duration))
            let x = CGFloat(prog) * width
            if bucket.isEmpty {
                bucket = [bm]
                bucketAnchorX = x
            } else if abs(x - bucketAnchorX) < minSeparationPoints {
                bucket.append(bm)
            } else {
                flush()
                bucket = [bm]
                bucketAnchorX = x
            }
        }
        flush()
        return clusters
    }

    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var isPressed: Bool = false
    @State private var drag = SeekDrag()
    /// Falls back by itself also when the bar is switched off under the pointer, which ends a drag without a last word.
    @GestureState private var isDragged = false
    @State private var isScrubbing: Bool = false
    @State private var dragProgress: Double = 0
    @State private var hoverProgress: Double? = nil
    @State private var hoveredCluster: BookmarkCluster? = nil
    @State private var hoveredMarginalia: TrackMarginalia? = nil

    public init(
        peaks: [Float],
        rms: [Float] = [],
        spectralBins: [SpectralWaveformBin]? = nil,
        presentation: WaveformPresentation = .monochrome,
        archivalPreset: StudioAccentPresetID? = nil,
        style: StudioSeekbarStyle = .waveformBar,
        spectrum: [Float] = [],
        songID: UUID? = nil,
        currentTime: Double,
        duration: Double,
        cueMarkerProgresses: [Double] = [],
        bookmarks: [TrackBookmark] = [],
        marginalia: [TrackMarginalia] = [],
        abLoop: ABLoopState = ABLoopState(),
        onSeek: @escaping (Double) -> Void,
        onSelectBookmark: ((TrackBookmark) -> Void)? = nil,
        onSelectMarginalia: ((TrackMarginalia) -> Void)? = nil,
        onOpenAnnotatedFolio: (() -> Void)? = nil
    ) {
        self.peaks = peaks
        self.rms = rms
        self.spectralBins = spectralBins
        self.presentation = presentation
        self.archivalPreset = archivalPreset
        self.style = style
        self.spectrum = spectrum
        self.songID = songID
        self.currentTime = currentTime
        self.duration = duration
        self.cueMarkerProgresses = cueMarkerProgresses
        self.bookmarks = bookmarks
        self.marginalia = marginalia
        self.abLoop = abLoop
        self.onSeek = onSeek
        self.onSelectBookmark = onSelectBookmark
        self.onSelectMarginalia = onSelectMarginalia
        self.onOpenAnnotatedFolio = onOpenAnnotatedFolio
    }

    private var activeProgress: Double {
        if isScrubbing || isPressed {
            return clampedUnit(dragProgress)
        }
        guard duration > 0 else { return 0 }
        return clampedUnit(currentTime / duration)
    }

    private var displayedTimeSeconds: Double {
        guard duration > 0 else { return 0 }
        return (isScrubbing || isPressed) ? activeProgress * duration : max(0, min(currentTime, duration))
    }

    private var tooltipProgress: Double? {
        if isScrubbing { return activeProgress }
        return hoverProgress
    }

    public var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let height = max(1, geometry.size.height)
            let clusters = BookmarkClusterCache.clusters(
                for: bookmarks,
                duration: duration,
                width: width,
                scale: displayScale
            )
            let usesStaticWaveform = !(style == .miniSpectrum && spectrum.count == 24) && !peaks.isEmpty
            let headX = (width * CGFloat(activeProgress) * displayScale).rounded() / displayScale

            ZStack(alignment: .topLeading) {
                if usesStaticWaveform {
                    let targetColumns = max(1, Int(width / printStyle.pitch))
                    let cacheKey = WaveformColumnCache.Key(
                        targetColumns: targetColumns,
                        peaks: peaks,
                        rms: rms,
                        spectralBins: spectralBins,
                        dark: scheme == .dark,
                        presentation: presentation,
                        archivalPreset: archivalPreset
                    )
                    let columns = WaveformColumnCache.columns(
                        for: cacheKey,
                        peaks: peaks,
                        rms: rms,
                        spectralBins: spectralBins,
                        dark: scheme == .dark,
                        presentation: presentation,
                        archivalPreset: archivalPreset
                    )
                    let measuredRMS = (rms.count == peaks.count)
                    let paperColor = printStyle.reference.instrumentPaper.color

                    ZStack(alignment: .topLeading) {
                        StaticWaveformBarsView(
                            cacheKey: cacheKey,
                            columns: columns,
                            size: CGSize(width: width, height: height),
                            scale: displayScale,
                            measuredRMS: measuredRMS,
                            isPlayedLayer: false,
                            paperColor: paperColor
                        )
                        .equatable()
                        .drawingGroup()

                        if headX > 0 {
                            StaticWaveformBarsView(
                                cacheKey: cacheKey,
                                columns: columns,
                                size: CGSize(width: width, height: height),
                                scale: displayScale,
                                measuredRMS: measuredRMS,
                                isPlayedLayer: true,
                                paperColor: paperColor
                            )
                            .equatable()
                            .drawingGroup()
                            .mask(alignment: .leading) {
                                Rectangle()
                                    .frame(width: min(width, max(0, headX)))
                            }
                        }
                    }
                    .allowsHitTesting(false)
                }

                Canvas(rendersAsynchronously: false) { context, size in
                    drawDynamicOverlay(
                        in: &context,
                        size: size,
                        bookmarkClusters: clusters,
                        usesStaticWaveform: usesStaticWaveform
                    )
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isDragged) { _, isDragged, _ in isDragged = true }
                        .onChanged { value in
                            drag.move(in: songID)
                            guard duration > 0, drag.isMeant(for: songID) else {
                                isPressed = false
                                isScrubbing = false
                                return
                            }
                            isPressed = true
                            if abs(value.translation.width) >= 3 {
                                isScrubbing = true
                            }
                            dragProgress = clampedUnit(Double(value.location.x / width))
                        }
                        .onEnded { value in
                            defer { drag.end() }
                            guard duration > 0, drag.isMeant(for: songID) else {
                                isPressed = false
                                isScrubbing = false
                                return
                            }
                            let isClick = !isScrubbing && abs(value.translation.width) < 3 && abs(value.translation.height) < 3
                            if isClick,
                               let hit = clusters.min(by: { abs($0.centerX - value.location.x) < abs($1.centerX - value.location.x) }),
                               abs(hit.centerX - value.location.x) <= 7 {
                                isPressed = false
                                isScrubbing = false
                                if let onSelectBookmark {
                                    onSelectBookmark(hit.primary)
                                } else {
                                    onSeek(hit.primary.positionSeconds)
                                }
                                return
                            }
                            if isClick,
                               let hitNote = nearestMarginalia(toX: value.location.x, width: width, threshold: 7) {
                                isPressed = false
                                isScrubbing = false
                                if let onSelectMarginalia {
                                    onSelectMarginalia(hitNote)
                                } else {
                                    onSeek(hitNote.timestampSeconds)
                                }
                                return
                            }
                            let finalProgress = clampedUnit(Double(value.location.x / width))
                            dragProgress = finalProgress
                            isPressed = false
                            isScrubbing = false
                            onSeek(finalProgress * duration)
                        }
                )
                .onChange(of: isDragged) { _, isDragged in
                    guard !isDragged else { return }
                    isPressed = false
                    isScrubbing = false
                    drag.end()
                }
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        guard duration > 0 else {
                            hoverProgress = nil
                            hoveredCluster = nil
                            hoveredMarginalia = nil
                            return
                        }
                        hoverProgress = clampedUnit(Double(location.x / width))
                        if let hit = clusters.min(by: { abs($0.centerX - location.x) < abs($1.centerX - location.x) }),
                           abs(hit.centerX - location.x) <= 7 {
                            hoveredCluster = hit
                            hoveredMarginalia = nil
                        } else if let note = nearestMarginalia(toX: location.x, width: width, threshold: 7) {
                            hoveredCluster = nil
                            hoveredMarginalia = note
                        } else {
                            hoveredCluster = nil
                            hoveredMarginalia = nil
                        }
                    case .ended:
                        hoverProgress = nil
                        hoveredCluster = nil
                        hoveredMarginalia = nil
                    }
                }

                if isScrubbing, duration > 0, !peaks.isEmpty {
                    let center = width < 168 ? width / 2 : SpectralWaveformLayout.clampedLoupeCenterX(
                        anchorX: activeProgress * width, loupeWidth: 168, containerWidth: width, edgePadding: 0
                    )
                    SpectralScrubLoupe(peaks: peaks, rms: rms, bins: spectralBins, progress: activeProgress,
                                       duration: duration, timelineWidth: width, printStyle: printStyle)
                        .position(x: center, y: geometry.frame(in: .global).minY > 76 ? -40 : geometry.size.height + 40)
                } else if let cluster = hoveredCluster, !isScrubbing, duration > 0 {
                    let rawX = cluster.centerX
                    let clampedX = min(max(rawX, 58), max(58, width - 58))
                    let midY = max(9, geometry.size.height * 0.5)

                    HStack(spacing: 4) {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(palette.accentText)
                        Text(cluster.hoverLabel)
                            .font(SKTokens.monoCaption(textSize, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                            .strokeBorder(palette.accent.opacity(0.65), lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
                    )
                    .position(x: clampedX, y: midY)
                    .allowsHitTesting(false)
                } else if let note = hoveredMarginalia, !isScrubbing, duration > 0 {
                    let rawX = CGFloat(clampedUnit(note.timestampSeconds / duration)) * width
                    let clampedX = min(max(rawX, 68), max(68, width - 68))
                    let midY = max(9, geometry.size.height * 0.5)
                    let isBooklet = note.category == .bookletAnchor
                    let preview = note.note.count > 28 ? String(note.note.prefix(27)) + "…" : note.note
                    let pageSuffix = note.bookletPageIndex.map { " · p.\($0 + 1)" } ?? ""

                    HStack(spacing: 4) {
                        Image(systemName: isBooklet ? "book.closed.fill" : "text.alignleft")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(isBooklet ? SKTokens.braunSignalOrange : palette.accentText)
                        Text("\(Self.formatTimestamp(note.timestampSeconds))\(pageSuffix) · \(preview)")
                            .font(SKTokens.monoCaption(textSize, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                            .strokeBorder(
                                (isBooklet ? SKTokens.braunSignalOrange : palette.accent).opacity(0.70),
                                lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                            )
                    )
                    .position(x: clampedX, y: midY)
                    .allowsHitTesting(false)
                } else if let tipProg = tooltipProgress, duration > 0 {
                    let tipTime = tipProg * duration
                    let rawX = CGFloat(tipProg) * width
                    let prefersRight = rawX < width * 0.72
                    let offsetX = prefersRight ? rawX + 28 : rawX - 28
                    let clampedX = min(max(offsetX, 24), max(24, width - 24))
                    let midY = max(9, geometry.size.height * 0.5)

                    Text(Self.formatTimestamp(tipTime))
                        .font(SKTokens.monoCaption(textSize, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(palette.ink)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                                .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
                        )
                        .position(x: clampedX, y: midY)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(minHeight: 16, idealHeight: 20, maxHeight: 32)
        .zIndex(isScrubbing ? 1 : 0)
        .contextMenu {
            if let onOpenAnnotatedFolio {
                Button("Annotated Folio…") { onOpenAnnotatedFolio() }
                if musicEntry != nil {
                    Divider()
                }
            }
            if let musicEntry {
                Button(MusicSurface.bench.musicTitle) { musicEntry(.bench) }
                Button(MusicSurface.rehearsal.musicTitle) { musicEntry(.rehearsal) }
            }
        }
        .focusable(duration > 0)
        .focusEffectDisabled()
        .onKeyPressIfAvailable(.leftArrow) {
            guard duration > 0 else { return .ignored }
            onSeek(max(0.0, currentTime - 5.0))
            return .handled
        }
        .onKeyPressIfAvailable(.rightArrow) {
            guard duration > 0 else { return .ignored }
            onSeek(min(duration, currentTime + 5.0))
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback position")
        .accessibilityValue(accessibilitySummary)
        .accessibilityHint("Press Left or Right Arrow, or use VoiceOver increment and decrement actions, to seek by 5 seconds")
        .accessibilityAdjustableAction { direction in
            guard duration > 0 else { return }
            switch direction {
            case .increment:
                onSeek(min(duration, currentTime + 5.0))
            case .decrement:
                onSeek(max(0.0, currentTime - 5.0))
            @unknown default:
                break
            }
        }
    }

    // MARK: - Dynamic Overlay Canvas Rendering

    private func drawDynamicOverlay(
        in context: inout GraphicsContext,
        size: CGSize,
        bookmarkClusters: [BookmarkCluster],
        usesStaticWaveform: Bool
    ) {
        let width = size.width
        let height = size.height
        guard width > 2, height > 2 else { return }

        let playheadX = CGFloat(activeProgress) * width
        let pixel = 1 / max(1, displayScale)

        drawABLoopOverlay(in: &context, size: size)

        if usesStaticWaveform {
            let head = (width * CGFloat(activeProgress) * displayScale).rounded() / displayScale
            let cursor = CGRect(x: min(width - pixel, max(0, head)), y: 0, width: pixel, height: height)
            context.fill(Path(cursor), with: .color(printStyle.reference.primaryInk.color))
        } else if style == .miniSpectrum && spectrum.count == 24 {
            let step = width / 24
            for (i, band) in spectrum.enumerated() {
                let h = max(1, min(height - 4, CGFloat(band) * (height - 4)))
                let rect = CGRect(x: CGFloat(i) * step, y: height - h - 4, width: max(1, step - 2), height: h)
                let color = rect.midX < playheadX ? palette.playerAccent : (palette.resolved?.meterSecondary.color ?? palette.secondaryInk)
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(color))
            }
            context.fill(Path(CGRect(x: 0, y: height - 2, width: playheadX, height: 2)), with: .color(palette.playerAccent))
        } else {
            drawFallbackProgressBar(in: &context, size: size, playheadX: playheadX)
        }

        drawCueMarkers(in: &context, size: size)
        drawMarginaliaMarkers(in: &context, size: size)
        drawBookmarkMarkers(in: &context, size: size, clusters: bookmarkClusters)
        drawABLoopBrackets(in: &context, size: size)

        if let indicatorProgress = isScrubbing ? activeProgress : hoverProgress, duration > 0, !usesStaticWaveform || !isScrubbing {
            let x = CGFloat(indicatorProgress) * width
            var line = Path()
            line.move(to: CGPoint(x: x, y: 1))
            line.addLine(to: CGPoint(x: x, y: height - 1))
            context.stroke(
                line,
                with: .color(isScrubbing ? palette.playerAccent : palette.ink.opacity(0.45)),
                lineWidth: 1.0
            )
        }
    }

    private func drawFallbackProgressBar(in context: inout GraphicsContext, size: CGSize, playheadX: CGFloat) {
        let width = size.width
        let midY = size.height * 0.5
        let trackHeight: CGFloat = style == .minimalLine ? 1 : ((hoverProgress != nil || isScrubbing) ? 5 : 4)
        let trackRect = CGRect(x: 0, y: midY - trackHeight * 0.5, width: width, height: trackHeight)
        let corner = CGSize(width: trackHeight * 0.5, height: trackHeight * 0.5)

        context.fill(
            Path(roundedRect: trackRect, cornerSize: corner),
            with: .color(palette.ink.opacity(0.14))
        )

        if let hp = hoverProgress, !isScrubbing, duration > 0 {
            let hx = CGFloat(hp) * width
            if hx > playheadX {
                let hoverRect = CGRect(
                    x: playheadX,
                    y: midY - trackHeight * 0.5,
                    width: hx - playheadX,
                    height: trackHeight
                )
                context.fill(
                    Path(roundedRect: hoverRect, cornerSize: corner),
                    with: .color(palette.playerAccent.opacity(0.28))
                )
            }
        }

        if playheadX > 0 {
            let playedRect = CGRect(
                x: 0,
                y: midY - trackHeight * 0.5,
                width: min(width, playheadX),
                height: trackHeight
            )
            context.fill(
                Path(roundedRect: playedRect, cornerSize: corner),
                with: .color(palette.playerAccent)
            )
        }

        if (hoverProgress != nil || isScrubbing) && duration > 0 {
            let knobSize: CGFloat = isScrubbing ? 9 : 8
            let knobX = min(max(playheadX, knobSize * 0.5), width - knobSize * 0.5)
            let knobRect = CGRect(
                x: knobX - knobSize * 0.5,
                y: midY - knobSize * 0.5,
                width: knobSize,
                height: knobSize
            )
            context.fill(Path(ellipseIn: knobRect), with: .color(palette.playerAccent))
        }
    }

    private func drawCueMarkers(in context: inout GraphicsContext, size: CGSize) {
        guard !cueMarkerProgresses.isEmpty else { return }
        for marker in cueMarkerProgresses where marker > 0.002 && marker < 0.998 {
            let x = (CGFloat(marker) * size.width * displayScale).rounded() / displayScale + 0.5 / displayScale
            var tick = Path()
            tick.move(to: CGPoint(x: x, y: 1.5))
            tick.addLine(to: CGPoint(x: x, y: size.height - 1.5))
            context.stroke(
                tick,
                with: .color(printStyle.reference.secondaryInk.color),
                lineWidth: 1 / displayScale
            )
        }
    }

    private func nearestMarginalia(toX x: CGFloat, width: CGFloat, threshold: CGFloat) -> TrackMarginalia? {
        guard duration > 0, width > 1, !marginalia.isEmpty else { return nil }
        var best: TrackMarginalia?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for item in marginalia {
            let itemX = CGFloat(clampedUnit(item.timestampSeconds / duration)) * width
            let dist = abs(itemX - x)
            if dist <= threshold && dist < bestDist {
                bestDist = dist
                best = item
            }
        }
        return best
    }

    private func drawMarginaliaMarkers(in context: inout GraphicsContext, size: CGSize) {
        guard duration > 0, !marginalia.isEmpty else { return }
        let hairline = max(1.0 / displayScale, 0.75)
        for item in marginalia {
            let prog = clampedUnit(item.timestampSeconds / duration)
            let rawX = CGFloat(prog) * size.width
            let x = min(max((rawX * displayScale).rounded() / displayScale + 0.5 / displayScale, 2.0), max(2.0, size.width - 2.0))
            let isHovered = (hoveredMarginalia?.id == item.id)
            let markerColor: Color = item.category == .bookletAnchor
                ? SKTokens.braunSignalOrange
                : palette.playerAccent

            var stem = Path()
            stem.move(to: CGPoint(x: x, y: 2.0))
            stem.addLine(to: CGPoint(x: x, y: size.height - 1.5))
            context.stroke(
                stem,
                with: .color(markerColor.opacity(isHovered ? 1.0 : 0.80)),
                lineWidth: isHovered ? 1.5 : hairline
            )

            // Subtle archival bottom foot dot to distinguish marginalia from top-capped bookmarks
            let dotRadius: CGFloat = isHovered ? 2.4 : 1.8
            let dotRect = CGRect(
                x: x - dotRadius,
                y: max(1.0, size.height - dotRadius * 2.0 - 0.5),
                width: dotRadius * 2.0,
                height: dotRadius * 2.0
            )
            context.fill(Path(ellipseIn: dotRect), with: .color(markerColor))
        }
    }

    private func drawBookmarkMarkers(in context: inout GraphicsContext, size: CGSize, clusters: [BookmarkCluster]) {
        guard !clusters.isEmpty else { return }
        for cluster in clusters {
            let x = min(max(cluster.centerX, 3), max(3, size.width - 3))
            let isHovered = (hoveredCluster == cluster)
            let isGrouped = cluster.bookmarks.count > 1

            var stem = Path()
            stem.move(to: CGPoint(x: x, y: 2))
            stem.addLine(to: CGPoint(x: x, y: size.height - 1.5))
            context.stroke(
                stem,
                with: .color(isHovered ? printStyle.reference.terracottaLow.color : printStyle.reference.primaryInk.color),
                lineWidth: isHovered ? 1.5 : 1 / displayScale
            )

            // Geometric bookmark cap (diamond for grouped clusters, crisp notch flag for single bookmarks)
            let capSize: CGFloat = isGrouped ? 4.5 : 3.5
            var cap = Path()
            if isGrouped {
                cap.move(to: CGPoint(x: x, y: 0.5))
                cap.addLine(to: CGPoint(x: x + capSize, y: 0.5 + capSize))
                cap.addLine(to: CGPoint(x: x, y: 0.5 + capSize * 2))
                cap.addLine(to: CGPoint(x: x - capSize, y: 0.5 + capSize))
                cap.closeSubpath()
            } else {
                cap.move(to: CGPoint(x: x - capSize, y: 0.5))
                cap.addLine(to: CGPoint(x: x + capSize, y: 0.5))
                cap.addLine(to: CGPoint(x: x, y: 0.5 + capSize * 1.45))
                cap.closeSubpath()
            }
            context.fill(cap, with: .color(isHovered ? printStyle.reference.terracottaLow.color : printStyle.reference.primaryInk.color))
        }
    }

    private func drawABLoopOverlay(in context: inout GraphicsContext, size: CGSize) {
        guard duration > 0, abLoop.isActive,
              let a = abLoop.pointASeconds,
              let b = abLoop.pointBSeconds else { return }

        let startX = CGFloat(clampedUnit(a / duration)) * size.width
        let endX = CGFloat(clampedUnit(b / duration)) * size.width
        guard endX > startX else { return }

        let loopRect = CGRect(x: startX, y: 1, width: endX - startX, height: max(1, size.height - 2))
        context.fill(
            Path(loopRect),
            with: .color(printStyle.reference.primaryInk.color.opacity(0.08))
        )
    }

    private func drawABLoopBrackets(in context: inout GraphicsContext, size: CGSize) {
        guard duration > 0,
              abLoop.pointASeconds != nil || abLoop.pointBSeconds != nil else { return }

        let topY: CGFloat = 1.0
        let bottomY: CGFloat = max(topY + 1, size.height - 1.0)
        let arm: CGFloat = 3.5

        if let a = abLoop.pointASeconds {
            let rawX = CGFloat(clampedUnit(a / duration)) * size.width
            let x = min(max(rawX, 0.75), size.width - arm - 0.75)
            var leftBracket = Path()
            leftBracket.move(to: CGPoint(x: x + arm, y: topY))
            leftBracket.addLine(to: CGPoint(x: x, y: topY))
            leftBracket.addLine(to: CGPoint(x: x, y: bottomY))
            leftBracket.addLine(to: CGPoint(x: x + arm, y: bottomY))
            context.stroke(
                leftBracket,
                with: .color(printStyle.reference.primaryInk.color),
                lineWidth: 1.0
            )
        }

        if let b = abLoop.pointBSeconds {
            let rawX = CGFloat(clampedUnit(b / duration)) * size.width
            let x = min(max(rawX, arm + 0.75), size.width - 0.75)
            var rightBracket = Path()
            rightBracket.move(to: CGPoint(x: x - arm, y: topY))
            rightBracket.addLine(to: CGPoint(x: x, y: topY))
            rightBracket.addLine(to: CGPoint(x: x, y: bottomY))
            rightBracket.addLine(to: CGPoint(x: x - arm, y: bottomY))
            context.stroke(
                rightBracket,
                with: .color(printStyle.reference.primaryInk.color),
                lineWidth: 1.0
            )
        }
    }

    // MARK: - Helpers

    private func clampedUnit(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return max(0.0, min(1.0, value))
    }

    private var accessibilitySummary: String {
        guard duration > 0 else { return String(localized: "No track loaded") }
        return String(localized: "\(Self.accessibleTimeString(displayedTimeSeconds)) of \(Self.accessibleTimeString(duration))")
    }

    internal static func formatTimestamp(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(clamped: seconds.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    private static func accessibleTimeString(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return String(localized: "0 seconds") }
        let total = Int(clamped: seconds.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(localized: "\(h) hours \(m) minutes \(s) seconds")
        }
        if m > 0 {
            return String(localized: "\(m) minutes \(s) seconds")
        }
        return String(localized: "\(s) seconds")
    }
}

// MARK: - Cached Static Waveform Raster & Binned Column/Cluster Caches

private struct PrecomputedWaveformColumn: Sendable {
    let peak: Float
    let rms: Float
    let color: Color
}

private final class WaveformColumnCache: @unchecked Sendable {
    static let shared = WaveformColumnCache()

    struct Key: Hashable, Sendable {
        let targetColumns: Int
        let peaksCount: Int
        let peaksFingerprint: Int
        let rmsCount: Int
        let rmsFingerprint: Int
        let spectralCount: Int
        let spectralFingerprint: Int
        let dark: Bool
        let presentation: WaveformPresentation
        let archivalPreset: StudioAccentPresetID?

        init(
            targetColumns: Int,
            peaks: [Float],
            rms: [Float],
            spectralBins: [SpectralWaveformBin]?,
            dark: Bool,
            presentation: WaveformPresentation,
            archivalPreset: StudioAccentPresetID?
        ) {
            self.targetColumns = targetColumns
            self.peaksCount = peaks.count
            self.peaksFingerprint = Self.floatFingerprint(peaks)
            self.rmsCount = rms.count
            self.rmsFingerprint = Self.floatFingerprint(rms)
            self.spectralCount = spectralBins?.count ?? 0
            self.spectralFingerprint = Self.spectralFingerprint(spectralBins)
            self.dark = dark
            self.presentation = presentation
            self.archivalPreset = archivalPreset
        }

        private static func floatFingerprint(_ values: [Float]) -> Int {
            guard !values.isEmpty else { return 0 }
            var hasher = Hasher()
            hasher.combine(values.count)
            let last = values.count - 1
            for idx in [0, last / 4, last / 2, (last * 3) / 4, last] {
                hasher.combine(values[idx].bitPattern)
            }
            return hasher.finalize()
        }

        private static func spectralFingerprint(_ bins: [SpectralWaveformBin]?) -> Int {
            guard let bins, !bins.isEmpty else { return 0 }
            var hasher = Hasher()
            hasher.combine(bins.count)
            let last = bins.count - 1
            for idx in [0, last / 4, last / 2, (last * 3) / 4, last] {
                hasher.combine(bins[idx])
            }
            return hasher.finalize()
        }
    }

    private let lock = NSLock()
    private var storage: [Key: [PrecomputedWaveformColumn]] = [:]

    static func columns(
        for key: Key,
        peaks: [Float],
        rms: [Float],
        spectralBins: [SpectralWaveformBin]?,
        dark: Bool,
        presentation: WaveformPresentation,
        archivalPreset: StudioAccentPresetID?
    ) -> [PrecomputedWaveformColumn] {
        let cache = shared
        cache.lock.lock()
        if let cached = cache.storage[key] {
            cache.lock.unlock()
            return cached
        }
        cache.lock.unlock()

        let raw = SpectralWaveformLayout.columns(
            peaks: peaks,
            rms: rms,
            spectralBins: spectralBins,
            targetColumns: key.targetColumns
        )
        let computed = raw.map { column in
            let color = SpectralWaveformLayout.inkColor(
                for: column.bin,
                isDark: dark,
                presentation: presentation,
                archivalPreset: archivalPreset
            ).color
            return PrecomputedWaveformColumn(peak: column.peak, rms: column.rms, color: color)
        }

        cache.lock.lock()
        if cache.storage.count >= 24 {
            cache.storage.removeAll(keepingCapacity: true)
        }
        cache.storage[key] = computed
        cache.lock.unlock()
        return computed
    }
}

private final class BookmarkClusterCache: @unchecked Sendable {
    static let shared = BookmarkClusterCache()

    private struct Key: Hashable, Sendable {
        let bookmarks: [TrackBookmark]
        let durationMillis: Int
        let widthPixels: Int
    }

    private let lock = NSLock()
    private var storage: [Key: [WaveformSeekbarView.BookmarkCluster]] = [:]

    static func clusters(
        for bookmarks: [TrackBookmark],
        duration: Double,
        width: CGFloat,
        scale: CGFloat
    ) -> [WaveformSeekbarView.BookmarkCluster] {
        guard !bookmarks.isEmpty, duration > 0, width > 1 else { return [] }
        let key = Key(
            bookmarks: bookmarks,
            durationMillis: Int(clamped: (duration * 1000).rounded()),
            widthPixels: Int((width * max(1, scale)).rounded())
        )
        let cache = shared
        cache.lock.lock()
        if let cached = cache.storage[key] {
            cache.lock.unlock()
            return cached
        }
        cache.lock.unlock()

        let computed = WaveformSeekbarView.clusterBookmarks(bookmarks, duration: duration, width: width)
        cache.lock.lock()
        if cache.storage.count >= 16 {
            cache.storage.removeAll(keepingCapacity: true)
        }
        cache.storage[key] = computed
        cache.lock.unlock()
        return computed
    }
}

private struct StaticWaveformBarsView: View, Equatable {
    let cacheKey: WaveformColumnCache.Key
    let columns: [PrecomputedWaveformColumn]
    let size: CGSize
    let scale: CGFloat
    let measuredRMS: Bool
    let isPlayedLayer: Bool
    let paperColor: Color

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.cacheKey == rhs.cacheKey
            && Int((lhs.size.width * lhs.scale).rounded()) == Int((rhs.size.width * rhs.scale).rounded())
            && Int((lhs.size.height * lhs.scale).rounded()) == Int((rhs.size.height * rhs.scale).rounded())
            && lhs.scale == rhs.scale
            && lhs.measuredRMS == rhs.measuredRMS
            && lhs.isPlayedLayer == rhs.isPlayedLayer
    }

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, canvasSize in
            guard !columns.isEmpty, canvasSize.width > 2, canvasSize.height > 2 else { return }
            context.fill(Path(CGRect(origin: .zero, size: canvasSize)), with: .color(paperColor))

            let safeScale = max(1, scale)
            let pixel = 1 / safeScale
            let step = canvasSize.width / CGFloat(columns.count)
            let center = (canvasSize.height * 0.5 * safeScale).rounded() / safeScale
            let range = center - pixel

            for (i, column) in columns.enumerated() where column.peak > 0 {
                let x = (CGFloat(i) * step * safeScale).rounded() / safeScale
                let end = (CGFloat(i + 1) * step * safeScale).rounded() / safeScale
                let width = max(pixel, end - x - (end - x >= 4 * pixel ? pixel : 0))
                let extent = max(pixel, (CGFloat(column.peak) * range * safeScale).rounded() / safeScale)
                let rect = CGRect(x: x, y: center - extent, width: width, height: extent * 2)

                if isPlayedLayer {
                    context.fill(Path(rect), with: .color(column.color.opacity(measuredRMS ? 0.78 : 1)))
                } else {
                    let inset = rect.insetBy(dx: pixel / 2, dy: pixel / 2)
                    context.stroke(Path(inset), with: .color(column.color.opacity(0.74)), lineWidth: pixel)
                }

                let rmsExtent = (CGFloat(column.rms) * range * safeScale).rounded() / safeScale
                if measuredRMS, rmsExtent > 0 {
                    let core = CGRect(x: x, y: center - rmsExtent, width: width, height: rmsExtent * 2)
                    context.fill(Path(core), with: .color(column.color.opacity(isPlayedLayer ? 1 : 0.48)))
                }
            }
        }
        .frame(width: size.width, height: size.height)
    }
}
