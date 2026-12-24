import AppKit
import SwiftUI
import SonoKeepCore
import SonoKeepAudio

/// Understated 280pt native macOS technical inspector for the live audio signal path.
public struct SignalPathPopoverView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast
    public let embedded: Bool
    @State private var showLiveMeters: Bool = false

    public init(embedded: Bool = false) {
        self.embedded = embedded
    }

    private var hairline: some View {
        Rectangle()
            .fill(palette.hairline)
            .frame(height: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
    }

    public var body: some View {
        let path = appState.signalPath

        VStack(alignment: .leading, spacing: 0) {
            if appState.isABXBlindSessionActive {
                HStack(spacing: 8) {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.accentText)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Signal Path Hidden")
                            .font(SKTokens.bodyFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.ink)
                        Text("Source format, bitrate, and sample rate stay concealed while a Double-Blind ABX session is active.")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, embedded ? 0 : 12)
                .padding(.vertical, 12)
            } else {
                headerSection(path: path)

                hairline

                if appState.currentTrack == nil || path.nodes.isEmpty {
                    idleView
                } else {
                    flagsSummaryRow(path: path)

                    hairline

                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(path.nodes.enumerated()), id: \.offset) { index, node in
                                signalNodeRow(
                                    node: node,
                                    badge: path.badge,
                                    isFirst: index == 0,
                                    isLast: index == path.nodes.count - 1
                                )
                            }
                        }
                        .padding(.horizontal, embedded ? 0 : 12)
                        .padding(.vertical, 10)
                    }
                    .frame(maxHeight: embedded ? 180 : 300)
                }
            }

            if !embedded {
                hairline

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                showLiveMeters.toggle()
                            }
                        } label: {
                            Label(showLiveMeters ? "Hide Live Meters" : "Show Live Meters", systemImage: "waveform.path.ecg")
                                .font(SKTokens.captionFont(textSize, weight: .medium))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(palette.accentText)

                        Spacer(minLength: 4)

                        Button("Pin to Panel") {
                            dismiss()
                            if appState.theaterPresented {
                                appState.theaterPresented = false
                            }
                            if appState.destination == .theater {
                                appState.closeEmbeddedTheater()
                            }
                            if appState.isInNowPlaying {
                                appState.exitNowPlaying()
                            }
                            appState.openAnalyticalMeters()
                        }
                        .buttonStyle(.textLink)
                        .font(SKTokens.captionFont(textSize))
                    }

                    if showLiveMeters {
                        AnalyticalMetersView(visible: true, compact: true)
                            .padding(.top, 2)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                hairline

                HStack(spacing: 8) {
                    Text(appState.activeOutputDevice?.name ?? String(localized: "System Default"))
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("DSP…") {
                        dismiss()
                        appState.navigate(to: .eqAndDSP)
                    }
                    .buttonStyle(.textLink)
                    .font(SKTokens.captionFont(textSize))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .frame(width: embedded ? nil : 280)
        .background(embedded ? Color.clear : palette.background)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Audio Signal Path")
    }

    // MARK: - Subviews

    private func headerSection(path: SignalPathInfo) -> some View {
        let style = SignalQualityStyle.forBadge(appState.currentTrack == nil ? nil : path.badge, accent: palette.accent)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle()
                    .fill(style.dotColor)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)

                Text("SIGNAL PATH")
                    .font(SKTokens.monoCaption(textSize, weight: .semibold))
                    .foregroundStyle(palette.secondaryInk)
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    if let symbol = style.symbolName {
                        Image(systemName: symbol)
                            .font(.system(size: max(9, textSize.captionFontSize - 2), weight: .semibold))
                            .foregroundStyle(palette.ink)
                            .accessibilityHidden(true)
                    }
                    Text(style.label)
                        .font(SKTokens.captionFont(textSize, weight: .medium))
                        .foregroundStyle(palette.secondaryInk)
                }
            }

            Text(style.subtitle)
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, embedded ? 0 : 12)
        .padding(.vertical, embedded ? 6 : 10)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Signal Path: \(style.label). \(style.subtitle)")
    }

    private func flagsSummaryRow(path: SignalPathInfo) -> some View {
        let modeText = path.isExclusiveMode ? String(localized: "Exclusive") : String(localized: "Shared")
        let streamText = path.isDoPActive ? "DoP" : "PCM"
        let rateText = path.isResampling ? String(localized: "Resampled") : String(localized: "1:1 Native")

        return HStack(spacing: 6) {
            Text("\(modeText) · \(streamText) · \(rateText)")
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(palette.secondaryInk)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, embedded ? 0 : 12)
        .padding(.vertical, 6)
    }

    private func signalNodeRow(node: SignalPathNode, badge: SignalQualityBadge, isFirst: Bool, isLast: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            // Minimal monochrome vertical chain rail
            VStack(spacing: 0) {
                Rectangle()
                    .fill(isFirst ? Color.clear : palette.ink.opacity(0.18))
                    .frame(width: 1, height: 6)

                Circle()
                    .fill(node.isLosslessStep ? palette.ink.opacity(0.70) : palette.secondaryInk.opacity(0.50))
                    .frame(width: 5, height: 5)

                Rectangle()
                    .fill(isLast ? Color.clear : palette.ink.opacity(0.18))
                    .frame(width: 1)
                    .frame(minHeight: 20)
            }
            .frame(width: 8)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(displayStageLabel(node.stage))
                        .font(SKTokens.captionFont(textSize, weight: .medium))
                        .foregroundStyle(palette.secondaryInk)

                    Spacer(minLength: 4)

                    Text(nodeStatusTag(for: node, badge: badge))
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                        .multilineTextAlignment(.trailing)
                }

                Text(node.title)
                    .font(SKTokens.bodyFont(textSize, weight: .medium))
                    .foregroundStyle(palette.ink)

                Text(node.detail)
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, isLast ? 2 : 9)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(displayStageLabel(node.stage)): \(node.title), \(node.detail), \(nodeStatusTag(for: node, badge: badge))")
    }

    private var idleView: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("No Active Stream")
                .font(SKTokens.bodyFont(textSize, weight: .medium))
                .foregroundStyle(palette.secondaryInk)
            Text("Start playback to inspect Source, Decoder, ReplayGain, DSP, Sample Rate, and Output.")
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.tertiaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, embedded ? 0 : 12)
        .padding(.vertical, embedded ? 10 : 16)
    }

    // MARK: - Stage Labels

    private func displayStageLabel(_ stage: String) -> String {
        switch stage.lowercased() {
        case "dsp": return "DSP"
        case "source": return String(localized: "Source")
        case "decoder": return String(localized: "Decoder")
        case "volume": return String(localized: "Volume")
        case "sample rate": return String(localized: "Sample Rate")
        case "warning": return String(localized: "Warning")
        case "output": return String(localized: "Output")
        default: return stage
        }
    }

    private func nodeStatusTag(for node: SignalPathNode, badge: SignalQualityBadge) -> String {
        if node.isLosslessStep {
            return String(localized: "Lossless")
        }
        let lowerStage = node.stage.lowercased()
        if lowerStage == "sample rate" {
            return String(localized: "Resampled")
        }
        if lowerStage == "source" {
            return String(localized: "Lossy")
        }
        if lowerStage == "output", badge == .unconfirmed {
            return String(localized: "Not confirmed")
        }
        return String(localized: "Processed")
    }
}

