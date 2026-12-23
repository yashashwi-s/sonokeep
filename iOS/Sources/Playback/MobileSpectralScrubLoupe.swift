import SwiftUI
import SonoKeepCore
import SonoKeepAudio

struct MobileWaveformStrip: View {
    @ObservedObject var state: MobileWaveformState
    let fallback: [Float]
    let progress: Double
    @State private var columns: [SpectralWaveformColumn] = []

    private struct Source: Equatable {
        let track: UUID?
        let envelope: WaveformEnvelope?
        let fallback: [Float]
        let count: Int
    }

    var body: some View {
        GeometryReader { space in
            let source = Source(track: state.trackID, envelope: state.envelope, fallback: fallback,
                                count: max(1, Int(space.size.width / 1.75)))
            SpectralPrint(columns: columns, progress: progress, hasRMS: source.envelope != nil, onPaper: false)
                .onChange(of: source, initial: true) { _, next in
                    // Playback ticks only move the fill boundary. Re-bin on source or width changes.
                    columns = SpectralWaveformLayout.columns(
                        peaks: next.envelope?.peaks ?? next.fallback, rms: next.envelope?.rms ?? [],
                        spectralBins: next.envelope?.spectralBins, targetColumns: next.count
                    )
                }
        }
    }
}

private struct SpectralPrint: View {
    let columns: [SpectralWaveformColumn]
    let progress: Double
    let hasRMS: Bool
    /// The loupe is a strip of paper. The timeline is drawn on the page of the look.
    var onPaper = true
    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.displayScale) private var scale

    var body: some View {
        let dark = palette.studio.isDark
        let ref = WaveKReferencePalette.resolved(isDark: dark)
        let look = studio.value.look
        let preset: StudioAccentPresetID? = {
            if case .preset(let ink) = look.accentSource { return ink }
            return nil
        }()
        Canvas { context, size in
            let pixel = 1 / scale
            let mid = size.height / 2
            if columns.isEmpty {
                let line = CGRect(x: 0, y: mid - pixel, width: size.width, height: 2 * pixel)
                context.fill(Path(line), with: .color(ref.secondaryInk.color))
                return
            }
            let pitch = size.width / CGFloat(columns.count)
            for (index, column) in columns.enumerated() where column.peak > 0 {
                let x = (CGFloat(index) * pitch * scale).rounded() / scale
                let w = max(pixel, ((CGFloat(index + 1) * pitch * scale).rounded() / scale) - x - pixel)
                let peak = max(pixel, CGFloat(column.peak) * (mid - pixel))
                let color = SpectralWaveformLayout.inkColor(
                    for: column.bin, isDark: dark, presentation: look.waveformPresentation, archivalPreset: preset
                ).color
                let rect = CGRect(x: x, y: mid - peak, width: w, height: 2 * peak)
                let elapsed = x <= progress * size.width
                if elapsed {
                    context.fill(Path(rect), with: .color(color.opacity(0.72)))
                } else {
                    context.stroke(Path(rect), with: .color(color), lineWidth: pixel)
                }
                if hasRMS, column.rms > 0 {
                    let rms = CGFloat(column.rms) * (mid - pixel)
                    let core = CGRect(x: x, y: mid - rms, width: w, height: rms * 2)
                    context.fill(Path(core), with: .color(color))
                }
            }
        }
        .background(onPaper ? ref.instrumentPaper.color : .clear)
        .accessibilityHidden(true)
    }
}

struct MobileSpectralScrubLoupe: View {
    @ObservedObject var state: MobileWaveformState
    let progress: Double
    let seconds: Double
    let speed: String
    let isPad: Bool
    let timelineWidth: CGFloat
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.displayScale) private var scale

    private var time: String {
        let tenths = Int(clamped: max(0, seconds) * 10)
        return String(format: "%d:%02d.%d", tenths / 600, tenths / 10 % 60, tenths % 10)
    }

    var body: some View {
        let width: CGFloat = isPad ? 208 : 148
        let height: CGFloat = isPad ? 80 : 64
        let center = SpectralWaveformLayout.clampedLoupeCenterX(
            anchorX: progress * timelineWidth + 9, loupeWidth: width, containerWidth: timelineWidth + 18
        )
        let paper = WaveKReferencePalette.resolved(isDark: palette.studio.isDark)
        let envelope = state.envelope
        // Account for the smaller viewport so equal time spans occupy four times as many points.
        let window = SpectralWaveformLayout.loupeWindow(
            peaks: envelope?.peaks ?? [], rms: envelope?.rms ?? [], spectralBins: envelope?.spectralBins,
            progress: progress, zoomFactor: 4 * timelineWidth / (width - 12), targetColumns: Int((width - 12) / 1.75)
        )
        let pct = window.centerBin.percentages
        VStack(spacing: 2) {
            HStack {
                Text(time)
                Spacer()
                Text("4× · \(speed)")
            }
            .font(.caption.monospaced().weight(.medium))
            SpectralPrint(columns: window.columns, progress: window.centerFraction, hasRMS: true)
                .overlay(alignment: .leading) {
                    Rectangle().fill(paper.primaryInk.color).frame(width: 1)
                        .offset(x: (width - 13) * window.centerFraction)
                }
            if envelope?.spectralBins != nil {
                Text("L \(pct.low)%  M \(pct.mid)%  H \(pct.high)%")
                    .accessibilityLabel("Low \(pct.low) percent, mid \(pct.mid) percent, high \(pct.high) percent")
            } else {
                Text("Spectrum unavailable")
            }
        }
        .font(.caption2.monospaced())
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .lineLimit(1).minimumScaleFactor(0.65)
        .padding(.horizontal, 6).padding(.vertical, 4)
        .frame(width: width, height: height)
        .foregroundStyle(paper.primaryInk.color)
        .background(paper.instrumentPaper.color)
        .border(paper.primaryInk.color, width: 1 / scale)
        .position(x: center, y: -height / 2 - 4)
    }
}
