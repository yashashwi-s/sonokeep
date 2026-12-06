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
    public var id: String { "\(kind.rawValue)-\(Int(frequencyHz.rounded()))" }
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
            detailLabel: "Nyquist (\(srLabel) file)",
            isDashed: true
        ))

        // 2. 24 kHz (48k-source ceiling) only for > 48 kHz files (Nyquist > 24.5 kHz)
        if nyquist > 24_500.0 {
            lines.append(SpectrogramOverlayLine(
                kind: .ceiling24k,
                frequencyHz: 24_000.0,
                leftLabel: "24k",
                detailLabel: "48k-source ceiling",
                isDashed: true
            ))
        }

        // 3. 22.05 kHz (CD ceiling) only when Nyquist > 22.3 kHz (48k, 88.2k, 96k, 192k)
        if nyquist > 22_300.0 {
            lines.append(SpectrogramOverlayLine(
                kind: .ceiling2205k,
                frequencyHz: 22_050.0,
                leftLabel: "22.05k",
                detailLabel: "CD ceiling (44.1k)",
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
                detailLabel: "Lossy ~320k ceiling",
                isDashed: true
            ))
            lines.append(SpectrogramOverlayLine(
                kind: .lossy16k,
                frequencyHz: 16_000.0,
                leftLabel: "16k",
                detailLabel: "Lossy ~128k ceiling",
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
                detailLabel: "Detected cutoff",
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
            return "\(Int(hz.rounded())) Hz"
        }
        let khz = hz / 1000.0
        if abs(khz - khz.rounded()) < 0.04 {
            return "\(Int(khz.rounded()))k"
        }
        if abs((khz * 100.0).rounded() - (khz * 10.0).rounded() * 10.0) >= 1.0 {
            return String(format: "%.2fk", khz)
        }
        return String(format: "%.1fk", khz)
    }

    public static func confidenceLabel(_ confidence: Double) -> String {
        if confidence >= 0.85 { return "high confidence" }
        if confidence >= 0.65 { return "moderate confidence" }
        return "low confidence"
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

    // Matches SpectralIntegrityAnalyzer.renderSpectrogramImage plot margins (880 x 440)
    private let renderWidth: Int = 880
    private let renderHeight: Int = 440
    private let leftMarginFrac: CGFloat = 62.0 / 880.0
    private let rightMarginFrac: CGFloat = 48.0 / 880.0
    private let topMarginFrac: CGFloat = 22.0 / 440.0
    private let bottomMarginFrac: CGFloat = 24.0 / 440.0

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
        return (track.isLossless || track.format.isLossless) ? .unscanned : .lossy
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
            return "Analyzing spectral integrity for \(track.displayTitle)."
        }
        return "Spectral analysis ready for \(track.displayTitle) (\(track.formatBadge))."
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
            waveformScrubBar
            verdictSentenceRow
            controlsFooterBar
        }
        .padding(SKTokens.space16)
        .frame(minWidth: 760, idealWidth: 880, minHeight: 480, idealHeight: 560)
        .background(palette.background)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(verdictSentence)
        .onAppear {
            if let initialResult {
                analysisResult = initialResult
            } else {
                Task { await runAnalysis() }
            }
        }
        .onChange(of: channelMode) { _, _ in
            Task { await runAnalysis() }
        }
        .onChange(of: fftSize) { _, _ in
            Task { await runAnalysis() }
        }
        .onChange(of: frequencyScale) { _, _ in
            Task { await runAnalysis() }
        }
        .onChange(of: spectrogramPalette) { _, _ in
            Task { await runAnalysis() }
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(alignment: .firstTextBaseline, spacing: SKTokens.space12) {
            VStack(alignment: .leading, spacing: 2) {
                let headerTitle = track.album.isEmpty
                    ? track.displayTitle
                    : "\(track.album) - \(track.displayTitle)"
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
                    cutoffHz: effectiveCutoffHz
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
        if track.isLossless || track.format.isLossless {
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
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    Rectangle()
                        .fill(spectrogramPalette == .grayscaleInk ? palette.background : Color.black.opacity(0.92))
                        .overlay {
                            if isAnalyzing {
                                VStack(spacing: SKTokens.space8) {
                                    ProgressView().controlSize(.small)
                                    Text("Rendering spectrogram...")
                                        .font(SKTokens.captionFont(textSize))
                                        .foregroundStyle(palette.secondaryInk)
                                }
                            } else if let errorMessage {
                                Text(errorMessage)
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(SKTokens.criticalColor)
                                    .padding(SKTokens.space16)
                            }
                        }
                }

                // Applicable reference overlays (only lines that apply to this file's sample rate)
                overlayLinesLayer(in: plotRect)

                // Playhead line synced to playback
                let playheadX = plotRect.minX + CGFloat(currentPlayheadFraction) * plotRect.width
                Path { path in
                    path.move(to: CGPoint(x: playheadX, y: plotRect.minY))
                    path.addLine(to: CGPoint(x: playheadX, y: plotRect.maxY))
                }
                .stroke(palette.accent, lineWidth: 1.5)

                // Hover crosshair
                if let pt = hoverPoint, plotRect.contains(pt) {
                    Path { path in
                        path.move(to: CGPoint(x: pt.x, y: plotRect.minY))
                        path.addLine(to: CGPoint(x: pt.x, y: plotRect.maxY))
                        path.move(to: CGPoint(x: plotRect.minX, y: pt.y))
                        path.addLine(to: CGPoint(x: plotRect.maxX, y: pt.y))
                    }
                    .stroke(
                        spectrogramPalette == .grayscaleInk ? palette.ink.opacity(0.4) : Color.white.opacity(0.45),
                        style: StrokeStyle(lineWidth: 0.75, dash: [3, 3])
                    )
                }

                // Explicit dB scale labels (0 to -120 dB) aligned on right edge
                VStack {
                    Text("0")
                    Spacer()
                    Text("dB")
                    Spacer()
                    Text("-120")
                }
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(spectrogramPalette == .grayscaleInk ? palette.secondaryInk : Color.white.opacity(0.75))
                .frame(width: max(30, geo.size.width * rightMarginFrac - 12), height: plotRect.height)
                .position(
                    x: geo.size.width - max(18, geo.size.width * rightMarginFrac * 0.42),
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
                        seekFromLocation(value.location, plotRect: plotRect)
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

    private func overlayLinesLayer(in plotRect: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(overlays) { line in
                // Draw lossy reference lines (16k, 19.5k) and crisp left-edge tags cleanly in SwiftUI
                // (Nyquist, 22.05k, 24k, and cutoff are already rendered in the CGImage; we add 16k/19.5k
                // plus crisp accessible/interactive markers for all applicable overlays).
                let yFrac = SpectrogramOverlayBuilder.topDownYFraction(
                    forFrequencyHz: line.frequencyHz,
                    nyquistHz: effectiveNyquistHz,
                    scale: frequencyScale
                )
                let y = plotRect.minY + CGFloat(yFrac) * plotRect.height

                if line.kind == .lossy16k || line.kind == .lossy195k {
                    Path { path in
                        path.move(to: CGPoint(x: plotRect.minX, y: y))
                        path.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                    }
                    .stroke(
                        SKTokens.criticalColor.opacity(0.65),
                        style: StrokeStyle(lineWidth: 1.0, dash: [4, 4])
                    )

                    Text("\(line.leftLabel) \(line.detailLabel)")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(SKTokens.criticalColor)
                        .padding(.horizontal, SKTokens.space4)
                        .background(
                            (spectrogramPalette == .grayscaleInk ? palette.surface : Color.black.opacity(0.65))
                                .opacity(0.85),
                            in: RoundedRectangle(cornerRadius: 2, style: .continuous)
                        )
                        .position(x: plotRect.minX + 86, y: max(plotRect.minY + 10, y - 9))
                }
            }
        }
    }

    // MARK: - Waveform Mini-Scrub + Hover Readout

    private var waveformScrubBar: some View {
        HStack(spacing: SKTokens.space12) {
            GeometryReader { geo in
                let peaks = track.waveformPeaks.isEmpty
                    ? Array(repeating: Float(0.25), count: 64)
                    : track.waveformPeaks
                ZStack(alignment: .leading) {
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

                    Rectangle()
                        .fill(palette.accent)
                        .frame(width: 2, height: geo.size.height)
                        .offset(x: CGFloat(currentPlayheadFraction) * max(0, geo.size.width - 2))
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let frac = max(0.0, min(1.0, Double(value.location.x / max(1, geo.size.width))))
                            let targetSec = frac * activeDurationSeconds
                            localPlayheadSeconds = targetSec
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

            Text(hoverReadout ?? "hover: -")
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

    private func runAnalysis() async {
        isAnalyzing = true
        errorMessage = nil
        defer { isAnalyzing = false }

        let opts = SpectrogramRenderOptions(
            width: renderWidth,
            height: renderHeight,
            fftSize: fftSize,
            palette: spectrogramPalette,
            frequencyScale: frequencyScale,
            channelMode: channelMode,
            minDb: -120.0,
            maxDb: 0.0
        )

        do {
            let result = try await analyzer.analyze(
                track: track,
                renderSpectrogram: true,
                options: opts
            )
            analysisResult = result
        } catch {
            errorMessage = "Could not render spectrogram: \(error.localizedDescription)"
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
        let seconds = xFrac * activeDurationSeconds
        let estDb = sampleEstimatedDb(atXFraction: xFrac, yFraction: yFrac)
        hoverReadout = String(format: "%.1f kHz · %@ · %d dB", hz / 1000.0, WorkbenchFormatters.duration(seconds), Int(estDb.rounded()))
    }

    private func sampleEstimatedDb(atXFraction xFrac: Double, yFraction yFrac: Double) -> Double {
        guard let cgImage = analysisResult?.spectrogramImage else {
            return -120.0 + (1.0 - yFrac) * 120.0
        }
        let px = Int(round((Double(leftMarginFrac) + xFrac * Double(1.0 - leftMarginFrac - rightMarginFrac)) * Double(cgImage.width)))
        let py = Int(round((Double(topMarginFrac) + yFrac * Double(1.0 - topMarginFrac - bottomMarginFrac)) * Double(cgImage.height)))
        let clampedX = max(0, min(cgImage.width - 1, px))
        let clampedY = max(0, min(cgImage.height - 1, py))
        guard let cropped = cgImage.cropping(to: CGRect(x: clampedX, y: clampedY, width: 1, height: 1)),
              let provider = cropped.dataProvider,
              let data = provider.data,
              let bytes = CFDataGetBytePtr(data),
              CFDataGetLength(data) >= 3 else {
            return -96.0
        }
        let r = Double(bytes[0]) / 255.0
        let g = Double(bytes[1]) / 255.0
        let b = Double(bytes[2]) / 255.0
        let luma = 0.299 * r + 0.587 * g + 0.114 * b
        // In grayscaleInk, dark ink = high energy (0 dB); in magmaObsidian, bright = high energy
        let energyNorm = spectrogramPalette == .grayscaleInk ? (1.0 - luma) : luma
        return max(-120.0, min(0.0, -120.0 + energyNorm * 120.0))
    }

    private func seekFromLocation(_ location: CGPoint, plotRect: CGRect) {
        guard plotRect.width > 1 else { return }
        let xFrac = max(0.0, min(1.0, Double((location.x - plotRect.minX) / plotRect.width)))
        let targetSeconds = xFrac * activeDurationSeconds
        localPlayheadSeconds = targetSeconds
        seekPlayback(to: targetSeconds)
    }

    private func seekPlayback(to seconds: Double) {
        if let onSeek {
            onSeek(seconds)
            return
        }
        if appState.currentTrack?.id == track.id {
            appState.seek(to: seconds)
        } else {
            Task {
                await appState.playTrack(track)
                appState.seek(to: seconds)
            }
        }
    }

    private func exportSpectrogramPNG() {
        guard let image = analysisResult?.spectrogramImage else { return }
        let safeName = track.displayTitle
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let defaultName = "\(safeName) - Spectrogram.png"
        guard let destination = NativeFilePanels.chooseSaveFile(
            title: "Export Spectrogram PNG",
            defaultFilename: defaultName,
            allowedContentTypes: [.png]
        ) else { return }

        guard let pngData = SpectralIntegrityAnalyzer.pngData(from: image, description: verdictSentence) else {
            exportNotice = "Export failed."
            return
        }
        do {
            try pngData.write(to: destination, options: .atomic)
            exportNotice = "Exported \(destination.lastPathComponent)"
        } catch {
            exportNotice = "Export failed: \(error.localizedDescription)"
        }
    }
}
