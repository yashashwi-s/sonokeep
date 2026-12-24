import SwiftUI
import SonoKeepCore
import SonoKeepAudio

/// Display modes available inside the 100% free Analytical Meters panel.
public enum AnalyticalMeterPanelMode: String, CaseIterable, Hashable, Sendable {
    case meters
    case goniometer
    case spectrogram
    case loudness

    public var displayName: String {
        switch self {
        case .meters: return String(localized: "Meters")
        case .goniometer: return String(localized: "Goniometer")
        case .spectrogram: return String(localized: "Spectrogram")
        case .loudness: return String(localized: "Loudness")
        }
    }
}

/// Standalone 100% free analytical audio telemetry panel (48-band spectrum, stereo L/R RMS & peak hold in dBFS,
/// calibrated 45° M/S stereo goniometer + phase correlation, rolling waterfall spectrogram, peak-hold reset,
/// Reduce Motion numeric summary, and zero telemetry observer registration while hidden).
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
    @State private var mode: AnalyticalMeterPanelMode
    @State private var spectrogramHistory = SpectrogramHistoryBuffer()
    @State private var loudnessHistory = LoudnessHistoryBuffer()
    @State private var loudnessTarget: LoudnessTargetReference = .replayGain18
    @Environment(\.displayScale) private var scale
    private var face: StudioMeterFace { state.studioAppearance.meterFace }
    private var spectrogramPaletteBinding: Binding<LiveSpectrogramPalette> {
        Binding(
            get: { state.studioAppearance.spectrogramPalette },
            set: { next in
                state.editLook(previewLabel: next.displayName) { $0.spectrogramPalette = next }
            }
        )
    }

    public init(
        visible: Bool = true,
        compact: Bool = false,
        capturedFrame: AudioTelemetryFrame? = nil,
        initialMode: AnalyticalMeterPanelMode = .meters
    ) {
        self.visible = visible
        self.compact = compact
        self.capturedFrame = capturedFrame
        _mode = State(initialValue: initialMode)
    }

    private var frame: AudioTelemetryFrame { capturedFrame ?? liveFrame }
    private var shouldObserveLive: Bool {
        capturedFrame == nil
            && visible
            && phase == .active
            && state.playbackStatus == .playing
            && !state.signalPath.isDoPActive
            && !state.isBlindTestRunning
    }
    private var secondary: Color { p.resolved?.meterSecondary.color ?? p.secondaryInk }

    public var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            StudioSegmentedControl(
                options: AnalyticalMeterPanelMode.allCases.map { ($0, NSLocalizedString($0.displayName, comment: "Analytical meter panel mode")) },
                selection: $mode
            )
            .accessibilityLabel("Analytical instrument mode")

            HStack(spacing: 8) {
                if mode == .spectrogram {
                    Picker("Spectrogram Palette", selection: spectrogramPaletteBinding) {
                        ForEach(LiveSpectrogramPalette.allCases) { item in
                            let locked = item.isStudioPass && !state.hasStudioPassEntitlement
                            let localized = NSLocalizedString(item.displayName, comment: "Waterfall palette")
                            Text(verbatim: locked ? String(localized: "\(localized) · Studio Pass") : localized)
                                .tag(item)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 230, alignment: .leading)
                } else {
                    ListeningRoomPicker(title: "Reference Meter Face", key: \.meterFace)
                        .labelsHidden().frame(maxWidth: 230, alignment: .leading)
                }
                Spacer(minLength: 4)
                Button(MusicSurface.bench.musicTitle) {
                    state.openMusic(.bench,track: state.currentTrack)
                }.buttonStyle(.textLink)
                if mode == .meters && frame.isAvailable && !state.signalPath.isDoPActive && capturedFrame == nil {
                    Button("Reset Peaks") {
                        state.playbackEngine.telemetryTap.distributor.resetPeaks()
                        liveFrame = state.playbackEngine.telemetryTap.distributor.latestSnapshot
                    }
                    .buttonStyle(.plain)
                    .font(SKTokens.captionFont(textSize, weight: .medium))
                    .foregroundStyle(p.accentText).fixedSize()
                    .disabled(!shouldObserveLive)
                }
            }.controlSize(.small)

            if state.signalPath.isDoPActive {
                Text("Meters unavailable for DoP DSD passthrough output")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(p.secondaryInk)
            } else if state.isBlindTestRunning && capturedFrame == nil {
                Text("Meters are hidden during a blind test, so they can't give the answer away.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(p.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else if state.currentTrack == nil && capturedFrame == nil {
                Text("Play a track to inspect live 48-band spectrum, stereo goniometer, waterfall spectrogram, EBU R128 loudness, and dBFS levels.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(p.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !frame.isAvailable {
                Text(frame.unavailableReason ?? String(localized: "Meters unavailable on current output route."))
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(p.secondaryInk)
            } else {
                switch mode {
                case .meters:
                    if face == .standard && !reduceMotion {
                        Text("SPECTRUM · 48 BANDS").font(SKTokens.monoCaption(textSize, weight: .semibold))
                        Canvas { context, size in
                            let step = size.width / 48.0
                            for i in 0..<5 {
                                context.fill(
                                    Path(CGRect(x: 0, y: size.height * CGFloat(i) / 5.0, width: size.width, height: 1 / scale)),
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
                    }
                    ReferenceMeterFaces(frame: frame, face: face, compact: compact)
                    Text("0 VU = −18 dBFS RMS · sine with −15 dBFS peaks")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(p.ink)
                        .help("RMS is the average level, close to what you hear. Peak is the single highest point.")

                case .goniometer:
                    StereoGoniometerPanel(frame: frame, face: face, compact: compact)
                        .help("Shows how left and right relate. A tall line is mono, a wide cloud is wide stereo. If it lies flat, the sound can vanish in mono.")

                case .spectrogram:
                    WaterfallSpectrogramPanel(
                        history: spectrogramHistory,
                        palette: state.studioAppearance.spectrogramPalette,
                        hasStudioPass: state.hasStudioPassEntitlement || state.studioLocked,
                        compact: compact,
                        sampleRate: frame.sampleRate
                    )

                case .loudness:
                    BroadcastLoudnessPanel(
                        frame: frame,
                        history: loudnessHistory,
                        target: $loudnessTarget,
                        face: face,
                        onResetIntegrated: capturedFrame == nil ? {
                            state.playbackEngine.telemetryTap.resetLoudness()
                            loudnessHistory.reset()
                            liveFrame.momentaryLUFS = -70
                            liveFrame.shortTermLUFS = -70
                            liveFrame.integratedLUFS = -70
                            liveFrame.loudnessRangeLU = 0
                            liveFrame.truePeakLeftDBTP = -96
                            liveFrame.truePeakRightDBTP = -96
                        } : nil,
                        compact: compact
                    )
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Analytical meters")
        .modifier(TelemetrySubscription(
            active: shouldObserveLive,
            interval: reduceMotion ? 0.25 : 0,
            resetOnStop: state.playbackStatus == .stopped || state.signalPath.isDoPActive || state.isBlindTestRunning
        ) { next in
            liveFrame = next
            if next.isAvailable && state.playbackStatus == .playing {
                if !next.spectrum48.isEmpty {
                    spectrogramHistory.append(bands: next.spectrum48)
                }
                loudnessHistory.append(
                    LoudnessTelemetrySample(
                        momentaryLUFS: next.momentaryLUFS,
                        shortTermLUFS: next.shortTermLUFS,
                        truePeakDBTP: max(next.truePeakLeftDBTP, next.truePeakRightDBTP)
                    )
                )
            }
        })
        .onChange(of: capturedFrame, initial: true) { _, next in
            if let next, next.isAvailable {
                if !next.spectrum48.isEmpty {
                    spectrogramHistory.append(bands: next.spectrum48)
                }
                loudnessHistory.append(
                    LoudnessTelemetrySample(
                        momentaryLUFS: next.momentaryLUFS,
                        shortTermLUFS: next.shortTermLUFS,
                        truePeakDBTP: max(next.truePeakLeftDBTP, next.truePeakRightDBTP)
                    )
                )
            }
        }
        .onChange(of: state.currentTrack?.id) { _, _ in
            liveFrame = .silent
            spectrogramHistory.reset()
            loudnessHistory.reset()
        }
    }
}

/// One observer token per visible instrument, and only while music plays: a subscriber keeps the engine
/// measuring 30 times a second. Throttle only presentation, leaving sample processing, overload latching
/// and peak decay with the engine distributor.
struct TelemetrySubscription: ViewModifier {
    @EnvironmentObject private var state: AppState
    @State private var visible = false
    @State private var token: AudioTelemetryDistributor.ObserverToken?
    @State private var nextUpdate = 0.0
    let active: Bool
    let interval: Double
    var resetOnStop: Bool = true
    let receive: @MainActor (AudioMeterSnapshot) -> Void

    private var shouldObserve: Bool {
        active && visible && state.playbackStatus == .playing && !state.isBlindTestRunning
    }

    func body(content: Content) -> some View {
        content
            .background(ListeningWindowVisibility(visible: $visible))
            .onChange(of: shouldObserve, initial: true) { _, observing in
                if observing { start() } else { stop() }
            }
            .onChange(of: interval) { _, _ in
                stop()
                if shouldObserve { start() }
            }
            .onDisappear { stop() }
    }

    private func start() {
        guard token == nil else { return }
        nextUpdate = 0
        token = state.playbackEngine.telemetryTap.distributor.addObserver { frame in
            let now = ProcessInfo.processInfo.systemUptime
            guard now >= nextUpdate || !frame.isAvailable else { return }
            nextUpdate = (now - nextUpdate > interval ? now : nextUpdate) + interval
            receive(frame)
        }
    }

    private func stop() {
        guard let token else { return }
        state.playbackEngine.telemetryTap.distributor.removeObserver(token)
        self.token = nil
        if resetOnStop {
            receive(.silent)
        }
    }
}
