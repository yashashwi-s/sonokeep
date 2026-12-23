import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepAudio

// MARK: - Spectrogram Overlay Selection Logic (Opus Spec §4)

public enum SpectrogramOverlayKind: String, Sendable, Hashable, CaseIterable {
    case nyquist
    case ceiling24k
    case ceiling2205k
    case lossy195k
    case lossy16k
    case detectedCutoff
}

public struct SpectrogramOverlayLine: Identifiable, Sendable, Hashable {
    public var id: String { "\(kind.rawValue)-\(Int(clamped: frequencyHz.rounded()))" }
    public let kind: SpectrogramOverlayKind
    public let frequencyHz: Double
    public let leftLabel: String
    public let detailLabel: String
    public let isDashed: Bool
    public let isCritical: Bool
    public let isAccent: Bool

    public init(
        kind: SpectrogramOverlayKind,
        frequencyHz: Double,
        leftLabel: String,
        detailLabel: String,
        isDashed: Bool,
        isCritical: Bool = false,
        isAccent: Bool = false
    ) {
        self.kind = kind
        self.frequencyHz = frequencyHz
        self.leftLabel = leftLabel
        self.detailLabel = detailLabel
        self.isDashed = isDashed
        self.isCritical = isCritical
        self.isAccent = isAccent
    }
}

public enum SpectrogramOverlayBuilder {
    public static let minLogHz: Double = 40.0

    /// Returns ONLY the reference overlay lines that apply to the file's sample rate and verdict (Opus Spec §4):
    /// - Nyquist (always `sampleRateHz / 2`)
    /// - 24 kHz (48k-source ceiling) only when Nyquist > 24.5 kHz (88.2k, 96k, 192k)
    /// - 22.05 kHz (CD ceiling) only when Nyquist > 22.3 kHz (48k, 88.2k, 96k, 192k; not duplicated on 44.1k)
    /// - 19.5 kHz and 16 kHz (lossy ceilings) when Nyquist >= 20 kHz and relevant (44.1k, or lossy / fakeLossless / low cutoff)
    /// - Detected cutoff (solid accent/red) when cutoff > 500 Hz
    public static func overlayLines(
        sampleRateHz: Double,
        effectiveCutoffHz: Double?,
        verdict: SpectralVerdict
    ) -> [SpectrogramOverlayLine] {
        let safeRate = max(8_000.0, sampleRateHz)
        let nyquist = safeRate * 0.5
        var lines: [SpectrogramOverlayLine] = []

        // 1. Nyquist line (always applies)
        let srLabel = formatKHz(safeRate)
        let nyqLabel = formatKHz(nyquist)
        lines.append(SpectrogramOverlayLine(
            kind: .nyquist,
            frequencyHz: nyquist,
            leftLabel: nyqLabel,
            detailLabel: String(localized: "Nyquist (\(srLabel) file)"),
            isDashed: true
        ))

        // 2. 24 kHz (48k-source ceiling) only for > 48 kHz files (Nyquist > 24.5 kHz)
        if nyquist > 24_500.0 {
            lines.append(SpectrogramOverlayLine(
                kind: .ceiling24k,
                frequencyHz: 24_000.0,
                leftLabel: "24k",
                detailLabel: String(localized: "48k-source ceiling"),
                isDashed: true
            ))
        }

        // 3. 22.05 kHz (CD ceiling) only when Nyquist > 22.3 kHz (48k, 88.2k, 96k, 192k)
        if nyquist > 22_300.0 {
            lines.append(SpectrogramOverlayLine(
                kind: .ceiling2205k,
                frequencyHz: 22_050.0,
                leftLabel: "22.05k",
                detailLabel: String(localized: "CD ceiling (44.1k)"),
                isDashed: true
            ))
        }

        // 4. Lossy reference ceilings (19.5 kHz and 16 kHz) when applicable
        let showLossyLines = nyquist >= 20_000.0 && (
            verdict == .fakeLossless
                || verdict == .lossy
                || safeRate <= 44_200.0
                || ((effectiveCutoffHz ?? nyquist) > 500.0 && (effectiveCutoffHz ?? nyquist) <= 20_800.0)
        )
        if showLossyLines {
            lines.append(SpectrogramOverlayLine(
                kind: .lossy195k,
                frequencyHz: 19_500.0,
                leftLabel: "19.5k",
                detailLabel: String(localized: "Lossy ~320k ceiling"),
                isDashed: true
            ))
            lines.append(SpectrogramOverlayLine(
                kind: .lossy16k,
                frequencyHz: 16_000.0,
                leftLabel: "16k",
                detailLabel: String(localized: "Lossy ~128k ceiling"),
                isDashed: true
            ))
        }

        // 5. Detected cutoff (solid accent or critical red)
        if let cutoff = effectiveCutoffHz, cutoff > 500.0 {
            let clamped = min(nyquist, cutoff)
            lines.append(SpectrogramOverlayLine(
                kind: .detectedCutoff,
                frequencyHz: clamped,
                leftLabel: formatKHz(clamped),
                detailLabel: String(localized: "Detected cutoff"),
                isDashed: false,
                isCritical: verdict == .fakeLossless,
                isAccent: verdict != .fakeLossless
            ))
        }

        return lines.sorted { $0.frequencyHz > $1.frequencyHz }
    }

