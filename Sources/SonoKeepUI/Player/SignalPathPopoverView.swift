import AppKit
import SwiftUI
import SonoKeepCore
import SonoKeepAudio

/// Understated 280pt native macOS technical inspector for the live audio signal path.
public struct SignalPathPopoverView: View {
    @EnvironmentObject private var appState: AppState
    public let embedded: Bool

    public init(embedded: Bool = false) {
        self.embedded = embedded
    }

    public var body: some View {
        let path = appState.signalPath

        VStack(alignment: .leading, spacing: 0) {
            headerSection(path: path)

            Divider()

            if appState.currentTrack == nil || path.nodes.isEmpty {
                idleView
            } else {
                flagsSummaryRow(path: path)

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(path.nodes.enumerated()), id: \.offset) { index, node in
                            signalNodeRow(
                                node: node,
                                isFirst: index == 0,
                                isLast: index == path.nodes.count - 1
                            )
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
                .frame(maxHeight: embedded ? 180 : 300)
            }

            if !embedded {
                Divider()

                HStack(spacing: 8) {
                    Text(appState.activeOutputDevice?.name ?? "System Default")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("DSP…") {
                        appState.destination = .eqAndDSP
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .frame(width: embedded ? nil : 280)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Audio Signal Path")
    }

    // MARK: - Subviews

    private func headerSection(path: SignalPathInfo) -> some View {
        let style = SignalQualityStyle.forBadge(appState.currentTrack == nil ? nil : path.badge)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle()
                    .fill(style.dotColor)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)

                Text("Signal Path")
                    .font(.subheadline.weight(.semibold))

                Spacer(minLength: 4)

                Text(style.label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            Text(style.subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Signal Path: \(style.label). \(style.subtitle)")
    }

    private func flagsSummaryRow(path: SignalPathInfo) -> some View {
        let modeText = path.isExclusiveMode ? "Exclusive" : "Shared"
        let streamText = path.isDoPActive ? "DoP" : "PCM"
        let rateText = path.isResampling ? "Resampled" : "1:1 Native"

        return HStack(spacing: 6) {
            Text("\(modeText) · \(streamText) · \(rateText)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func signalNodeRow(node: SignalPathNode, isFirst: Bool, isLast: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            // Minimal monochrome vertical chain rail
            VStack(spacing: 0) {
                Rectangle()
                    .fill(isFirst ? Color.clear : Color.primary.opacity(0.16))
                    .frame(width: 1, height: 6)

                Circle()
                    .fill(node.isLosslessStep ? Color.primary.opacity(0.65) : Color.secondary.opacity(0.45))
                    .frame(width: 5, height: 5)

                Rectangle()
                    .fill(isLast ? Color.clear : Color.primary.opacity(0.16))
                    .frame(width: 1)
                    .frame(minHeight: 20)
            }
            .frame(width: 8)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(displayStageLabel(node.stage))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)

                    Spacer(minLength: 4)

                    Text(nodeStatusTag(for: node))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                Text(node.title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)

                Text(node.detail)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, isLast ? 2 : 9)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(displayStageLabel(node.stage)): \(node.title), \(node.detail), \(nodeStatusTag(for: node))")
    }

    private var idleView: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("No Active Stream")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Text("Start playback to inspect Source, Decoder, ReplayGain, DSP, Sample Rate, and Output.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 16)
    }

    // MARK: - Stage Labels

    private func displayStageLabel(_ stage: String) -> String {
        switch stage.lowercased() {
        case "dsp": return "DSP"
        case "output": return "Output"
        default: return stage
        }
    }

    private func nodeStatusTag(for node: SignalPathNode) -> String {
        if node.isLosslessStep {
            return "Lossless"
        }
        let lowerStage = node.stage.lowercased()
        if lowerStage == "sample rate" {
            return "Resampled"
        }
        if lowerStage == "source" {
            return "Lossy"
        }
        return "Processed"
    }
}

// MARK: - Shared Technical Helpers (Internal to SonoKeepUI)

internal struct SignalQualityStyle {
    let label: String
    let subtitle: String
    /// Tiny 6pt indicator dot color only (strictly monochrome/semantic, never rainbow).
    let dotColor: Color

    static func forBadge(_ badge: SignalQualityBadge?, accent: Color = Color.accentColor) -> SignalQualityStyle {
        guard let badge else {
            return SignalQualityStyle(
                label: "Idle",
                subtitle: "No active audio stream.",
                dotColor: Color.secondary.opacity(0.45)
            )
        }
        switch badge {
        case .bitPerfect:
            return SignalQualityStyle(
                label: "✓ Bit-Perfect",
                subtitle: "Unaltered lossless stream matching output sample rate at unity gain.",
                dotColor: Color.primary
            )
        case .lossless:
            return SignalQualityStyle(
                label: "Lossless",
                subtitle: "Lossless stream decoded at native sample rate.",
                dotColor: accent
            )
        case .enhanced:
            return SignalQualityStyle(
                label: "Enhanced",
                subtitle: "DSP, ReplayGain, or software volume active.",
                dotColor: Color.primary.opacity(0.60)
            )
        case .resampled:
            return SignalQualityStyle(
                label: "Resampled",
                subtitle: "Sample rate converted to match output device.",
                dotColor: SKTokens.cautionColor
            )
        case .lossy:
            return SignalQualityStyle(
                label: "Lossy",
                subtitle: "Compressed source decoded to 32-bit float PCM.",
                dotColor: Color.secondary.opacity(0.55)
            )
        }
    }
}

internal enum PlayerIcons {
    static func symbol(for transport: AudioTransportType) -> String {
        switch transport {
        case .builtIn: return "laptopcomputer"
        case .usb: return "cable.connector"
        case .bluetooth: return "headphones"
        case .airPlay: return "airplayaudio"
        case .hdmiDisplayPort: return "tv"
        case .networkRenderer: return "dot.radiowaves.left.and.right"
        case .virtual: return "waveform.circle"
        case .other: return "hifispeaker"
        }
    }

    static func transportName(for transport: AudioTransportType) -> String {
        switch transport {
        case .builtIn: return "Built-in"
        case .usb: return "USB DAC"
        case .bluetooth: return "Bluetooth"
        case .airPlay: return "AirPlay 2"
        case .hdmiDisplayPort: return "HDMI / DisplayPort"
        case .networkRenderer: return "Network"
        case .virtual: return "Virtual"
        case .other: return "CoreAudio"
        }
    }

    static func symbol(for proto: NetworkRendererProtocol) -> String {
        switch proto {
        case .airPlay, .raop: return "airplayaudio"
        case .upnpDLNA, .openHome: return "hifispeaker.2"
        case .googleCast: return "tv.and.mediabox"
        }
    }

    static func formatSampleRate(_ hz: Double) -> String {
        guard hz > 0 else { return "" }
        let rounded = Int(hz.rounded())
        if rounded % 1000 == 0 {
            return "\(rounded / 1000) kHz"
        }
        return String(format: "%.1f kHz", hz / 1000.0)
    }

    /// Quiet compact inline format notation (e.g. `FLAC 96/24`, `ALAC 44.1/16`, `MP3 320`, `DSD64`).
    static func compactFormatSummary(for track: Track) -> String {
        if track.format.isDSD {
            let mult = max(64, track.sampleRate / 44_100)
            return "DSD\(mult)"
        }
        let name = track.format.displayName
        if track.isLossless, track.sampleRate > 0 {
            let sr = track.sampleRate % 1000 == 0
                ? "\(track.sampleRate / 1000)"
                : String(format: "%.1f", Double(track.sampleRate) / 1000.0)
            if track.bitDepth > 0 {
                return "\(name) \(sr)/\(track.bitDepth)"
            }
            return "\(name) \(sr)k"
        }
        if track.bitrateKbps > 0 {
            return "\(name) \(track.bitrateKbps)"
        }
        return name
    }
}
