import SwiftUI
import SonoKeepCore

/// High-DPI interactive monochrome/accent waveform seekbar with drag scrubbing,
/// subtle hover crosshair + monospaced timestamp tooltip, CUE boundary hairlines,
/// A-B loop region & bracket markers, flat-bar fallback, and VoiceOver adjustable scrubbing.
public struct WaveformSeekbarView: View {
    public let peaks: [Float]
    let style: StudioSeekbarStyle
    let spectrum: [Float]
    public let currentTime: Double
    public let duration: Double
    public let cueMarkerProgresses: [Double]
    public let bookmarks: [TrackBookmark]
    public let abLoop: ABLoopState
    public let onSeek: (Double) -> Void
    public let onSelectBookmark: ((TrackBookmark) -> Void)?

    public struct BookmarkCluster: Equatable, Sendable {
        public let centerX: CGFloat
        public let progress: Double
        public let bookmarks: [TrackBookmark]

        public var primary: TrackBookmark { bookmarks[0] }
        public var hoverLabel: String {
            if bookmarks.count == 1 {
                return "\(primary.name) · \(primary.formattedTimestamp)"
            }
            return "\(bookmarks.count) bookmarks · \(primary.formattedTimestamp)"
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

    @State private var isDragging: Bool = false
    @State private var dragProgress: Double = 0
    @State private var hoverProgress: Double? = nil
    @State private var hoveredCluster: BookmarkCluster? = nil
    @FocusState private var isFocused: Bool

    public init(
        peaks: [Float],
        style: StudioSeekbarStyle = .waveformBar,
        spectrum: [Float] = [],
        currentTime: Double,
        duration: Double,
        cueMarkerProgresses: [Double] = [],
        bookmarks: [TrackBookmark] = [],
        abLoop: ABLoopState = ABLoopState(),
        onSeek: @escaping (Double) -> Void,
        onSelectBookmark: ((TrackBookmark) -> Void)? = nil
    ) {
        self.peaks = peaks
        self.style = style
        self.spectrum = spectrum
        self.currentTime = currentTime
        self.duration = duration
        self.cueMarkerProgresses = cueMarkerProgresses
        self.bookmarks = bookmarks
        self.abLoop = abLoop
        self.onSeek = onSeek
        self.onSelectBookmark = onSelectBookmark
    }

    private var activeProgress: Double {
        if isDragging {
            return clampedUnit(dragProgress)
        }
        guard duration > 0 else { return 0 }
        return clampedUnit(currentTime / duration)
    }

    private var displayedTimeSeconds: Double {
        guard duration > 0 else { return 0 }
        return isDragging ? activeProgress * duration : max(0, min(currentTime, duration))
    }

    private var tooltipProgress: Double? {
        if isDragging { return activeProgress }
        return hoverProgress
    }

    public var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let clusters = Self.clusterBookmarks(bookmarks, duration: duration, width: width)

            ZStack(alignment: .topLeading) {
                Canvas(rendersAsynchronously: false) { context, size in
                    drawWaveformOrFallback(in: &context, size: size, bookmarkClusters: clusters)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard duration > 0 else { return }
                            isDragging = true
                            dragProgress = clampedUnit(Double(value.location.x / width))
                        }
                        .onEnded { value in
                            guard duration > 0 else {
                                isDragging = false
                                return
                            }
                            let isClick = abs(value.translation.width) < 3 && abs(value.translation.height) < 3
                            if isClick,
                               let hit = clusters.min(by: { abs($0.centerX - value.location.x) < abs($1.centerX - value.location.x) }),
                               abs(hit.centerX - value.location.x) <= 7 {
                                isDragging = false
                                if let onSelectBookmark {
                                    onSelectBookmark(hit.primary)
                                } else {
                                    onSeek(hit.primary.positionSeconds)
                                }
                                return
                            }
                            let finalProgress = clampedUnit(Double(value.location.x / width))
                            dragProgress = finalProgress
                            isDragging = false
                            onSeek(finalProgress * duration)
                        }
                )
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        guard duration > 0 else {
                            hoverProgress = nil
                            hoveredCluster = nil
                            return
                        }
                        hoverProgress = clampedUnit(Double(location.x / width))
                        if let hit = clusters.min(by: { abs($0.centerX - location.x) < abs($1.centerX - location.x) }),
                           abs(hit.centerX - location.x) <= 7 {
                            hoveredCluster = hit
                        } else {
                            hoveredCluster = nil
                        }
                    case .ended:
                        hoverProgress = nil
                        hoveredCluster = nil
                    }
                }

