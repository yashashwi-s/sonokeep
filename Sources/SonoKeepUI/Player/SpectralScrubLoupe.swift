import SwiftUI
import SonoKeepCore

extension StudioAppearancePreferences {
    var waveformInkPreset: StudioAccentPresetID? {
        if case .preset(let ink) = accentSource { return ink }
        return nil
    }
}

/// Shared by the transport and magnifier. Never interpolate between measured buckets.
struct SpectralWaveformPrint {
    let scale: CGFloat
    let dark: Bool
    let presentation: WaveformPresentation
    let archivalPreset: StudioAccentPresetID?

    var reference: WaveKReferencePalette { .resolved(isDark: dark) }
    var pitch: CGFloat { (1.75 * scale).rounded() / scale }

    func draw(_ columns: [SpectralWaveformColumn], in context: inout GraphicsContext,
              size: CGSize, progress: Double, measuredRMS: Bool) {
        guard !columns.isEmpty, size.height > 2 else { return }
        let pixel = 1 / scale
        let step = size.width / CGFloat(columns.count)
        let center = (size.height * 0.5 * scale).rounded() / scale
        let range = center - pixel
        let head = (size.width * progress * scale).rounded() / scale
        for (i, column) in columns.enumerated() where column.peak > 0 {
            let x = (CGFloat(i) * step * scale).rounded() / scale
            let end = (CGFloat(i + 1) * step * scale).rounded() / scale
            let width = max(pixel, end - x - (end - x >= 4 * pixel ? pixel : 0))
            let ink = SpectralWaveformLayout.inkColor(
                for: column.bin, isDark: dark, presentation: presentation, archivalPreset: archivalPreset
            ).color
            let extent = max(pixel, (CGFloat(column.peak) * range * scale).rounded() / scale)
            let rect = CGRect(x: x, y: center - extent, width: width, height: extent * 2)
            let played = rect.midX <= head
            if played {
                context.fill(Path(rect), with: .color(ink.opacity(measuredRMS ? 0.78 : 1)))
            } else {
                let inset = rect.insetBy(dx: pixel / 2, dy: pixel / 2)
                context.stroke(Path(inset), with: .color(ink.opacity(0.74)), lineWidth: pixel)
            }
            let rms = (CGFloat(column.rms) * range * scale).rounded() / scale
            if measuredRMS, rms > 0 {
                let core = CGRect(x: x, y: center - rms, width: width, height: rms * 2)
                context.fill(Path(core), with: .color(ink.opacity(played ? 1 : 0.48)))
            }
        }
        let cursor = CGRect(x: min(size.width - pixel, head), y: 0, width: pixel, height: size.height)
        context.fill(Path(cursor), with: .color(reference.primaryInk.color))
    }
}

struct SpectralScrubLoupe: View {
    static let canvasWidth: CGFloat = 152

    /// Returns the window zoom factor so `canvasWidth` renders at exact `magnification`× points-per-second
    /// relative to the full `timelineWidth` scrub bar (matching `MobileSpectralScrubLoupe`).
    static func horizontalZoomFactor(timelineWidth: CGFloat, magnification: Double = 4.0) -> Double {
        let effectiveWidth = max(canvasWidth, timelineWidth)
        return max(1.0, magnification * Double(effectiveWidth) / Double(canvasWidth))
    }

    let peaks: [Float]
    let rms: [Float]
    let bins: [SpectralWaveformBin]?
    let progress: Double
    let duration: Double
    let timelineWidth: CGFloat
    let printStyle: SpectralWaveformPrint

    init(
        peaks: [Float],
        rms: [Float],
        bins: [SpectralWaveformBin]?,
        progress: Double,
        duration: Double,
        timelineWidth: CGFloat = 380,
        printStyle: SpectralWaveformPrint
    ) {
        self.peaks = peaks
        self.rms = rms
        self.bins = bins
        self.progress = progress
        self.duration = duration
        self.timelineWidth = timelineWidth
        self.printStyle = printStyle
    }

    var body: some View {
        let zoom = Self.horizontalZoomFactor(timelineWidth: timelineWidth, magnification: 4.0)
        let slice = SpectralWaveformLayout.loupeWindow(
            peaks: peaks, rms: rms, spectralBins: bins, progress: progress,
            zoomFactor: zoom, targetColumns: Int(Self.canvasWidth / printStyle.pitch)
        )
        let values = slice.centerBin.percentages
        let ref = printStyle.reference
        VStack(spacing: 3) {
            HStack {
                Text(WaveformSeekbarView.formatTimestamp(duration * progress))
                Spacer()
                Text("4×").foregroundStyle(ref.secondaryInk.color)
            }
            Canvas { context, size in
                printStyle.draw(slice.columns, in: &context, size: size, progress: slice.centerFraction,
                                measuredRMS: rms.count == peaks.count)
            }
            HStack(spacing: 0) {
                if bins?.count == peaks.count {
                    Text("LOW \(values.low)%").foregroundStyle(ref.terracottaLow.color)
                    Spacer()
                    Text("MID \(values.mid)%")
                    Spacer()
                    Text("HIGH \(values.high)%").foregroundStyle(ref.celadonHigh.color)
                } else {
                    Text("Spectrum unavailable")
                }
            }.font(.system(size: 9, weight: .medium, design: .monospaced))
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .foregroundStyle(ref.primaryInk.color)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(width: 168, height: 68)
        .background(ref.instrumentPaper.color)
        .overlay(Rectangle().strokeBorder(ref.secondaryInk.color, lineWidth: 1 / printStyle.scale))
        .allowsHitTesting(false)
    }
}