    /// Maps a frequency in Hz to normalized vertical position `0.0` (top = Nyquist) ... `1.0` (bottom = 0 Hz).
    public static func topDownYFraction(
        forFrequencyHz hz: Double,
        nyquistHz: Double,
        scale: SpectrogramFrequencyScale
    ) -> Double {
        let safeNyquist = max(1.0, nyquistHz)
        let clamped = max(0.0, min(safeNyquist, hz))
        let bottomUpNorm: Double
        switch scale {
        case .linear:
            bottomUpNorm = clamped / safeNyquist
        case .logarithmic:
            let denom = log(max(minLogHz * 2.0, safeNyquist) / minLogHz)
            bottomUpNorm = log(max(minLogHz, clamped) / minLogHz) / max(1e-6, denom)
        }
        return max(0.0, min(1.0, 1.0 - bottomUpNorm))
    }

    /// Maps normalized top-down vertical position `0.0...1.0` back to Hz.
    public static func frequencyHz(
        forTopDownYFraction yFrac: Double,
        nyquistHz: Double,
        scale: SpectrogramFrequencyScale
    ) -> Double {
        let safeNyquist = max(1.0, nyquistHz)
        let bottomUpNorm = max(0.0, min(1.0, 1.0 - yFrac))
        switch scale {
        case .linear:
            return bottomUpNorm * safeNyquist
        case .logarithmic:
            let denom = log(max(minLogHz * 2.0, safeNyquist) / minLogHz)
            return minLogHz * exp(bottomUpNorm * denom)
        }
    }

    public static func formatKHz(_ hz: Double) -> String {
        if hz < 1000.0 {
            return "\(Int(clamped: hz.rounded())) Hz"
        }
        let khz = hz / 1000.0
        if abs(khz - khz.rounded()) < 0.04 {
            return "\(Int(clamped: khz.rounded()))k"
        }
        if abs((khz * 100.0).rounded() - (khz * 10.0).rounded() * 10.0) >= 1.0 {
            return String(format: "%.2fk", khz)
        }
        return String(format: "%.1fk", khz)
    }

    public static func confidenceLabel(_ confidence: Double) -> String {
        if confidence >= 0.85 { return String(localized: "high confidence") }
        if confidence >= 0.65 { return String(localized: "moderate confidence") }
        return String(localized: "low confidence")
    }
}

/// Turns a horizontal position in the picture into track time and back.
/// The picture is either the whole track, or a few excerpts of equal width side by side.
public struct SpectrogramTimeMap: Sendable, Equatable {
    /// Seconds from the start of the track, in order. Empty when the picture covers the whole track.
    public let excerpts: [ClosedRange<Double>]
    public let durationSeconds: Double

    public init(excerpts: [ClosedRange<Double>], durationSeconds: Double) {
        self.excerpts = excerpts
        self.durationSeconds = max(1.0, durationSeconds)
    }

    public func seconds(atXFraction xFraction: Double) -> Double {
        let x = max(0.0, min(1.0, xFraction))
        guard !excerpts.isEmpty else { return x * durationSeconds }
        let scaled = x * Double(excerpts.count)
        let index = min(excerpts.count - 1, Int(scaled))
        let range = excerpts[index]
        return range.lowerBound + (scaled - Double(index)) * (range.upperBound - range.lowerBound)
    }

    /// `isInsideExcerpt` is false when the time falls between two excerpts. The position is then the join between them.
    public func position(atSeconds seconds: Double) -> (xFraction: Double, isInsideExcerpt: Bool) {
        guard !excerpts.isEmpty else {
            return (max(0.0, min(1.0, seconds / durationSeconds)), true)
        }
        let count = Double(excerpts.count)
        for (index, range) in excerpts.enumerated() {
            if seconds < range.lowerBound { return (Double(index) / count, false) }
            if seconds <= range.upperBound {
                let length = max(1e-9, range.upperBound - range.lowerBound)
                return ((Double(index) + (seconds - range.lowerBound) / length) / count, true)
            }
        }
        return (1.0, false)
    }

    public var caption: String {
        switch excerpts.count {
        case 0:
            return String(localized: "The picture shows the whole track.")
        case 1:
            let seconds = Int((excerpts[0].upperBound - excerpts[0].lowerBound).rounded())
            return String(localized: "The picture shows one \(seconds)-second excerpt, not the whole track. Point at it to see the time.")
        default:
            return String(localized: "The picture shows \(excerpts.count) short excerpts side by side, not the whole track. Point at it to see the time.")
        }
    }
}

// MARK: - Spectrogram Sheet View (Opus Spec §4)

public struct SpectrogramSheetView: View {
    public let track: Track
    public let initialResult: SpectralAnalysisResult?
    public var onSeek: ((Double) -> Void)?

    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    private let analyzer = SpectralIntegrityAnalyzer()

    // Opus Spec §4: Grayscale ink default + Magma toggle
    @State private var channelMode: SpectrogramChannelMode = .mid
    @State private var fftSize: Int = 4096
    @State private var frequencyScale: SpectrogramFrequencyScale = .linear
    @State private var spectrogramPalette: SpectrogramPalette = .grayscaleInk

    @State private var analysisResult: SpectralAnalysisResult?
    @State private var isAnalyzing: Bool = false
    @State private var errorMessage: String?
    @State private var hoverPoint: CGPoint?
    @State private var hoverReadout: String?
    @State private var localPlayheadSeconds: Double = 0
    @State private var exportNotice: String?
    @State private var loadedWaveformPeaks: [Float] = []
    @State private var analysisTask: Task<Void, Never>?
    @State private var seekTask: Task<Void, Never>?
    @State private var analysisGeneration: Int = 0
    @State private var isDraggingPlayhead: Bool = false