                if let cluster = hoveredCluster, !isDragging, duration > 0 {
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
        .frame(minHeight: 16, idealHeight: 20, maxHeight: 26)
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                .strokeBorder(isFocused && duration > 0 ? palette.playerAccent : Color.clear, lineWidth: 1.25)
        )
        .focusable(duration > 0)
        .focused($isFocused)
        .focusEffectDisabledIfAvailable()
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

    // MARK: - Canvas Rendering

    private func drawWaveformOrFallback(in context: inout GraphicsContext, size: CGSize, bookmarkClusters: [BookmarkCluster]) {
        let width = size.width
        let height = size.height
        guard width > 2, height > 2 else { return }

        let playheadX = CGFloat(activeProgress) * width

        drawABLoopOverlay(in: &context, size: size)

        if style == .miniSpectrum && spectrum.count == 24 {
            let step = width / 24
            for (i, band) in spectrum.enumerated() {
                let h = max(1, min(height - 4, CGFloat(band) * (height - 4)))
                let rect = CGRect(x: CGFloat(i) * step, y: height - h - 4, width: max(1, step - 2), height: h)
                let color = rect.midX < playheadX ? palette.playerAccent : (palette.resolved?.meterSecondary.color ?? palette.secondaryInk)
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(color))
            }
            context.fill(Path(CGRect(x: 0, y: height - 2, width: playheadX, height: 2)), with: .color(palette.playerAccent))
        } else if peaks.isEmpty {
            drawFallbackProgressBar(in: &context, size: size, playheadX: playheadX)
        } else {
            drawWaveformBars(in: &context, size: size, playheadX: playheadX)
        }

        drawCueMarkers(in: &context, size: size)
        drawBookmarkMarkers(in: &context, size: size, clusters: bookmarkClusters)
        drawABLoopBrackets(in: &context, size: size)

