import SwiftUI
import SonoKeepCore

extension MobileSignalPathVerdict {
    var indicatorColor: Color {
        switch self {
        case .losslessDirect: MobileDesignTokens.losslessColor
        case .losslessProcessed, .dsdToPCM: MobileDesignTokens.processedColor
        case .resampled: MobileDesignTokens.convertedColor
        case .lossyWireless, .lossySource, .unconfirmed: .secondary
        }
    }

    fileprivate var glyph: String {
        switch self {
        case .losslessDirect: "checkmark.seal.fill"
        case .losslessProcessed: "slider.horizontal.3"
        case .dsdToPCM, .resampled: "arrow.triangle.2.circlepath"
        case .lossyWireless: "dot.radiowaves.left.and.right"
        case .lossySource: "waveform"
        case .unconfirmed: "questionmark.circle"
        }
    }
}

public struct SignalPathSheet: View {
    @ObservedObject public var controller: MobilePlaybackController
    @Environment(\.dismiss) private var dismiss
    @State private var showingLab = false

    public init(controller: MobilePlaybackController) {
        self.controller = controller
    }

    private var telemetry: MobilePlaybackTelemetry { controller.telemetry }

    public var body: some View {
        NavigationStack {
            MobileList {
                if controller.currentTrack != nil, telemetry.sampleRateHz > 0 {
                    verdictHeader
                    pipeline
                } else {
                    Label("Waiting for source information", systemImage: "waveform")
                }
                Section {
                    LabeledContent("Source", value: rate(Double(telemetry.sampleRateHz)))
                    LabeledContent("Engine", value: rate(telemetry.outputSampleRateHz))
                    LabeledContent("iOS Audio Session", value: rate(telemetry.audioSessionSampleRateHz))
                    Toggle("Match USB DAC Sample Rate", isOn: $controller.matchUSBDACSampleRate)
                } header: {
                    HStack(spacing: 6) {
                        Text("Hardware & Output")
                        MobileInfoPopoverButton(
                            title: String(localized: "USB-C DAC Sample Rate"),
                            message: String(localized: "With a USB-C DAC, SonoKeep asks iOS to match the source rate up to 192 kHz. The DAC and iOS determine the actual output rate shown above.")
                        )
                    }
                }
                Button { showingLab = true } label: {
                    Label("Open Audio Lab & EQ", systemImage: "slider.horizontal.3")
                }
            }
            .mobileGroupedListSurface()
            .navigationTitle("Signal Path")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .sheet(isPresented: $showingLab) {
                PerRouteEQSheet(controller: controller, openAudioLab: true)
                    .mobileSheetTheme()
            }
        }
    }

    private func rate(_ hz: Double) -> String {
        hz > 0 ? MobilePlaybackTelemetry.formatRate(hz) : String(localized: "Unavailable")
    }

    private var verdictHeader: some View {
        let verdict = telemetry.signalPathVerdict
        return VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(verdict.displayName).font(.title2.bold())
            } icon: {
                Image(systemName: verdict.glyph).foregroundStyle(verdict.indicatorColor)
            }
            Text(verdict.summaryExplanation).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private var pipeline: some View {
        let stages = telemetry.signalPathStages
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(stages) { stage in
                HStack(alignment: .top, spacing: 14) {
                    VStack(spacing: 0) {
                        Image(systemName: stage.symbolName)
                            .foregroundStyle(color(for: stage.tier))
                            .frame(width: 36, height: 36)
                            .background(color(for: stage.tier).opacity(0.12), in: Circle())
                        if stage.id != stages.last?.id {
                            Rectangle().fill(.quaternary).frame(width: 2)
                        }
                    }
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(stage.title).font(.headline)
                        Text(stage.detail).font(.subheadline.monospaced())
                        if let subtitle = stage.subtitle {
                            Text(subtitle).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.bottom, stage.id == stages.last?.id ? 0 : 22)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 10)
    }

    private func color(for tier: MobileSignalPathStage.QualityTier) -> Color {
        switch tier {
        case .lossless: MobileDesignTokens.losslessColor
        case .enhanced: MobileDesignTokens.processedColor
        case .converted: MobileDesignTokens.convertedColor
        case .lossy, .unknown: .secondary
        }
    }
}