// MARK: - Shared Technical Helpers (Internal to SonoKeepUI)

internal struct SignalQualityStyle {
    let label: String
    let subtitle: String
    let symbolName: String?
    /// Tiny 6pt indicator dot color only (strictly monochrome/semantic, never rainbow).
    let dotColor: Color

    static func forBadge(_ badge: SignalQualityBadge?, accent: Color = Color.accentColor) -> SignalQualityStyle {
        guard let badge else {
            return SignalQualityStyle(
                label: String(localized: "Idle"),
                subtitle: String(localized: "No active audio stream."),
                symbolName: nil,
                dotColor: Color.secondary.opacity(0.45)
            )
        }
        switch badge {
        case .bitPerfect:
            return SignalQualityStyle(
                label: String(localized: "Bit-Perfect"),
                subtitle: String(localized: "The file's audio reaches the output device unchanged."),
                symbolName: "checkmark",
                dotColor: Color.primary
            )
        case .lossless:
            return SignalQualityStyle(
                label: String(localized: "Lossless"),
                subtitle: String(localized: "Nothing was lost, but macOS may still mix in other sounds."),
                symbolName: nil,
                dotColor: accent
            )
        case .enhanced:
            return SignalQualityStyle(
                label: String(localized: "Processed"),
                subtitle: String(localized: "Something changes the sound on its way: an effect, the volume, a stereo mix or fewer bits. The list shows where."),
                symbolName: nil,
                dotColor: Color.primary.opacity(0.60)
            )
        case .resampled:
            return SignalQualityStyle(
                label: String(localized: "Resampled"),
                subtitle: String(localized: "Sample rate converted to match output device."),
                symbolName: nil,
                dotColor: SKTokens.cautionColor
            )
        case .lossy:
            return SignalQualityStyle(
                label: String(localized: "Lossy"),
                subtitle: String(localized: "Compressed music file, or compressed on the way to Bluetooth headphones."),
                symbolName: nil,
                dotColor: Color.secondary.opacity(0.55)
            )
        case .unconfirmed:
            return SignalQualityStyle(
                label: String(localized: "Not confirmed"),
                subtitle: String(localized: "SonoKeep changes nothing, but cannot see what AirPlay does on the way to the speaker."),
                symbolName: nil,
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
        case .builtIn: return String(localized: "Built-in")
        case .usb: return String(localized: "USB DAC")
        case .bluetooth: return "Bluetooth"
        case .airPlay: return "AirPlay 2"
        case .hdmiDisplayPort: return String(localized: "HDMI / DisplayPort")
        case .networkRenderer: return String(localized: "Network")
        case .virtual: return String(localized: "Virtual")
        case .other: return String(localized: "CoreAudio")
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
        let rounded = Int(clamped: hz.rounded())
        if rounded % 1000 == 0 {
            return "\(rounded / 1000) kHz"
        }
        return shownNumber("%.1f kHz", hz / 1000.0)
    }

    /// Quiet compact inline format notation (e.g. `FLAC 24/96`, `ALAC 16/44.1`, `MP3 320`, `DSD64`).
    static func compactFormatSummary(for track: Track) -> String {
        if track.format.isDSD {
            return DSDRate.name(track.sampleRate)
        }
        let name = track.format.displayName
        if track.isLossless, track.sampleRate > 0 {
            let sr = track.sampleRate % 1000 == 0
                ? "\(track.sampleRate / 1000)"
                : shownNumber("%.1f", Double(track.sampleRate) / 1000.0)
            if track.bitDepth > 0 {
                return "\(name) \(track.bitDepth)/\(sr)"
            }
            return "\(name) \(sr)k"
        }
        if track.bitrateKbps > 0 {
            return "\(name) \(track.bitrateKbps)"
        }
        return name
    }
}
