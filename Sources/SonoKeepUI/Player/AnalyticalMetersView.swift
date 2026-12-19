import SwiftUI
import SonoKeepCore
import SonoKeepAudio

/// Standalone 100% free analytical audio telemetry panel (48-band spectrum, stereo L/R RMS & peak hold in dBFS,
/// peak-hold reset, Reduce Motion numeric summary, and zero telemetry observer registration while hidden).
public struct AnalyticalMetersView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var p
    @Environment(\.skTextSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    public let visible: Bool
    public let compact: Bool
    public let capturedFrame: AudioTelemetryFrame?

    @State private var liveFrame = AudioTelemetryFrame.silent
    @State private var heldPeakLeftDb: Float = -60.0
    @State private var heldPeakRightDb: Float = -60.0

    public init(
        visible: Bool = true,
        compact: Bool = false,
        capturedFrame: AudioTelemetryFrame? = nil
    ) {
        self.visible = visible
        self.compact = compact
        self.capturedFrame = capturedFrame
    }

    private var frame: AudioTelemetryFrame { capturedFrame ?? liveFrame }
    private var shouldObserveLive: Bool {
        capturedFrame == nil
            && visible
            && phase == .active
            && state.playbackStatus == .playing
            && !state.signalPath.isDoPActive
    }
    private var secondary: Color { p.resolved?.meterSecondary.color ?? p.secondaryInk }
    private var effectivePeakLeft: Float { max(heldPeakLeftDb, frame.leftPeakHolddBFS) }
    private var effectivePeakRight: Float { max(heldPeakRightDb, frame.rightPeakHolddBFS) }

    public var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            HStack(spacing: 8) {
                Text("SPECTRUM · 48 BANDS")
                    .font(SKTokens.monoCaption(textSize, weight: .semibold))
                    .foregroundStyle(p.secondaryInk)
                Spacer(minLength: 4)
                if frame.isAvailable && !state.signalPath.isDoPActive && state.currentTrack != nil {
                    Button("Reset Peaks") {
                        heldPeakLeftDb = frame.leftRMSdBFS
                        heldPeakRightDb = frame.rightRMSdBFS
                    }
                    .buttonStyle(.plain)
                    .font(SKTokens.captionFont(textSize, weight: .medium))
                    .foregroundStyle(p.accentText)
                    .help("Reset stereo peak-hold markers")
                }
            }

            if state.signalPath.isDoPActive {
                Text("Meters unavailable for DoP DSD passthrough output")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(p.secondaryInk)
            } else if state.currentTrack == nil && capturedFrame == nil {
                Text("Play a track to inspect live 48-band spectrum and stereo dBFS levels.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(p.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !frame.isAvailable {
                Text(frame.unavailableReason ?? "Meters unavailable on current output route.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(p.secondaryInk)
            } else {
                if !reduceMotion {
                    Canvas { context, size in
                        let step = size.width / 48.0
                        for i in 0..<5 {
                            context.fill(
                                Path(CGRect(x: 0, y: size.height * CGFloat(i) / 5.0, width: size.width, height: 1)),
                                with: .color(p.hairline)
                            )
                        }
                        for (index, level) in frame.spectrum48.enumerated() {
                            let h = max(1, CGFloat(level) * size.height)
                            let rect = CGRect(
                                x: CGFloat(index) * step,
                                y: size.height - h,
                                width: max(1, step * 0.72),
                                height: h
                            )
                            context.fill(
                                Path(rect),
                                with: .linearGradient(
                                    Gradient(colors: [p.playerAccent, secondary]),
                                    startPoint: .zero,
                                    endPoint: CGPoint(x: size.width, y: 0)
                                )
                            )
                        }
                    }
                    .frame(minHeight: compact ? 54 : 84, maxHeight: compact ? 96 : 260)
                    .accessibilityLabel("48 band live audio spectrum")
                } else {
                    Text("Spectrum animation paused for Reduce Motion — numeric levels stay live below.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(p.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }

                channelMeterRow("L", rms: frame.leftRMSdBFS, peak: effectivePeakLeft, color: p.playerAccent)
                channelMeterRow("R", rms: frame.rightRMSdBFS, peak: effectivePeakRight, color: secondary)

                Text("RMS / Peak Hold (dBFS) · 0 VU = -18 dBFS")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(p.secondaryInk)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilitySummary)
        .task(id: shouldObserveLive) {
            if !shouldObserveLive {
                if state.playbackStatus != .playing {
                    liveFrame = .silent
                }
                return
            }
            let tap = state.playbackEngine.telemetryTap
            tap.registerObserver()
            defer { tap.unregisterObserver() }
            let intervalMs: UInt64 = reduceMotion ? 250 : 34
            while !Task.isCancelled {
                let next = await Task.detached(priority: .utility) { tap.pollFrame(isPlaying: true) }.value
                guard !Task.isCancelled else { return }
                liveFrame = next
                if next.leftPeakHolddBFS > heldPeakLeftDb { heldPeakLeftDb = next.leftPeakHolddBFS }
                if next.rightPeakHolddBFS > heldPeakRightDb { heldPeakRightDb = next.rightPeakHolddBFS }
                do { try await Task.sleep(for: .milliseconds(intervalMs)) } catch { return }
            }
        }
        .onChange(of: state.currentTrack?.id) { _, _ in
            heldPeakLeftDb = -60.0
            heldPeakRightDb = -60.0
        }
    }

    private var accessibilitySummary: String {
        if state.signalPath.isDoPActive {
            return "Analytical meters unavailable for DoP DSD output"
        }
        guard frame.isAvailable else {
            return "Analytical meters idle"
        }
        return String(
            format: "Analytical meters. Left RMS %.1f dBFS, peak %.1f dBFS. Right RMS %.1f dBFS, peak %.1f dBFS.",
            frame.leftRMSdBFS, effectivePeakLeft, frame.rightRMSdBFS, effectivePeakRight
        )
    }

    private func channelMeterRow(_ channel: String, rms: Float, peak: Float, color: Color) -> some View {
        HStack(spacing: 8) {
            Text(channel)
                .font(SKTokens.monoCaption(textSize, weight: .bold))
                .frame(width: 14, alignment: .leading)
            GeometryReader { g in
                let rmsNorm = CGFloat(AudioTelemetryFrame.vuNormalized(fromRMSdBFS: rms))
                let peakNorm = CGFloat(AudioTelemetryFrame.vuNormalized(fromRMSdBFS: peak))
                ZStack(alignment: .leading) {
                    Rectangle().fill(p.hairline)
                    Rectangle().fill(color).frame(width: max(0, g.size.width * rmsNorm))
                    Rectangle()
                        .fill(peak >= -0.5 ? p.criticalTextColor : p.ink)
                        .frame(width: 2)
                        .offset(x: max(0, (g.size.width - 2) * peakNorm))
                }
            }
            .frame(height: compact ? 9 : 12)
            Text(String(format: "%5.1f / %5.1f", rms, peak))
                .font(SKTokens.monoCaption(textSize))
                .monospacedDigit()
                .frame(width: 96, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(channel == "L" ? "Left" : "Right") channel RMS \(String(format: "%.1f", rms)) dBFS, peak \(String(format: "%.1f", peak)) dBFS")
    }
}