    // Render at 2x Retina pixel density; plot margins match SpectralIntegrityAnalyzer proportions
    private let renderWidth: Int = 1760
    private let renderHeight: Int = 880
    private let leftMarginFrac: CGFloat = 62.0 / 1760.0
    private let rightMarginFrac: CGFloat = 84.0 / 1760.0
    private let topMarginFrac: CGFloat = 22.0 / 880.0
    private let bottomMarginFrac: CGFloat = 24.0 / 880.0

    public init(
        track: Track,
        initialResult: SpectralAnalysisResult? = nil,
        onSeek: ((Double) -> Void)? = nil
    ) {
        self.track = track
        self.initialResult = initialResult
        self.onSeek = onSeek
    }

    private var effectiveSampleRateHz: Double {
        analysisResult?.sampleRateHz ?? Double(max(8_000, track.sampleRate))
    }

    private var effectiveNyquistHz: Double {
        analysisResult?.nyquistHz ?? (effectiveSampleRateHz * 0.5)
    }

    private var effectiveVerdict: SpectralVerdict {
        if let v = analysisResult?.verdict { return v }
        if let raw = track.spectralVerdict, let parsed = SpectralVerdict(rawValue: raw) {
            return parsed
        }
        return track.isLosslessSource ? .unscanned : .lossy
    }

    private var effectiveCutoffHz: Double? {
        if let cut = analysisResult?.effectiveCutoffHz, cut > 0 { return cut }
        return track.effectiveCutoffHz
    }

    private var verdictSentence: String {
        if let s = analysisResult?.summarySentence, !s.isEmpty {
            return s
        }
        if isAnalyzing {
            return String(localized: "Analyzing spectral integrity for \(track.displayTitle).")
        }
        return String(localized: "Spectral analysis ready for \(track.displayTitle) (\(track.formatBadge)).")
    }

    private var overlays: [SpectrogramOverlayLine] {
        SpectrogramOverlayBuilder.overlayLines(
            sampleRateHz: effectiveSampleRateHz,
            effectiveCutoffHz: effectiveCutoffHz,
            verdict: effectiveVerdict
        )
    }

    private var activeDurationSeconds: Double {
        max(1.0, track.effectiveDurationSeconds)
    }

    private var timeMap: SpectrogramTimeMap {
        SpectrogramTimeMap(
            excerpts: analysisResult?.columnTimeRanges ?? [],
            durationSeconds: activeDurationSeconds
        )
    }

    private var currentPlayheadFraction: Double {
        let seconds: Double
        if appState.playbackProgress.durationSeconds > 0,
           appState.currentTrack?.id == track.id {
            seconds = appState.playbackProgress.currentTimeSeconds
        } else {
            seconds = localPlayheadSeconds
        }
        return max(0.0, min(1.0, seconds / activeDurationSeconds))
    }

