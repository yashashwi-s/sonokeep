import AppKit
import SwiftUI
import SonoKeepAudio
import SonoKeepCore

// MARK: - Dedicated Resizable Edition Compare Window Controller

@MainActor
public final class EditionCompareWindowController: NSObject, NSWindowDelegate {
    public static let shared = EditionCompareWindowController()

    private var window: NSWindow?
    private weak var boundAppState: AppState?

    public func present(appState: AppState) {
        boundAppState = appState
        // Guard headless XCTest environments where NSApp is not running an event loop.
        guard let app = NSApp, app.isRunning else { return }

        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let contentView = EditionCompareView()
            .environmentObject(appState)
            .skThemedPresentation(appState: appState)
        let hosting = NSHostingController(rootView: contentView)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = String(localized: "Master Diff — Edition Compare")
        win.minSize = NSSize(width: 720, height: 560)
        win.identifier = NSUserInterfaceItemIdentifier("audio.sonokeep.editionCompare")
        win.isReleasedWhenClosed = false
        win.contentViewController = hosting
        win.delegate = self
        win.center()
        win.makeKeyAndOrderFront(nil)
        self.window = win
    }

    public func close() {
        let state = boundAppState
        window?.close()
        window = nil
        boundAppState = nil
        state?.isEditionComparePresented = false
        state?.cancelEditionCompareAnalysis()
        state?.stopEditionCompareAudition()
    }

    public func windowWillClose(_ notification: Notification) {
        let state = boundAppState
        window = nil
        boundAppState = nil
        state?.isEditionComparePresented = false
        state?.cancelEditionCompareAnalysis()
        state?.stopEditionCompareAudition()
    }
}

// MARK: - Full Resizable "Master Diff" View