        if let indicatorProgress = isDragging ? activeProgress : hoverProgress, duration > 0 {
            let x = CGFloat(indicatorProgress) * width
            var line = Path()
            line.move(to: CGPoint(x: x, y: 1))
            line.addLine(to: CGPoint(x: x, y: height - 1))
            context.stroke(
                line,
                with: .color(isDragging ? palette.playerAccent : palette.ink.opacity(0.45)),
                lineWidth: 1.0
            )
        }
    }

    private func drawWaveformBars(in context: inout GraphicsContext, size: CGSize, playheadX: CGFloat) {
        let width = size.width
        let height = size.height
        let barWidth: CGFloat = 2.0
        let barGap: CGFloat = 1.5
        let pitch = barWidth + barGap
        let barCount = max(12, Int((width + barGap) / pitch))
        let resampled = resamplePeaks(peaks, to: barCount)

        let baselineY = height * 0.64
        let upperMax = max(3, baselineY - 1.5)
        let lowerMax = max(1.5, height - baselineY - 1.5)

        let playedUpper = GraphicsContext.Shading.color(palette.playerAccent)
        let playedLower = GraphicsContext.Shading.color(palette.playerAccent.opacity(0.38))
        let hoverUpper = GraphicsContext.Shading.color(palette.playerAccent.opacity(0.35))
        let hoverLower = GraphicsContext.Shading.color(palette.playerAccent.opacity(0.16))
        let unplayedUpper = GraphicsContext.Shading.color(palette.ink.opacity(0.20))
        let unplayedLower = GraphicsContext.Shading.color(palette.ink.opacity(0.09))

        let hoverX: CGFloat? = hoverProgress.map { CGFloat($0) * width }

        for idx in 0..<barCount {
            let x = CGFloat(idx) * pitch
            let centerX = x + barWidth * 0.5
            let rawPeak = CGFloat(max(0.0, min(1.0, resampled[idx])))
            let shaped = max(0.08, pow(rawPeak, 0.78))

            let upperH = max(1.5, shaped * upperMax)
            let lowerH = max(1.0, shaped * lowerMax)

            let upperPath = Path(CGRect(x: x, y: baselineY - upperH, width: barWidth, height: upperH))
            let lowerPath = Path(CGRect(x: x, y: baselineY + 0.5, width: barWidth, height: lowerH))

            if centerX <= playheadX {
                context.fill(upperPath, with: playedUpper)
                context.fill(lowerPath, with: playedLower)
            } else if let hx = hoverX, !isDragging, hx > playheadX, centerX <= hx {
                context.fill(upperPath, with: hoverUpper)
                context.fill(lowerPath, with: hoverLower)
            } else {
                context.fill(upperPath, with: unplayedUpper)
                context.fill(lowerPath, with: unplayedLower)
            }
        }

        if duration > 0 && playheadX > 0.5 && playheadX < width - 0.5 {
            var playhead = Path()
            playhead.move(to: CGPoint(x: playheadX, y: 1.5))
            playhead.addLine(to: CGPoint(x: playheadX, y: height - 1.5))
            context.stroke(
                playhead,
                with: .color(palette.playerAccent),
                lineWidth: 1.0
            )
        }
    }

    private func drawFallbackProgressBar(in context: inout GraphicsContext, size: CGSize, playheadX: CGFloat) {
        let width = size.width
        let midY = size.height * 0.5
        let trackHeight: CGFloat = style == .minimalLine ? 1 : ((hoverProgress != nil || isDragging) ? 5 : 4)
        let trackRect = CGRect(x: 0, y: midY - trackHeight * 0.5, width: width, height: trackHeight)
        let corner = CGSize(width: trackHeight * 0.5, height: trackHeight * 0.5)

        context.fill(
            Path(roundedRect: trackRect, cornerSize: corner),
            with: .color(palette.ink.opacity(0.14))
        )

        if let hp = hoverProgress, !isDragging, duration > 0 {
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

        if (hoverProgress != nil || isDragging) && duration > 0 {
            let knobSize: CGFloat = isDragging ? 9 : 8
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
            let x = CGFloat(marker) * size.width
            var tick = Path()
            tick.move(to: CGPoint(x: x, y: 1.5))
            tick.addLine(to: CGPoint(x: x, y: size.height - 1.5))
            context.stroke(
                tick,
                with: .color(palette.ink.opacity(0.35)),
                style: StrokeStyle(lineWidth: 0.75, dash: [2, 2])
            )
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
                with: .color(isHovered ? palette.playerAccent : palette.ink.opacity(0.68)),
                lineWidth: isHovered ? 1.5 : 1.0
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
            context.fill(cap, with: .color(isHovered ? palette.playerAccent : palette.ink))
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
            Path(roundedRect: loopRect, cornerRadius: 1.5),
            with: .color(palette.playerAccent.opacity(0.14))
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
                with: .color(palette.ink.opacity(0.75)),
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
                with: .color(palette.ink.opacity(0.75)),
                lineWidth: 1.0
            )
        }
    }

    // MARK: - Helpers

    private func resamplePeaks(_ source: [Float], to count: Int) -> [Float] {
        guard !source.isEmpty, count > 0 else { return [] }
        if source.count == count { return source }
        var output = [Float](repeating: 0, count: count)
        let ratio = Double(source.count) / Double(count)
        for i in 0..<count {
            let start = Int(Double(i) * ratio)
            let end = max(start + 1, min(source.count, Int(Double(i + 1) * ratio)))
            var peak: Float = 0
            for j in start..<end {
                let v = abs(source[j])
                if v > peak { peak = v }
            }
            output[i] = peak
        }
        return output
    }

    private func clampedUnit(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return max(0.0, min(1.0, value))
    }

    private var accessibilitySummary: String {
        guard duration > 0 else { return "No track loaded" }
        return "\(Self.accessibleTimeString(displayedTimeSeconds)) of \(Self.accessibleTimeString(duration))"
    }

    internal static func formatTimestamp(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    private static func accessibleTimeString(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0 seconds" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return "\(h) hours \(m) minutes \(s) seconds"
        }
        if m > 0 {
            return "\(m) minutes \(s) seconds"
        }
        return "\(s) seconds"
    }
}