    private var hairline: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: SKTokens.space12) {
            headerBar
            spectrogramCanvasCard
            Text(analysisResult == nil ? " " : timeMap.caption)
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .lineLimit(1)
            waveformScrubBar
            verdictSentenceRow
            MasteringDynamicsCardView(track: track)
            controlsFooterBar
        }
        .padding(SKTokens.space16)
        .frame(minWidth: 820, idealWidth: 900, minHeight: 480, idealHeight: 560)
        .background(palette.background)
        .tint(palette.buttonTint)
        .navigationTitle(track.displayTitle)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(verdictSentence)
        .onAppear {
            loadWaveformIfNeeded()
            if let initialResult {
                let desired = currentRenderOptions()
                if initialResult.renderedOptions == desired {
                    analysisResult = initialResult
                } else if !initialResult.cachedFramesDb.isEmpty {
                    analysisResult = initialResult
                    rerenderOrAnalyze()
                } else {
                    scheduleAnalysis()
                }
            } else {
                scheduleAnalysis()
            }
        }
        .onChange(of: channelMode) { _, _ in
            scheduleAnalysis()
        }
        .onChange(of: fftSize) { _, _ in
            scheduleAnalysis()
        }
        .onChange(of: frequencyScale) { _, _ in
            rerenderOrAnalyze()
        }
        .onChange(of: spectrogramPalette) { _, _ in
            rerenderOrAnalyze()
        }
        .onDisappear {
            analysisTask?.cancel()
            analysisTask = nil
            seekTask?.cancel()
            seekTask = nil
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(alignment: .firstTextBaseline, spacing: SKTokens.space12) {
            VStack(alignment: .leading, spacing: 2) {
                let headerTitle: String = {
                    if track.album.isEmpty || track.displayTitle.localizedCaseInsensitiveContains(track.album) {
                        return track.displayTitle
                    }
                    return "\(track.album) · \(track.displayTitle)"
                }()
                Text(headerTitle)
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)

                if !track.artistDisplay.isEmpty {
                    Text(track.artistDisplay)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }
            }

            Spacer()

            Text(formatSummary)
                .font(SKTokens.monoCaption(textSize).monospacedDigit())
                .foregroundStyle(palette.secondaryInk)

            HStack(spacing: SKTokens.space4) {
                SKIntegrityLabel(
                    verdict: effectiveVerdict,
                    sampleRateHz: effectiveSampleRateHz,
                    cutoffHz: effectiveCutoffHz,
                    confidence: analysisResult?.confidence
                )
                if let conf = analysisResult?.confidence, effectiveVerdict != .unscanned {
                    Text("· \(SpectrogramOverlayBuilder.confidenceLabel(conf))")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
            }
        }
    }

    private var formatSummary: String {
        let khz = Int(effectiveSampleRateHz) % 1000 == 0
            ? "\(Int(effectiveSampleRateHz) / 1000)"
            : String(format: "%.1f", effectiveSampleRateHz / 1000.0)
        if track.isLosslessSource {
            return "\(track.format.displayName) \(track.bitDepth)/\(khz)"
        }
        if track.bitrateKbps > 0 {
            return "\(track.format.displayName) \(track.bitrateKbps) kbps"
        }
        return "\(track.format.displayName) \(khz) kHz"
    }

    // MARK: - Interactive Spectrogram Canvas

    private var spectrogramCanvasCard: some View {
        GeometryReader { geo in
            let plotRect = CGRect(
                x: geo.size.width * leftMarginFrac,
                y: geo.size.height * topMarginFrac,
                width: geo.size.width * (1.0 - leftMarginFrac - rightMarginFrac),
                height: geo.size.height * (1.0 - topMarginFrac - bottomMarginFrac)
            )

            ZStack(alignment: .topLeading) {
                if let cgImage = analysisResult?.spectrogramImage {
                    Image(decorative: cgImage, scale: 2.0)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    Rectangle()
                        .fill(
                            spectrogramPalette == .grayscaleInk
                                ? Color(red: 243.0 / 255.0, green: 241.0 / 255.0, blue: 236.0 / 255.0)
                                : Color.black.opacity(0.92)
                        )
                        .overlay {
                            if isAnalyzing {
                                VStack(spacing: SKTokens.space8) {
                                    ProgressView().controlSize(.small)
                                    Text("Rendering spectrogram…")
                                        .font(SKTokens.captionFont(textSize))
                                        .foregroundStyle(
                                            spectrogramPalette == .grayscaleInk
                                                ? grayscaleCanvasInk.opacity(0.76)
                                                : Color.white.opacity(0.82)
                                        )
                                }
                            } else if let errorMessage {
                                Text(errorMessage)
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(canvasCriticalColor)
                                    .padding(SKTokens.space16)
                            }
                        }
                }

                // Crisp Retina left-edge frequency tick labels in SwiftUI (zero baked-image stretching)
                frequencyTicksLayer(in: plotRect, totalWidth: geo.size.width)

                // Applicable reference overlays (crisp Retina SwiftUI labels, zero collision)
                overlayLinesLayer(in: plotRect)

                excerptDividersLayer(in: plotRect)

                // Playhead line synced live to PlaybackProgressState (5 Hz updates without AppState redraws)
                SpectrogramPlayheadLine(
                    playbackProgress: appState.playbackProgress,
                    isCurrentTrack: appState.currentTrack?.id == track.id,
                    timeMap: timeMap,
                    localPlayheadSeconds: localPlayheadSeconds,
                    isDragging: isDraggingPlayhead,
                    plotRect: plotRect,
                    color: canvasAccentColor
                )

                // Hover crosshair
                if let pt = hoverPoint, plotRect.contains(pt) {
                    Path { path in
                        path.move(to: CGPoint(x: pt.x, y: plotRect.minY))
                        path.addLine(to: CGPoint(x: pt.x, y: plotRect.maxY))
                        path.move(to: CGPoint(x: plotRect.minX, y: pt.y))
                        path.addLine(to: CGPoint(x: plotRect.maxX, y: pt.y))
                    }
                    .stroke(
                        spectrogramPalette == .grayscaleInk ? grayscaleCanvasInk.opacity(0.45) : Color.white.opacity(0.45),
                        style: StrokeStyle(lineWidth: 0.75, dash: [3, 3])
                    )
                }

                // Single crisp dB scale legend on right edge (0 to -120 dB; baked CG text disabled)
                VStack(alignment: .trailing) {
                    Text("0")
                    Spacer()
                    Text("dB")
                    Spacer()
                    Text("-120")
                }
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(spectrogramPalette == .grayscaleInk ? grayscaleCanvasInk.opacity(0.78) : Color.white.opacity(0.82))
                .frame(width: max(30, geo.size.width - plotRect.maxX - 8), height: plotRect.height, alignment: .trailing)
                .position(
                    x: geo.size.width - max(15, (geo.size.width - plotRect.maxX - 8) * 0.5) - 2,
                    y: plotRect.midY
                )
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    hoverPoint = location
                    updateHoverReadout(location: location, plotRect: plotRect)
                case .ended:
                    hoverPoint = nil
                    hoverReadout = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isDraggingPlayhead = true
                        updateLocalPlayhead(location: value.location, plotRect: plotRect)
                    }
                    .onEnded { value in
                        updateLocalPlayhead(location: value.location, plotRect: plotRect)
                        isDraggingPlayhead = false
                        seekPlayback(to: localPlayheadSeconds)
                    }
            )
        }
        .frame(minHeight: 280, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .stroke(palette.hairline, lineWidth: hairline)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(verdictSentence)
        .accessibilityValue("Spectrogram canvas for \(track.displayTitle), sample rate \(SpectrogramOverlayBuilder.formatKHz(effectiveSampleRateHz)), \(overlays.count) reference lines")
    }

    private var grayscaleCanvasInk: Color {
        Color(red: 28.0 / 255.0, green: 28.0 / 255.0, blue: 26.0 / 255.0)
    }

    private var grayscaleCanvasPaperPill: Color {
        Color(red: 249.0 / 255.0, green: 248.0 / 255.0, blue: 244.0 / 255.0).opacity(0.92)
    }

    private var canvasCriticalColor: Color {
        Color(nsColor: spectrogramPalette == .grayscaleInk ? SKTokens.criticalColorLightNS : SKTokens.criticalColorDarkNS)
    }

    private var canvasAccentColor: Color {
        if palette.accentColor == .system {
            return spectrogramPalette == .grayscaleInk ? grayscaleCanvasInk : Color.white
        }
        return Color(nsColor: spectrogramPalette == .grayscaleInk
            ? SKTokens.accentLightNSColor(for: palette.accentColor)
            : SKTokens.accentDarkNSColor(for: palette.accentColor))
    }

    /// Thin lines where one excerpt ends and the next begins.
    private func excerptDividersLayer(in plotRect: CGRect) -> some View {
        let count = timeMap.excerpts.count
        return Path { path in
            guard count > 1 else { return }
            for index in 1..<count {
                let x = plotRect.minX + plotRect.width * CGFloat(index) / CGFloat(count)
                path.move(to: CGPoint(x: x, y: plotRect.minY))
                path.addLine(to: CGPoint(x: x, y: plotRect.maxY))
            }
        }
        .stroke(
            spectrogramPalette == .grayscaleInk ? grayscaleCanvasInk.opacity(0.35) : Color.white.opacity(0.35),
            lineWidth: 0.75
        )
        .allowsHitTesting(false)
    }

    private func frequencyTicksLayer(in plotRect: CGRect, totalWidth: CGFloat) -> some View {
        let nyq = effectiveNyquistHz
        let ticks: [Double] = {
            if frequencyScale == .logarithmic {
                let candidates: [Double] = [50, 100, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000, 32_000, 64_000, nyq]
                var kept: [Double] = []
                var lastY: CGFloat = .infinity
                for hz in candidates where hz <= nyq + 1.0 {
                    let clampedHz = min(hz, nyq)
                    let yFrac = SpectrogramOverlayBuilder.topDownYFraction(
                        forFrequencyHz: clampedHz,
                        nyquistHz: nyq,
                        scale: .logarithmic
                    )
                    let y = plotRect.minY + CGFloat(yFrac) * plotRect.height
                    if abs(lastY - y) >= 13 || kept.isEmpty {
                        kept.append(clampedHz)
                        lastY = y
                    }
                }
                return kept
            }
            if nyq <= 25_000 { return [0, 4_000, 8_000, 12_000, 16_000, 20_000, nyq] }
            if nyq <= 50_000 { return [0, 8_000, 16_000, 24_000, 32_000, 40_000, nyq] }
            return [0, 16_000, 32_000, 48_000, 64_000, 80_000, nyq]
        }()
        let textColor = spectrogramPalette == .grayscaleInk ? grayscaleCanvasInk.opacity(0.78) : Color.white.opacity(0.82)
        return ZStack(alignment: .topLeading) {
            ForEach(ticks, id: \.self) { hz in
                let yFrac = SpectrogramOverlayBuilder.topDownYFraction(
                    forFrequencyHz: hz,
                    nyquistHz: nyq,
                    scale: frequencyScale
                )
                let y = plotRect.minY + CGFloat(yFrac) * plotRect.height
                let label: String = {
                    if hz <= 0 { return "0" }
                    if hz < 1_000 { return "\(Int(clamped: hz.rounded()))" }
                    return Int(clamped: hz.rounded()) % 1000 == 0 ? "\(Int(clamped: (hz / 1000.0).rounded()))k" : String(format: "%.1fk", hz / 1000.0)
                }()
                Text(label)
                    .font(SKTokens.monoCaption(textSize).monospacedDigit())
                    .foregroundStyle(textColor)
                    .frame(width: max(28, plotRect.minX - 6), alignment: .trailing)
                    .position(x: max(14, (plotRect.minX - 6) * 0.5), y: y)
            }
        }
    }

    private struct PlacedOverlayItem: Identifiable {
        let line: SpectrogramOverlayLine
        let lineY: CGFloat
        let labelY: CGFloat
        var id: String { line.id }
    }

    /// P1-10: Pure deterministic label layout sorted strictly by descending frequency (highest frequency always on top).
    private func computePlacedOverlays(in plotRect: CGRect) -> [PlacedOverlayItem] {
        let sorted = overlays.sorted { $0.frequencyHz > $1.frequencyHz }
        var placed: [PlacedOverlayItem] = []
        var lastLabelY: CGFloat = plotRect.minY - 16
        for line in sorted {
            let yFrac = SpectrogramOverlayBuilder.topDownYFraction(
                forFrequencyHz: line.frequencyHz,
                nyquistHz: effectiveNyquistHz,
                scale: frequencyScale
            )
            let lineY = plotRect.minY + CGFloat(yFrac) * plotRect.height
            let idealY = max(plotRect.minY + 11, min(plotRect.maxY - 11, lineY))
            let labelY = min(plotRect.maxY - 11, max(idealY, lastLabelY + 17))
            lastLabelY = labelY
            placed.append(PlacedOverlayItem(line: line, lineY: lineY, labelY: labelY))
        }
        return placed
    }

    private func overlayLinesLayer(in plotRect: CGRect) -> some View {
        let placedItems = computePlacedOverlays(in: plotRect)
        let pillBg = spectrogramPalette == .grayscaleInk ? grayscaleCanvasPaperPill : Color.black.opacity(0.76)

        return ZStack(alignment: .topLeading) {
            ForEach(placedItems) { placed in
                let line = placed.line
                let y = placed.lineY
                let adjustedLabelY = placed.labelY

                let lineColor: Color = {
                    switch line.kind {
                    case .nyquist:
                        return spectrogramPalette == .grayscaleInk ? grayscaleCanvasInk.opacity(0.82) : Color.white.opacity(0.78)
                    case .ceiling24k:
                        return spectrogramPalette == .grayscaleInk ? grayscaleCanvasInk.opacity(0.68) : Color.white.opacity(0.68)
                    case .ceiling2205k:
                        return spectrogramPalette == .grayscaleInk ? SKTokens.cautionTextLight : SKTokens.cautionTextDark
                    case .lossy16k, .lossy195k:
                        return canvasCriticalColor
                    case .detectedCutoff:
                        return effectiveVerdict.isSuspect ? canvasCriticalColor : canvasAccentColor
                    }
                }()

                if line.kind == .lossy16k || line.kind == .lossy195k {
                    Path { path in
                        path.move(to: CGPoint(x: plotRect.minX, y: y))
                        path.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                    }
                    .stroke(lineColor.opacity(0.65), style: StrokeStyle(lineWidth: 1.0, dash: [4, 4]))
                }

                Text("\(line.leftLabel) · \(line.detailLabel)")
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(lineColor)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(pillBg, in: RoundedRectangle(cornerRadius: 2, style: .continuous))
                    .fixedSize()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .offset(x: plotRect.minX + 8, y: max(plotRect.minY + 2, adjustedLabelY - 8))
            }
        }
    }

    // MARK: - Waveform Mini-Scrub + Hover Readout

    private var waveformScrubBar: some View {
        HStack(spacing: SKTokens.space12) {
            GeometryReader { geo in
                let peaks = !track.waveformPeaks.isEmpty ? track.waveformPeaks : loadedWaveformPeaks
                ZStack(alignment: .leading) {
                    if peaks.isEmpty {
                        // P1-26: honest single hairline baseline when waveform peaks are not yet cached
                        Rectangle()
                            .fill(palette.hairline)
                            .frame(height: 1)
                            .frame(maxWidth: .infinity)
                    } else {
                        Canvas { context, size in
                            let barCount = min(peaks.count, max(24, Int(size.width / 3)))
                            guard barCount > 0 else { return }
                            let step = Double(peaks.count) / Double(barCount)
                            let barW = max(1.5, size.width / CGFloat(barCount) - 1.0)
                            for i in 0..<barCount {
                                let idx = min(peaks.count - 1, Int(Double(i) * step))
                                let amp = max(0.08, min(1.0, CGFloat(peaks[idx])))
                                let h = amp * size.height * 0.85
                                let rect = CGRect(
                                    x: CGFloat(i) * (size.width / CGFloat(barCount)),
                                    y: (size.height - h) * 0.5,
                                    width: barW,
                                    height: h
                                )
                                context.fill(Path(rect), with: .color(palette.chartStep(2)))
                            }
                        }
                    }

                    SpectrogramMiniPlayheadBar(
                        playbackProgress: appState.playbackProgress,
                        isCurrentTrack: appState.currentTrack?.id == track.id,
                        activeDurationSeconds: activeDurationSeconds,
                        localPlayheadSeconds: localPlayheadSeconds,
                        isDragging: isDraggingPlayhead,
                        width: geo.size.width,
                        height: geo.size.height,
                        color: palette.accent
                    )
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            isDraggingPlayhead = true
                            let frac = max(0.0, min(1.0, Double(value.location.x / max(1, geo.size.width))))
                            localPlayheadSeconds = frac * activeDurationSeconds
                        }
                        .onEnded { value in
                            let frac = max(0.0, min(1.0, Double(value.location.x / max(1, geo.size.width))))
                            let targetSec = frac * activeDurationSeconds
                            localPlayheadSeconds = targetSec
                            isDraggingPlayhead = false
                            seekPlayback(to: targetSec)
                        }
                )
            }
            .frame(height: 24)
            .padding(.horizontal, SKTokens.space8)
            .background(palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                    .stroke(palette.hairline, lineWidth: hairline)
            )
            .focusable()
            .onKeyPressIfAvailable(.leftArrow) {
                let target = max(0, currentPlayheadFraction * activeDurationSeconds - 5.0)
                localPlayheadSeconds = target
                seekPlayback(to: target)
                return .handled
            }
            .onKeyPressIfAvailable(.rightArrow) {
                let target = min(activeDurationSeconds, currentPlayheadFraction * activeDurationSeconds + 5.0)
                localPlayheadSeconds = target
                seekPlayback(to: target)
                return .handled
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Waveform playback scrubber")
            .accessibilityValue("\(WorkbenchFormatters.duration(currentPlayheadFraction * activeDurationSeconds)) of \(WorkbenchFormatters.duration(activeDurationSeconds))")
            .accessibilityHint("Use Left or Right Arrow keys to seek by 5 seconds")
            .accessibilityAdjustableAction { direction in
                let currentSec = currentPlayheadFraction * activeDurationSeconds
                let delta: Double = (direction == .increment) ? 5.0 : -5.0
                let target = max(0, min(activeDurationSeconds, currentSec + delta))
                localPlayheadSeconds = target
                seekPlayback(to: target)
            }

            Text(verbatim: hoverReadout ?? "–")
                .font(SKTokens.monoCaption(textSize).monospacedDigit())
                .foregroundStyle(palette.secondaryInk)
                .frame(minWidth: 196, alignment: .trailing)
                .lineLimit(1)
        }
    }

    // MARK: - Required Plain-Language Verdict Sentence

    private var verdictSentenceRow: some View {
        HStack(spacing: SKTokens.space8) {
            Text(verdictSentence)
                .font(SKTokens.bodyFont(textSize))
                .foregroundStyle(palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let exportNotice {
                Text(exportNotice)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
            }
        }
    }

    // MARK: - Bottom Control Bar

    private var controlsFooterBar: some View {
        HStack(spacing: SKTokens.space12) {
            Picker("Channel", selection: $channelMode) {
                Text("L").tag(SpectrogramChannelMode.left)
                Text("R").tag(SpectrogramChannelMode.right)
                Text("Mid").tag(SpectrogramChannelMode.mid)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 118)
            .accessibilityLabel("Channel mode")

            Picker("FFT Size", selection: $fftSize) {
                Text("2048").tag(2048)
                Text("4096").tag(4096)
                Text("8192").tag(8192)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 152)
            .accessibilityLabel("FFT window size")
            .help("Higher numbers separate pitches better. Lower numbers show quick sounds better.")

            Picker("Frequency Scale", selection: $frequencyScale) {
                Text("Linear").tag(SpectrogramFrequencyScale.linear)
                Text("Log").tag(SpectrogramFrequencyScale.logarithmic)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 112)
            .accessibilityLabel("Frequency scale")

            Picker("Color Ramp", selection: $spectrogramPalette) {
                Text("Grayscale").tag(SpectrogramPalette.grayscaleInk)
                Text("Magma").tag(SpectrogramPalette.magmaObsidian)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 136)
            .accessibilityLabel("Spectrogram color ramp")

            Spacer()

            Button("Export PNG") {
                exportSpectrogramPNG()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(analysisResult?.spectrogramImage == nil)

            Button("Done") {
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .keyboardShortcut(.escape, modifiers: [])
        }
    }

    // MARK: - Analysis, Hover & Export Logic

    private func currentRenderOptions(
        drawLegendText: Bool = false,
        drawOverlayLabels: Bool = false
    ) -> SpectrogramRenderOptions {
        SpectrogramRenderOptions(
            width: renderWidth,
            height: renderHeight,
            fftSize: fftSize,
            palette: spectrogramPalette,
            frequencyScale: frequencyScale,
            channelMode: channelMode,
            minDb: -120.0,
            maxDb: 0.0,
            drawLegendText: drawLegendText,
            drawOverlayLabels: drawOverlayLabels
        )
    }

    private func scheduleAnalysis() {
        analysisTask?.cancel()
        analysisGeneration &+= 1
        let generation = analysisGeneration
        analysisTask = Task { @MainActor in
            await runAnalysis(generation: generation)
        }
    }

    private func rerenderOrAnalyze() {
        if let existing = analysisResult, !existing.cachedFramesDb.isEmpty {
            analysisTask?.cancel()
            analysisGeneration &+= 1
            let generation = analysisGeneration
            let opts = currentRenderOptions()
            analysisTask = Task { @MainActor in
                let updated = await Task.detached(priority: .userInitiated) {
                    SpectralIntegrityAnalyzer.rerenderSpectrogram(from: existing, options: opts)
                }.value
                guard !Task.isCancelled, analysisGeneration == generation else { return }
                analysisResult = updated
            }
        } else {
            scheduleAnalysis()
        }
    }

    private func loadWaveformIfNeeded() {
        guard track.waveformPeaks.isEmpty, loadedWaveformPeaks.isEmpty else { return }
        let trackID = track.id
        let db = appState.database
        Task {
            if let peaks = try? await db.fetchWaveform(trackID: trackID), !peaks.isEmpty {
                await MainActor.run {
                    loadedWaveformPeaks = peaks
                }
            }
        }
    }

    private func runAnalysis(generation: Int) async {
        isAnalyzing = true
        errorMessage = nil
        defer {
            if analysisGeneration == generation {
                isAnalyzing = false
            }
        }

        let opts = currentRenderOptions()

        do {
            let result = try await analyzer.analyze(
                track: track,
                renderSpectrogram: true,
                options: opts
            )
            guard !Task.isCancelled, analysisGeneration == generation else { return }
            analysisResult = result
            // P0-6: persist spectral verdict & detected cutoff into SQLite and AppState.
            // Looking at one channel or another FFT size must not change the verdict saved with the default settings.
            let defaults = SpectrogramRenderOptions()
            guard opts.channelMode == defaults.channelMode, opts.fftSize == defaults.fftSize else { return }
            await appState.recordSpectralAnalysisResult(
                trackID: track.id,
                verdict: result.verdict,
                effectiveCutoffHz: result.effectiveCutoffHz
            )
        } catch {
            guard !Task.isCancelled, analysisGeneration == generation else { return }
            errorMessage = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not render spectrogram."))
        }
    }

    private func updateHoverReadout(location: CGPoint, plotRect: CGRect) {
        guard plotRect.width > 1, plotRect.height > 1, plotRect.contains(location) else {
            hoverReadout = nil
            return
        }
        let xFrac = max(0.0, min(1.0, Double((location.x - plotRect.minX) / plotRect.width)))
        let yFrac = max(0.0, min(1.0, Double((location.y - plotRect.minY) / plotRect.height)))
        let hz = SpectrogramOverlayBuilder.frequencyHz(
            forTopDownYFraction: yFrac,
            nyquistHz: effectiveNyquistHz,
            scale: frequencyScale
        )
        let seconds = timeMap.seconds(atXFraction: xFrac)
        let estDb = sampleEstimatedDb(atXFraction: xFrac, yFraction: yFrac)
        hoverReadout = String(format: "%.1f kHz · %@ · %d dB", hz / 1000.0, WorkbenchFormatters.duration(seconds), Int(estDb.rounded()))
    }

    private func sampleEstimatedDb(atXFraction xFrac: Double, yFraction yFrac: Double) -> Double {
        guard let result = analysisResult, !result.cachedFramesDb.isEmpty else {
            return -120.0
        }
        let frames = result.cachedFramesDb
        let frameIndex = max(0, min(frames.count - 1, Int((xFrac * Double(frames.count - 1)).rounded())))
        let bins = frames[frameIndex]
        guard !bins.isEmpty else { return -120.0 }
        let hz = SpectrogramOverlayBuilder.frequencyHz(
            forTopDownYFraction: yFrac,
            nyquistHz: effectiveNyquistHz,
            scale: frequencyScale
        )
        let normFreq = effectiveNyquistHz > 0 ? max(0.0, min(1.0, hz / effectiveNyquistHz)) : 0.0
        let binIndex = max(0, min(bins.count - 1, Int((normFreq * Double(bins.count - 1)).rounded())))
        let db = Double(bins[binIndex])
        return db.isFinite ? max(-120.0, min(0.0, db)) : -120.0
    }

    private func updateLocalPlayhead(location: CGPoint, plotRect: CGRect) {
        guard plotRect.width > 1 else { return }
        let xFrac = max(0.0, min(1.0, Double((location.x - plotRect.minX) / plotRect.width)))
        localPlayheadSeconds = timeMap.seconds(atXFraction: xFrac)
    }

    private func seekPlayback(to seconds: Double) {
        if let onSeek, appState.currentTrack?.id == track.id {
            onSeek(seconds)
            return
        }
        if appState.currentTrack?.id == track.id {
            appState.seek(to: seconds)
        } else {
            seekTask?.cancel()
            let targetTrack = track
            seekTask = Task { @MainActor in
                await appState.playTrack(targetTrack)
                guard !Task.isCancelled, appState.currentTrack?.id == targetTrack.id else { return }
                appState.seek(to: seconds)
            }
        }
    }

    private func exportSpectrogramPNG() {
        guard let result = analysisResult else { return }
        let exportOptions = currentRenderOptions(drawLegendText: true, drawOverlayLabels: true)
        let safeName = track.displayTitle
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let defaultName = "\(safeName) - Spectrogram.png"
        guard let destination = NativeFilePanels.chooseSaveFile(
            title: String(localized: "Export Spectrogram PNG"),
            defaultFilename: defaultName,
            allowedContentTypes: [.png]
        ) else { return }

        let description = verdictSentence
        Task {
            let pngData: Data? = await Task.detached(priority: .userInitiated) {
                let image: CGImage?
                if !result.cachedFramesDb.isEmpty {
                    image = SpectralIntegrityAnalyzer.rerenderSpectrogram(from: result, options: exportOptions).spectrogramImage
                        ?? result.spectrogramImage
                } else {
                    image = result.spectrogramImage
                }
                guard let image else { return nil }
                return SpectralIntegrityAnalyzer.pngData(from: image, description: description)
            }.value
            await MainActor.run {
                guard let pngData else {
                    exportNotice = String(localized: "Export failed.")
                    return
                }
                do {
                    try pngData.write(to: destination, options: .atomic)
                    exportNotice = String(localized: "Exported \(destination.lastPathComponent)")
                } catch {
                    exportNotice = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not export spectrogram image."))
                }
            }
        }
    }
}

private struct SpectrogramPlayheadLine: View {
    @ObservedObject var playbackProgress: PlaybackProgressState
    let isCurrentTrack: Bool
    let timeMap: SpectrogramTimeMap
    let localPlayheadSeconds: Double
    let isDragging: Bool
    let plotRect: CGRect
    let color: Color

    var body: some View {
        let seconds = (!isDragging && isCurrentTrack && playbackProgress.durationSeconds > 0)
            ? playbackProgress.currentTimeSeconds
            : localPlayheadSeconds
        let position = timeMap.position(atSeconds: seconds)
        let playheadX = plotRect.minX + CGFloat(position.xFraction) * plotRect.width
        Path { path in
            path.move(to: CGPoint(x: playheadX, y: plotRect.minY))
            path.addLine(to: CGPoint(x: playheadX, y: plotRect.maxY))
        }
        .stroke(color.opacity(position.isInsideExcerpt ? 1.0 : 0.4), lineWidth: 1.5)
        .allowsHitTesting(false)
    }
}

private struct SpectrogramMiniPlayheadBar: View {
    @ObservedObject var playbackProgress: PlaybackProgressState
    let isCurrentTrack: Bool
    let activeDurationSeconds: Double
    let localPlayheadSeconds: Double
    let isDragging: Bool
    let width: CGFloat
    let height: CGFloat
    let color: Color

    var body: some View {
        let seconds = (!isDragging && isCurrentTrack && playbackProgress.durationSeconds > 0)
            ? playbackProgress.currentTimeSeconds
            : localPlayheadSeconds
        let frac = max(0.0, min(1.0, seconds / max(1.0, activeDurationSeconds)))
        Rectangle()
            .fill(color)
            .frame(width: 2, height: height)
            .offset(x: CGFloat(frac) * max(0, width - 2))
            .allowsHitTesting(false)
    }
}