public struct EditionCompareView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let isSnapshotMode: Bool
    @State private var showUnlockSheet: Bool = false
    @State private var candidates: [EditionCandidate] = []
    @State private var windowWidth: CGFloat = 1080

    public init(isSnapshotMode: Bool = false) {
        self.isSnapshotMode = isSnapshotMode
    }

    private var state: WaveLEditionCompareState { appState.editionCompareState }
    private var treatment: StudioLinerTreatment { appState.studioAppearance.linerTreatment }
    private var meterFace: StudioMeterFace { appState.studioAppearance.meterFace }
    private var surface: WaveLInstrumentSurface {
        WaveLInstrumentSurface.resolved(isDark: colorScheme == .dark, treatment: treatment)
    }

    private var isPairBusy: Bool {
        state.isAnalyzing || state.isSwitching
    }

    private var canAuditionPair: Bool {
        !isPairBusy && state.trackA != nil && state.trackB != nil
    }

    public var body: some View {
        let px = 1.0 / max(1.0, displayScale)
        VStack(spacing: 0) {
            catalogueHeader(px: px)
            Rectangle().fill(surface.hairline).frame(height: px)

            if state.isAnalyzing {
                analyzingPlaceholder
            } else if let error = state.errorMessage {
                errorOrEmptyView(error)
            } else if let fpA = state.fingerprintA, let fpB = state.fingerprintB, let diff = state.diff {
                if isSnapshotMode {
                    panelsBody(fpA: fpA, fpB: fpB, diff: diff)
                } else {
                    ScrollView {
                        panelsBody(fpA: fpA, fpB: fpB, diff: diff)
                    }
                }
            } else {
                errorOrEmptyView(String(localized: "Select two editions of a recording to compare loudness, dynamics, and spectrum."))
            }

            Rectangle().fill(surface.hairline).frame(height: px)
            transportBar

            if appState.studioDraft != nil {
                StudioPassPreviewBar()
            }
        }
        .background(surface.paper)
        .foregroundStyle(surface.primaryInk)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if width > 0 { windowWidth = width }
        }
        .task(id: "\(state.trackA?.id.uuidString ?? "none")|\(appState.libraryDataRevision)") {
            guard let trackA = state.trackA else {
                candidates = []
                return
            }
            let found = await appState.editionCandidates(for: trackA)
            if !Task.isCancelled { candidates = found }
        }
        .task(id: appState.allTracks.isEmpty) { await appState.ensureAllTracksHydratedIfNeeded() }
        .quietFocusable()
        .onKeyPress(characters: CharacterSet(charactersIn: "aA")) { _ in
            guard canAuditionPair else { return .handled }
            Task { await appState.auditionEditionCompare(.a) }
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "bB")) { _ in
            guard canAuditionPair else { return .handled }
            Task { await appState.auditionEditionCompare(.b) }
            return .handled
        }
        .onKeyPress(.tab) {
            guard canAuditionPair else { return .handled }
            Task { await appState.auditionEditionCompare(state.activePosition.toggled) }
            return .handled
        }
        .onKeyPress(.space) {
            appState.togglePlayPause()
            return .handled
        }
        .sheet(isPresented: $showUnlockSheet) {
            StudioPassSheet(previewItems: (treatment == .standard ? [] : [treatment.displayName]) + (meterFace == .standard ? [] : [meterFace.displayName]))
        }
        .onDisappear {
            if !isSnapshotMode {
                appState.isEditionComparePresented = false
                appState.stopEditionCompareAudition()
            }
        }
    }

    // MARK: - DG / ECM Two-Line Catalogue Header

    private func catalogueHeader(px: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(headerTitle)
                        .font(.system(size: 20, weight: .semibold, design: .serif))
                        .foregroundStyle(surface.primaryInk)
                        .lineLimit(1)
                    if let artist = state.trackA?.artistDisplay, !artist.isEmpty {
                        Text(artist)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(surface.secondaryInk)
                            .lineLimit(1)
                    }
                }

                Spacer()

                // Cosmetics-only Studio Pass preview controls (reuse existing .linerTreatment & .meterFace)
                if isSnapshotMode {
                    snapshotHairlineChip(String(localized: "Paper: \(treatment.displayName)"), px: px)
                    snapshotHairlineChip(String(localized: "Face: \(meterFace.displayName)"), px: px)
                    snapshotHairlineChip(String(localized: "Swap A/B"), systemImage: "arrow.left.arrow.right", px: px)
                    snapshotHairlineChip(String(localized: "Edition B ▾"), px: px)
                } else {
                    Picker("Paper", selection: appState.listeningRoomBinding(\.linerTreatment)) {
                        ForEach(StudioLinerTreatment.allCases) { item in
                            Text(item.isStudioPass && !appState.isStudioPassUnlocked ? String(localized: "\(item.displayName) · Studio Pass") : item.displayName)
                                .tag(item)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 148)
                    .accessibilityLabel("Liner paper finish")

                    Picker("Ruler Face", selection: appState.listeningRoomBinding(\.meterFace)) {
                        ForEach(StudioMeterFace.allCases) { face in
                            Text(face.isStudioPass && !appState.isStudioPassUnlocked ? String(localized: "\(face.displayName) · Studio Pass") : face.displayName)
                                .tag(face)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 148)
                    .accessibilityLabel("Dynamics ruler face")

                    if let a = state.trackA, let b = state.trackB {
                        Button {
                            guard !isPairBusy else { return }
                            appState.startEditionCompareAnalysis(trackA: b, trackB: a)
                        } label: {
                            Label("Swap A/B", systemImage: "arrow.left.arrow.right")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isPairBusy)
                    }

                    if let a = state.trackA {
                        Menu("Edition B…") {
                            if !candidates.isEmpty {
                                Section("Detected Editions") {
                                    ForEach(candidates) { cand in
                                        Button("\(cand.track.displayTitle) · \(Self.technicalFormatString(cand.track)) (\(cand.confidence.displayName))") {
                                            guard !isPairBusy else { return }
                                            appState.startEditionCompareAnalysis(trackA: a, trackB: cand.track)
                                        }
                                    }
                                }
                            }
                            let others = appState.allTracks.prefix(41).filter { $0.id != a.id }.prefix(40)
                            if !others.isEmpty {
                                Section("Library Tracks") {
                                    ForEach(Array(others)) { track in
                                        Button("\(track.displayTitle) — \(track.artistDisplay) (\(Self.technicalFormatString(track)))") {
                                            guard !isPairBusy else { return }
                                            appState.startEditionCompareAnalysis(trackA: a, trackB: track)
                                        }
                                    }
                                }
                            }
                        }
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(isPairBusy)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                catalogueLineRow(
                    slot: "A",
                    color: surface.editionA,
                    text: Self.catalogueLine(track: state.trackA, physicalLabel: state.physicalLabelA)
                )
                catalogueLineRow(
                    slot: "B",
                    color: surface.editionB,
                    text: Self.catalogueLine(track: state.trackB, physicalLabel: state.physicalLabelB)
                )
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(surface.paper)
    }

    private func catalogueLineRow(slot: String, color: Color, text: String) -> some View {
        HStack(spacing: 8) {
            Text(slot)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(surface.paper)
                .frame(width: 18, height: 18)
                .background(color)
            Text(text)
                .font(.system(size: 11.5, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(surface.primaryInk)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private var headerTitle: String {
        guard let a = state.trackA else { return String(localized: "Edition Compare") }
        let baseTitle = EditionTitleNormalizer.strippedTitle(a.displayTitle)
        if !a.album.isEmpty {
            let baseAlbum = EditionTitleNormalizer.strippedTitle(a.album)
            return "\(baseTitle) — \(baseAlbum)"
        }
        return baseTitle
    }

    public static func catalogueLine(track: Track?, physicalLabel: String?) -> String {
        guard let track else { return String(localized: "Not selected") }
        var parts: [String] = []
        if let physicalLabel, !physicalLabel.isEmpty {
            parts.append(physicalLabel)
        } else {
            if let year = track.originalYear ?? track.year, year > 0 { parts.append(String(year)) }
            if let label = track.recordLabel, !label.isEmpty { parts.append(label) }
            if let cat = track.catalogNumber, !cat.isEmpty { parts.append(cat) }
            if let qual = EditionTitleNormalizer.editionQualifier(track.title) ?? EditionTitleNormalizer.editionQualifier(track.album) {
                parts.append(qual)
            }
        }
        parts.append(technicalFormatString(track))
        return parts.joined(separator: " · ")
    }

    private static func technicalFormatString(_ track: Track) -> String {
        if track.format.isDSD {
            return track.formatBadge
        }
        let khz = Double(track.sampleRate) / 1000.0
        let rateStr = khz.truncatingRemainder(dividingBy: 1) == 0
            ? "\(Int(khz))"
            : shownNumber("%.1f", khz)
        if track.isLosslessSource {
            return "\(track.format.displayName) \(track.bitDepth)/\(rateStr)"
        }
        return track.bitrateKbps > 0
            ? "\(track.format.displayName) \(track.bitrateKbps) kbps"
            : track.format.displayName
    }

    // MARK: - Deterministic Verdict Pills

    @ViewBuilder
    private func panelsBody(fpA: MasterFingerprint, fpB: MasterFingerprint, diff: EditionDiff) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !diff.verdicts.isEmpty {
                verdictStrip(diff.verdicts)
            }

            if dynamicTypeSize.isAccessibilitySize || (!isSnapshotMode && windowWidth < 820) {
                VStack(spacing: 12) {
                    LoudnessTimelinePanel(
                        fingerprintA: fpA,
                        fingerprintB: fpB,
                        alignment: state.effectiveAlignment,
                        diff: diff,
                        surface: surface
                    )
                    DynamicsRulerPanel(
                        fingerprintA: fpA,
                        fingerprintB: fpB,
                        diff: diff,
                        surface: surface,
                        meterFace: meterFace
                    )
                    ThirdOctaveDeltaPanel(diff: diff, surface: surface)
                    AmplitudeHistogramPanel(fingerprintA: fpA, fingerprintB: fpB, surface: surface)
                }
            } else {
                VStack(spacing: 12) {
                    HStack(alignment: .top, spacing: 12) {
                        LoudnessTimelinePanel(
                            fingerprintA: fpA,
                            fingerprintB: fpB,
                            alignment: state.effectiveAlignment,
                            diff: diff,
                            surface: surface
                        )
                        .frame(maxWidth: .infinity, alignment: .topLeading)

                        DynamicsRulerPanel(
                            fingerprintA: fpA,
                            fingerprintB: fpB,
                            diff: diff,
                            surface: surface,
                            meterFace: meterFace
                        )
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }

                    HStack(alignment: .top, spacing: 12) {
                        ThirdOctaveDeltaPanel(diff: diff, surface: surface)
                            .frame(maxWidth: .infinity, alignment: .topLeading)

                        AmplitudeHistogramPanel(fingerprintA: fpA, fingerprintB: fpB, surface: surface)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
            }

            AlignedSpectralComparePanel(
                fingerprintA: fpA,
                fingerprintB: fpB,
                waveformA: state.waveformA,
                waveformB: state.waveformB,
                alignment: state.effectiveAlignment,
                surface: surface,
                onScrubToTimeA: { secondsA in
                    guard canAuditionPair else { return }
                    Task { await appState.auditionEditionCompare(state.activePosition, atPositionASeconds: secondsA) }
                }
            )
        }
        .padding(16)
    }

    private func snapshotHairlineChip(_ title: String, systemImage: String? = nil, px: CGFloat) -> some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 9.5, weight: .semibold))
            }
            Text(title)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
        }
        .foregroundStyle(surface.primaryInk)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(surface.panelFill)
        .overlay(Rectangle().strokeBorder(surface.hairline, lineWidth: px))
    }

    @ViewBuilder
    private func verdictStrip(_ verdicts: [EditionVerdict]) -> some View {
        let px = 1.0 / max(1.0, displayScale)
        let row = HStack(spacing: 8) {
            ForEach(verdicts, id: \.self) { verdict in
                let isAlert = verdict.kind == .clipped || verdict.kind == .alignmentUncertain
                HStack(spacing: 5) {
                    Image(systemName: icon(for: verdict.kind))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isAlert ? surface.editionB : surface.accent)
                    Text(verdict.text)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(surface.primaryInk)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(surface.panelFill)
                .overlay(Rectangle().strokeBorder(isAlert ? surface.editionB.opacity(0.6) : surface.hairline, lineWidth: px))
            }
        }
        if isSnapshotMode {
            row
        } else {
            ScrollView(.horizontal, showsIndicators: false) { row }
        }
    }

    private func icon(for kind: EditionVerdictKind) -> String {
        switch kind {
        case .sameMasterDifferentEncoding: return "equal.circle"
        case .remaster: return "slider.horizontal.3"
        case .clipped: return "exclamationmark.triangle"
        case .speedOrSubBassShift: return "dial.medium"
        case .alignmentUncertain: return "waveform.badge.exclamationmark"
        }
    }

    // MARK: - Transport & Manual Alignment Nudge Bar

    private var transportBar: some View {
        HStack(spacing: 14) {
            EditionRockerControl(
                position: state.activePosition,
                isSwitching: state.isSwitching,
                surface: surface
            ) { pos in
                Task { await appState.auditionEditionCompare(pos) }
            }
            .disabled(state.trackA == nil || state.trackB == nil || state.isAnalyzing)

            VStack(alignment: .leading, spacing: 2) {
                Text(EditionCompareLayout.alignmentReadout(state.effectiveAlignment))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(state.alignment?.isReliable == false ? surface.editionB : surface.primaryInk)

                if let diff = state.diff {
                    Text("Loudness match: \(LevelMatch(gainForB: diff.loudnessMatchGainDbForB).label)  ·  Keys: A / B / Tab / Space")
                        .font(.system(size: 10, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(surface.secondaryInk)
                }
            }

            if let alignment = state.alignment, !alignment.isReliable {
                HStack(spacing: 4) {
                    Button("−10 ms") {
                        appState.nudgeEditionCompareAlignment(by: -0.010)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Nudge alignment minus 10 milliseconds")

                    Button("+10 ms") {
                        appState.nudgeEditionCompareAlignment(by: 0.010)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Nudge alignment plus 10 milliseconds")

                    if abs(state.manualNudgeSeconds) > 1e-5 {
                        Text(String(format: "%+.0f ms", state.manualNudgeSeconds * 1000.0))
                            .font(.system(size: 10, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(surface.accent)
                    }
                }
            }

            Spacer()

            Button {
                appState.openABXForEditionCompare()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "ear.and.waveform")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Blind-Test These Editions")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(surface.paper)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(surface.accent)
            }
            .buttonStyle(.plain)
            .disabled(state.trackA == nil || state.trackB == nil || state.isAnalyzing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(surface.paper)
    }

    private var analyzingPlaceholder: some View {
        VStack(spacing: 10) {
            Spacer()
            ProgressView()
                .controlSize(.regular)
            Text("Measuring loudness and spectrum and lining up both editions…")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(surface.secondaryInk)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorOrEmptyView(_ message: String) -> some View {
        VStack(spacing: 10) {
            Spacer()
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(surface.secondaryInk)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
