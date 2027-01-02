import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepAudio
import SonoKeepMetadata

/// Shared transaction-owned edit controller for Mac EQ console sliders, preamp, and 10-band graphic faders.
/// Suppresses continued physical drag events after cancellation until lift, guards engine writes under
/// protected/ABX playback, and binds deferred 200 ms persistence to the originating transaction identity.
@MainActor
final class EQConsoleEditSession: ObservableObject {
    enum SliderGestureState: Equatable {
        case idle
        case active(start: [EQBand], transaction: EQEditTransactionIdentity, previewVersion: UInt64?)
        case suppressed
    }

    enum ContinuousDragState: Equatable {
        case idle
        case active(transaction: EQEditTransactionIdentity)
        case suppressed
    }

    private(set) var sliderState: SliderGestureState = .idle
    private(set) var preampGraphicDragState: ContinuousDragState = .idle
    private var deferredPersistTask: Task<Void, Never>?
    private(set) var deferredTransaction: EQEditTransactionIdentity?
    private var deferredBaseline: (preampDb: Double, graphicGains: [Double])?
    private var deferredPreviewVersion: UInt64?
    private var lastSelfPromotedTransaction: EQEditTransactionIdentity?

    var hasActiveSlider: Bool {
        if case .active = sliderState { return true }
        if case .active = preampGraphicDragState { return true }
        return false
    }

    var hasPendingDeferredPersist: Bool {
        deferredTransaction != nil
    }

    func beginParametricSlider(bands: [EQBand], transaction: EQEditTransactionIdentity, isProtected: Bool) {
        guard !isProtected else {
            sliderState = .suppressed
            return
        }
        sliderState = .active(start: bands, transaction: transaction, previewVersion: nil)
    }

    /// Processes a continuous slider drag tick. Requires an active, matching transaction; cancelled or idle drags
    /// are strictly dropped and never fall through to an immediate commit.
    @discardableResult
    func updateParametricSlider(
        nextBands: [EQBand],
        transaction: EQEditTransactionIdentity,
        isProtected: Bool,
        engine: EqualizerDSP
    ) -> Bool {
        switch sliderState {
        case .idle, .suppressed:
            return false
        case .active(let start, let ownerTx, let previewVersion):
            guard !isProtected, ownerTx == transaction else {
                restoreParametricPreviewIfOwned(start: start, previewVersion: previewVersion, engine: engine)
                sliderState = .suppressed
                return false
            }
            engine.parametricBands = nextBands
            sliderState = .active(start: start, transaction: ownerTx, previewVersion: engine.parametricVersion)
            return true
        }
    }

    /// Completes a continuous slider gesture on mouse lift. Suppressed drags reset cleanly to `.idle` without committing.
    @discardableResult
    func endParametricSlider(
        finalBands: [EQBand],
        transaction: EQEditTransactionIdentity,
        isProtected: Bool,
        engine: EqualizerDSP,
        commit: ([EQBand]) -> Void
    ) -> Bool {
        let current = sliderState
        sliderState = .idle
        switch current {
        case .idle, .suppressed:
            return false
        case .active(let start, let ownerTx, let previewVersion):
            guard !isProtected, ownerTx == transaction else {
                restoreParametricPreviewIfOwned(start: start, previewVersion: previewVersion, engine: engine)
                return false
            }
            guard finalBands != start else { return false }
            commit(finalBands)
            return true
        }
    }

    /// Captures gesture ownership at preamp or graphic fader drag start, independent of debounce timers.
    func beginPreampOrGraphicDrag(transaction: EQEditTransactionIdentity, isProtected: Bool) {
        lastSelfPromotedTransaction = nil
        guard !isProtected else {
            preampGraphicDragState = .suppressed
            return
        }
        preampGraphicDragState = .active(transaction: transaction)
    }

    /// Processes a continuous preamp or graphic fader movement. Requires an active, matching drag transaction;
    /// cancelled drags remain suppressed until lift (even if a prior debounce on the original route already fired).
    /// When the debounce promotes a built-in preset to a custom preset on the same route, ownership seamlessly
    /// rebinds to the promoted transaction without freezing the ongoing drag.
    @discardableResult
    func applyPreampOrGraphicEdit(
        preampDb: Double,
        graphicGains: [Double],
        transaction: EQEditTransactionIdentity,
        isProtected: Bool,
        engine: EqualizerDSP,
        debounce: Duration = .milliseconds(200),
        currentTransaction: @escaping @MainActor () -> EQEditTransactionIdentity,
        currentProtected: @escaping @MainActor () -> Bool,
        commit: @escaping @MainActor (Double, [Double]) -> String?
    ) -> Bool {
        switch preampGraphicDragState {
        case .idle, .suppressed:
            return false
        case .active(let ownerTx):
            guard !isProtected, ownerTx == transaction else {
                cancelDeferredPersist(engine: engine)
                preampGraphicDragState = .suppressed
                return false
            }
            if let existingTx = deferredTransaction, existingTx != ownerTx {
                cancelDeferredPersist(engine: engine)
            }
            if deferredTransaction == nil {
                deferredBaseline = (engine.preampDb, engine.graphicGainsDb)
                deferredTransaction = ownerTx
            }
            engine.preampDb = preampDb
            engine.graphicGainsDb = graphicGains
            deferredPreviewVersion = engine.preampGraphicVersion

            deferredPersistTask?.cancel()
            deferredPersistTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: debounce) } catch { return }
                guard let self, !Task.isCancelled else { return }
                guard !currentProtected(),
                      self.preampGraphicDragState == .active(transaction: ownerTx),
                      self.deferredTransaction == ownerTx,
                      currentTransaction() == ownerTx else {
                    self.cancelDeferredPersist(engine: engine)
                    return
                }
                self.clearDeferredTracking()
                let committedPresetID = commit(preampDb, graphicGains)
                // Rebind ongoing drag ownership only when our own commit promoted a built-in preset
                // to the exact preset ID now reflected in the live transaction.
                let postCommitTx = currentTransaction()
                if postCommitTx != ownerTx,
                   let committedPresetID,
                   postCommitTx.presetID == committedPresetID,
                   !currentProtected(),
                   !postCommitTx.protected,
                   postCommitTx.trackID == ownerTx.trackID,
                   postCommitTx.deviceUID == ownerTx.deviceUID,
                   postCommitTx.sampleRate == ownerTx.sampleRate,
                   postCommitTx.active == ownerTx.active,
                   case .active(let currentOwner) = self.preampGraphicDragState,
                   currentOwner == ownerTx {
                    self.preampGraphicDragState = .active(transaction: postCommitTx)
                    self.lastSelfPromotedTransaction = postCommitTx
                }
            }
            return true
        }
    }

    /// Completes a preamp or graphic fader drag on lift. Suppressed drags reset cleanly to `.idle` with zero writes.
    @discardableResult
    func endPreampOrGraphicDrag(
        preampDb: Double,
        graphicGains: [Double],
        transaction: EQEditTransactionIdentity,
        isProtected: Bool,
        engine: EqualizerDSP,
        commit: (Double, [Double]) -> Void
    ) -> Bool {
        let current = preampGraphicDragState
        preampGraphicDragState = .idle
        lastSelfPromotedTransaction = nil
        switch current {
        case .idle, .suppressed:
            cancelDeferredPersist(engine: engine)
            return false
        case .active(let ownerTx):
            guard !isProtected, ownerTx == transaction else {
                cancelDeferredPersist(engine: engine)
                return false
            }
            guard let pendingTx = deferredTransaction else { return false }
            guard pendingTx == ownerTx else {
                cancelDeferredPersist(engine: engine)
                return false
            }
            clearDeferredTracking()
            commit(preampDb, graphicGains)
            return true
        }
    }

    /// Applies a discrete (non-drag) preamp or graphic action (keyboard arrow, double-click reset, VoiceOver).
    @discardableResult
    func applyDiscretePreampOrGraphicEdit(
        preampDb: Double,
        graphicGains: [Double],
        isProtected: Bool,
        engine: EqualizerDSP,
        commit: (Double, [Double]) -> Void
    ) -> Bool {
        guard !isProtected, preampGraphicDragState == .idle else { return false }
        clearDeferredTracking()
        engine.preampDb = preampDb
        engine.graphicGainsDb = graphicGains
        commit(preampDb, graphicGains)
        return true
    }

    func flushDeferredPersist(
        preampDb: Double,
        graphicGains: [Double],
        transaction: EQEditTransactionIdentity,
        isProtected: Bool,
        engine: EqualizerDSP,
        commit: (Double, [Double]) -> Void
    ) {
        guard case .active(let ownerTx) = preampGraphicDragState,
              let pendingTx = deferredTransaction else { return }
        guard !isProtected, ownerTx == transaction, pendingTx == transaction else {
            cancelDeferredPersist(engine: engine)
            return
        }
        clearDeferredTracking()
        commit(preampDb, graphicGains)
    }

    /// Handles track, route, device, sample-rate, preset, or protection ownership changes mid-edit.
    /// Preserves ongoing drag ownership when the change matches our own just-committed preset promotion,
    /// otherwise restores any preview still matching its recorded DSP revision and suppresses continued
    /// drags until lift.
    func handleOwnershipChange(
        newTransaction: EQEditTransactionIdentity,
        engine: EqualizerDSP,
        resync: () -> Void
    ) {
        if let promoted = lastSelfPromotedTransaction,
           promoted == newTransaction,
           case .active(let ownerTx) = preampGraphicDragState,
           ownerTx == promoted {
            lastSelfPromotedTransaction = nil
            if case .active(let start, _, let previewVersion) = sliderState {
                restoreParametricPreviewIfOwned(start: start, previewVersion: previewVersion, engine: engine)
                sliderState = .suppressed
            }
            return
        }
        lastSelfPromotedTransaction = nil
        if case .active(let start, _, let previewVersion) = sliderState {
            restoreParametricPreviewIfOwned(start: start, previewVersion: previewVersion, engine: engine)
            sliderState = .suppressed
        }
        if case .active = preampGraphicDragState {
            preampGraphicDragState = .suppressed
        }
        cancelDeferredPersist(engine: engine)
        resync()
    }

    func cancelAllOnDisappear(engine: EqualizerDSP) {
        if case .active(let start, _, let previewVersion) = sliderState {
            restoreParametricPreviewIfOwned(start: start, previewVersion: previewVersion, engine: engine)
        }
        sliderState = .idle
        preampGraphicDragState = .idle
        lastSelfPromotedTransaction = nil
        cancelDeferredPersist(engine: engine)
    }

    func clearForExplicitPresetChange() {
        sliderState = .idle
        preampGraphicDragState = .idle
        lastSelfPromotedTransaction = nil
        clearDeferredTracking()
    }

    private func cancelDeferredPersist(engine: EqualizerDSP) {
        deferredPersistTask?.cancel()
        deferredPersistTask = nil
        if let baseline = deferredBaseline,
           let expectedVersion = deferredPreviewVersion,
           engine.preampGraphicVersion == expectedVersion {
            engine.preampDb = baseline.preampDb
            engine.graphicGainsDb = baseline.graphicGains
        }
        deferredTransaction = nil
        deferredBaseline = nil
        deferredPreviewVersion = nil
    }

    private func clearDeferredTracking() {
        deferredPersistTask?.cancel()
        deferredPersistTask = nil
        deferredTransaction = nil
        deferredBaseline = nil
        deferredPreviewVersion = nil
    }

    private func restoreParametricPreviewIfOwned(start: [EQBand], previewVersion: UInt64?, engine: EqualizerDSP) {
        if let previewVersion, engine.parametricVersion == previewVersion {
            engine.parametricBands = start
        }
    }
}

/// Native macOS audio DSP console usable both as a full view and in a compact popover.
/// Persists all EQ preset selections, graphic/parametric edits, custom presets, and imported
/// AutoEQ headphone profiles across launches via `AppState`.
public struct EQAndDSPView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    public let isPopover: Bool
    public let onOpenFullStudio: (() -> Void)?

    @State private var graphicGains: [Double] = Array(repeating: 0.0, count: 10)
    @State private var preampDb: Double = 0.0
    @State private var parametricBands: [EQBand] = []
    @StateObject private var editSession = EQConsoleEditSession()
    @State private var selectedFilter: UUID?
    @State private var deckExpanded = false
    @Environment(\.undoManager) private var undoManager
    @State private var curveRevision: Int = 0
    @State private var popoverTab: PopoverDSPTab = .equalizer
    @State private var showSavePresetSheet: Bool = false
    @State private var isInlineSavingPreset: Bool = false
    @State private var newPresetName: String = ""
    @FocusState private var isInlinePresetFieldFocused: Bool
    @State private var showAutoEQCatalogSheet: Bool = false
    @State private var cachedDeviceAutoEQMatch: AutoEQCatalogEntry? = nil
    @State private var cachedCatalogHeadphoneProfile: HeadphoneProfile? = nil
    @State private var consoleWidth: CGFloat = 960

    // Local slider buffers for ReplayGain & Transitions (live engine push, persist on release)
    @State private var activeBufferedSliderID: String? = nil
    @State private var draftRGPreampDb: Double? = nil
    @State private var draftNonRGPreampDb: Double? = nil
    @State private var draftPauseFadeMs: Double? = nil
    @State private var draftCrossfadeSeconds: Double? = nil

    private enum PopoverDSPTab: String, CaseIterable, Identifiable {
        case equalizer = "Equalizer"
        case parametric = "Parametric & Phones"
        case dynamics = "Gain & Crossfeed"
        var id: String { rawValue }
    }

    private static let bandLabels: [String] = [
        "31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"
    ]

    private static let spokenBandLabels: [String] = [
        31, 62, 125, 250, 500
    ].map { String(localized: "\($0) Hertz") } + [1, 2, 4, 8, 16].map { String(localized: "\($0) kilohertz") }

    private var hairline: some View {
        Rectangle()
            .fill(palette.hairline)
            .frame(height: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
    }

    public init(isPopover: Bool = false, onOpenFullStudio: (() -> Void)? = nil) {
        self.isPopover = isPopover
        self.onOpenFullStudio = onOpenFullStudio
    }

    private var isProtectedOrBlind: Bool {
        appState.playbackEngine.protectedOutputDSPStatus.isBypassed || appState.isABXBlindSessionActive
    }

    private var sliderTransactionIdentity: EQEditTransactionIdentity {
        EQEditTransactionIdentity(
            trackID: appState.currentTrack?.id,
            route: appState.activeAutoEQRoute,
            deviceUID: appState.activeOutputDevice?.uid,
            sampleRate: appState.playbackEngine.equalizer.sampleRate,
            presetID: appState.activeEQPreset.id,
            presetRevision: 0,
            protected: isProtectedOrBlind,
            active: !isProtectedOrBlind && appState.playbackEngine.equalizer.isEnabled && appState.activeAutoEQRoute.effectiveEQEnabled
        )
    }

    public var body: some View {
        Group {
            if isPopover {
                popoverBody
            } else {
                fullConsoleBody
            }
        }
        .onAppear {
            syncLocalStateFromEngine()
        }
        .task(id: appState.activeOutputDevice?.name) {
            guard let name = appState.activeOutputDevice?.name, !name.isEmpty else {
                cachedDeviceAutoEQMatch = nil
                return
            }
            let match = await Task.detached(priority: .utility) {
                AutoEQCatalog.shared.bestMatch(forOutputDeviceName: name)
            }.value
            guard !Task.isCancelled else { return }
            cachedDeviceAutoEQMatch = match
        }
        .task(id: appState.effectiveHeadphoneProfileID(in: appState.preferences)) {
            guard let id = appState.effectiveHeadphoneProfileID(in: appState.preferences),
                  !id.isEmpty,
                  !appState.headphoneProfiles.contains(where: { $0.id == id }) else {
                cachedCatalogHeadphoneProfile = nil
                return
            }
            let resolved = await Task.detached(priority: .utility) {
                HeadphoneProfile.resolve(id: id)
            }.value
            guard !Task.isCancelled else { return }
            cachedCatalogHeadphoneProfile = resolved
        }
        .onDisappear {
            flushPendingEQPersist()
            flushBufferedDynamicsSliders()
            editSession.cancelAllOnDisappear(engine: appState.playbackEngine.equalizer)
            appState.stopEarMatchProbe()
        }
        .onChange(of: sliderTransactionIdentity) { _, newTx in
            editSession.handleOwnershipChange(newTransaction: newTx, engine: appState.playbackEngine.equalizer) {
                syncLocalStateFromEngine()
            }
        }
        .onChange(of: appState.activeEQPreset) { _, _ in
            if !editSession.hasPendingDeferredPersist && !editSession.hasActiveSlider {
                syncLocalStateFromEngine()
            }
        }
        .onChange(of: popoverTab) { _, _ in
            deckExpanded = false
        }
        .onChange(of: appState.eqConsoleTab) { _, newTab in
            deckExpanded = false
            flushPendingEQPersist()
            flushBufferedDynamicsSliders()
            syncLocalStateFromEngine()
            if newTab != .equalizer {
                appState.stopEarMatchProbe()
            }
        }
        .sheet(isPresented: $showSavePresetSheet) {
            savePresetSheet
                .skThemedPresentation(appState: appState)
        }
    }

    // MARK: - Popover Layout

    private var popoverBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Equalizer & Effects")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Spacer()
                Button("Effects Chain…") {
                    appState.openAudioUnitsChain()
                    onOpenFullStudio?()
                }
                .buttonStyle(.textLink)
                .font(SKTokens.captionFont(textSize))

                Button("Open Full Console…") {
                    appState.eqConsoleTab = .equalizer
                    if let onOpenFullStudio {
                        onOpenFullStudio()
                    } else {
                        appState.navigate(to: .eqAndDSP)
                    }
                }
                .buttonStyle(.textLink)
                .font(SKTokens.captionFont(textSize))
            }

            HStack {
                AutoEQStatusPillView()
                Spacer()
            }

            Picker("DSP Section", selection: $popoverTab) {
                ForEach(PopoverDSPTab.allCases) { tab in
                    Text(LocalizedStringKey(tab.rawValue)).tag(tab)
                }
            }
            .controlSize(.small)
            // Wider than the page, the words pushed everything else out of it at the left.
            .segmentsOrMenu()
            .frame(maxWidth: .infinity)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch popoverTab {
                    case .equalizer:
                        graphicEQSection(compact: true)
                    case .parametric:
                        equalizerToggleControl
                        parametricEQSection(compact: true)
                        hairline
                        headphoneProfileSection(compact: true)
                    case .dynamics:
                        replayGainSection
                        hairline
                        crossfeedAndTransitionsSection
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: 420)
        }
        .padding(12)
        .frame(width: 520)
        .background(palette.background)
    }

    // MARK: - Full Console Layout

    private var fullConsoleBody: some View {
        VStack(spacing: 0) {
            consoleHeader.heightOfItsOwn()

            hairline

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch appState.eqConsoleTab {
                    case .equalizer:
                        // The header bar answers the click; each heavy EQ band follows on its own frame.
                        LaterSection(turn: 1) {
                            parametricEQSection(compact: false)
                        }
                        LaterSection(turn: 2) {
                            VStack(alignment: .leading, spacing: 18) {
                                hairline
                                graphicEQSection(compact: false)
                            }
                        }
                        LaterSection(turn: 3) {
                            VStack(alignment: .leading, spacing: 18) {
                                hairline
                                EarMatchAndToneConsoleView()
                            }
                        }

                        LaterSection(turn: 6) { lowerSections }

                    case .dspLab:
                        Wave4DSPLabView()

                    case .audioUnits:
                        AudioUnitsChainView()

                    case .routing:
                        AutoEQRoutingView()

                    case .abxComparator:
                        ABXComparatorView()
                    }
                }
                .padding(18)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                // Only when the layout changes with it: every new value builds the whole console again.
                if width > 0, (width < 760) != (consoleWidth < 760) { consoleWidth = width }
            }
        }
        .background(palette.background)
    }

    // The parts of the console that are not private are measured one by one in ZZZPagePartsTests.
    var consoleHeader: some View {
        HStack(spacing: 12) {
            Text("Equalizer & Effects")
                .font(.headline)
                .foregroundStyle(palette.ink)
                .fixedSize()

            ViewThatFits(in: .horizontal) {
                Picker("Audio Console Section", selection: $appState.eqConsoleTab) {
                    ForEach(AppState.EQConsoleTab.allCases) { tab in
                        Text(tab.displayName).tag(tab)
                    }
                }
                .segmentedSwitch()
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

                Picker("Audio Console Section", selection: $appState.eqConsoleTab) {
                    ForEach(AppState.EQConsoleTab.allCases) { tab in
                        Text(tab.displayName).tag(tab)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }
            .measuredOnce()

            // Names of devices and presets can be long; the pill cuts them, the popover says them in full.
            AutoEQStatusPillView()

            Spacer(minLength: 0)

            if appState.isABXBlindSessionActive {
                HStack(spacing: 5) {
                    Image(systemName: "eye.slash")
                        .font(.caption2)
                        .foregroundStyle(palette.accent)
                        .accessibilityHidden(true)
                    Text("Blind ABX Active")
                        .font(SKTokens.captionFont(textSize, weight: .medium))
                        .foregroundStyle(palette.secondaryInk)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Signal path hidden while Double-Blind ABX session is active")
            } else {
                let badgeStyle = SignalQualityStyle.forBadge(appState.currentTrack == nil ? nil : appState.signalPath.badge, accent: palette.accent)
                HStack(spacing: 5) {
                    Circle()
                        .fill(badgeStyle.dotColor)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    ViewThatFits(in: .horizontal) {
                        Text(badgeStyle.label)
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .fixedSize()
                        Color.clear.frame(width: 0, height: 0)
                    }
                }
                .help(badgeStyle.label)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .measuredOnce()
    }

    var lowerSections: some View {
        VStack(alignment: .leading, spacing: 18) {
            hairline

            if consoleWidth < 760 {
                VStack(alignment: .leading, spacing: 16) {
                    headphoneProfileSection(compact: false)
                    LaterSection(turn: 1) {
                        VStack(alignment: .leading, spacing: 16) {
                            hairline
                            crossfeedAndTransitionsSection
                        }
                    }
                    LaterSection(turn: 2) {
                        VStack(alignment: .leading, spacing: 16) {
                            hairline
                            replayGainSection
                        }
                    }
                }
            } else {
                // A stack would ask both columns for their smallest and largest size, too, and each stack inside does the same again.
                EvenColumns(spacing: 48) {
                    VStack(alignment: .leading, spacing: 16) {
                        headphoneProfileSection(compact: false)
                        LaterSection(turn: 1) {
                            VStack(alignment: .leading, spacing: 16) {
                                hairline
                                crossfeedAndTransitionsSection
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    LaterSection(turn: 2) { replayGainSection }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .overlay {
                    Rectangle()
                        .fill(palette.hairline)
                        .frame(width: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
                }
            }
        }
    }

    // MARK: - 10-Band Graphic Equalizer + Log-Scale Response Plot

    // Not private, so that ZZZPagePartsTests can measure it.
    func graphicEQSection(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if compact {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        equalizerToggleControl
                        Spacer(minLength: 4)
                        equalizerPresetPickerControl
                        deleteCustomPresetButton
                    }
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        equalizerActionButtons
                    }
                }
            } else {
                RowOrStack(spacing: 20, lineSpacing: 8) {
                    HStack(spacing: 8) {
                        equalizerToggleControl.fixedSize()
                        equalizerPresetPickerControl
                        deleteCustomPresetButton
                    }
                    HStack(spacing: 8) { equalizerActionButtons.fixedSize() }
                }
                .measuredOnce()
            }

            if isPopover && isInlineSavingPreset {
                HStack(spacing: 6) {
                    TextField("Preset name", text: $newPresetName)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .focused($isInlinePresetFieldFocused)
                        .onSubmit {
                            guard !newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                            saveCustomPreset()
                            isInlineSavingPreset = false
                        }

                    Button("Save") {
                        saveCustomPreset()
                        isInlineSavingPreset = false
                    }
                    .prominentButton()
                    .controlSize(.small)
                    .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button("Cancel") {
                        isInlineSavingPreset = false
                    }
                    .controlSize(.small)
                }
                .onExitCommand {
                    isInlineSavingPreset = false
                }
            }

            HStack(spacing: 8) {
                Text("Preamp")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize()
                    .frame(minWidth: 48, alignment: .leading)
                    .help("Overall level before the EQ. Lower it when you boost bands, so loud parts do not distort.")

                Slider(
                    value: Binding(
                        get: { preampDb },
                        set: { newVal in
                            let snapped = (newVal * 2.0).rounded() / 2.0
                            if editSession.preampGraphicDragState == .idle {
                                applyDiscretePreampOrGraphic(preamp: snapped, gains: graphicGains)
                            } else {
                                applyLivePreampOrGraphic(preamp: snapped, gains: graphicGains)
                            }
                        }
                    ),
                    in: -12.0...12.0,
                    step: 0.5,
                    onEditingChanged: { editing in
                        if editing {
                            editSession.beginPreampOrGraphicDrag(
                                transaction: sliderTransactionIdentity,
                                isProtected: isProtectedOrBlind
                            )
                        } else {
                            let committed = editSession.endPreampOrGraphicDrag(
                                preampDb: preampDb,
                                graphicGains: graphicGains,
                                transaction: sliderTransactionIdentity,
                                isProtected: isProtectedOrBlind,
                                engine: appState.playbackEngine.equalizer
                            ) { committedPreamp, committedGains in
                                preampDb = committedPreamp
                                graphicGains = committedGains
                                persistLiveEQPresetNow()
                            }
                            if !committed {
                                syncLocalStateFromEngine()
                            }
                        }
                    }
                )
                .controlSize(.small)
                .disabled(isProtectedOrBlind)
                .accessibilityLabel("Equalizer preamp")
                .accessibilityValue("\(shownNumber("%+.1f", preampDb)) decibels")
                .accessibilityAdjustableAction { direction in
                    let delta: Double = (direction == .increment) ? 0.5 : -0.5
                    let next = max(-12.0, min(12.0, preampDb + delta))
                    applyDiscretePreampOrGraphic(preamp: next, gains: graphicGains)
                }
                .accessibilityAction(named: "Reset to 0 decibels") {
                    resetPreampToZero()
                }

                Button {
                    resetPreampToZero()
                } label: {
                    Text(shownNumber("%+.1f dB", preampDb))
                        .font(SKTokens.monoCaption(textSize))
                        .monospacedDigit()
                        .foregroundStyle(abs(preampDb) > 0.05 ? palette.accentText : palette.secondaryInk)
                        .frame(width: 54, alignment: .trailing)
                }
                .buttonStyle(.plain)
                .disabled(isProtectedOrBlind)
                .help("Click to reset preamp to 0.0 dB")
                .accessibilityLabel("Reset preamp to 0 decibels")
                .accessibilityValue("\(shownNumber("%+.1f", preampDb)) decibels")
            }

            // A stack asks each fader three times for its size, this once.
            EvenColumns(spacing: compact ? 4 : 8) {
                ForEach(0..<10, id: \.self) { index in
                    VerticalEQFader(
                        label: Self.bandLabels[index],
                        spokenLabel: Self.spokenBandLabels[index],
                        value: Binding(
                            get: { index < graphicGains.count ? graphicGains[index] : 0.0 },
                            set: { newGain in
                                guard index < graphicGains.count else { return }
                                var nextGains = graphicGains
                                nextGains[index] = newGain
                                applyLivePreampOrGraphic(preamp: preampDb, gains: nextGains)
                            }
                        ),
                        range: -12.0...12.0,
                        isActive: appState.activeAutoEQRoute.effectiveEQEnabled,
                        trackHeight: compact ? 96 : 128,
                        onDragStateChanged: { dragging in
                            if dragging {
                                editSession.beginPreampOrGraphicDrag(
                                    transaction: sliderTransactionIdentity,
                                    isProtected: isProtectedOrBlind
                                )
                            } else {
                                let committed = editSession.endPreampOrGraphicDrag(
                                    preampDb: preampDb,
                                    graphicGains: graphicGains,
                                    transaction: sliderTransactionIdentity,
                                    isProtected: isProtectedOrBlind,
                                    engine: appState.playbackEngine.equalizer
                                ) { committedPreamp, committedGains in
                                    preampDb = committedPreamp
                                    graphicGains = committedGains
                                    persistLiveEQPresetNow()
                                }
                                if !committed {
                                    syncLocalStateFromEngine()
                                }
                            }
                        },
                        onDiscreteValueChange: { newGain in
                            guard index < graphicGains.count else { return }
                            var nextGains = graphicGains
                            nextGains[index] = newGain
                            applyDiscretePreampOrGraphic(preamp: preampDb, gains: nextGains)
                        }
                    )
                }
            }
            .padding(.top, 2)
            .measuredOnce()
            .disabled(isProtectedOrBlind)
        }
    }

    private var equalizerToggleControl: some View {
        let protectedStatus = appState.playbackEngine.protectedOutputDSPStatus
        let isLocked = protectedStatus.isBypassed || appState.isABXBlindSessionActive || isEQOffByDeviceRule
        let helpText: String = {
            if isEQOffByDeviceRule { return presetRouteHelp }
            if appState.isABXBlindSessionActive {
                return String(localized: "Equalizer is locked during an active Double-Blind ABX session.")
            }
            if protectedStatus.isBypassed {
                return String(localized: "Equalizer is bypassed during \(protectedStatus.protectedShortReason ?? "Protected") output.")
            }
            return String(localized: "Toggle Equalizer")
        }()
        return Toggle("Equalizer", isOn: Binding(
            get: { appState.activeAutoEQRoute.effectiveEQEnabled },
            set: { enabled in
                appState.setEqualizerMasterEnabled(enabled)
            }
        ))
        .toggleStyle(SKSwitchToggleStyle())
        .controlSize(.small)
        .disabled(isLocked)
        .help(helpText)
        .font(SKTokens.bodyFont(textSize, weight: .semibold))
        .foregroundStyle(palette.ink)
    }

    /// A device rule that turns EQ off wins over the controls here, so they are disabled instead of snapping back.
    private var isEQOffByDeviceRule: Bool {
        if case .deviceDisabled = appState.activeAutoEQRoute.source { return true }
        return false
    }

    /// Says what a preset change will affect right now.
    private var presetRouteHelp: String {
        switch appState.activeAutoEQRoute.source {
        case .devicePreset(let deviceName, _, _):
            return String(localized: "Changes the EQ preset for \(deviceName), set under Routing")
        case .genre(let genreName, _, _):
            return String(localized: "Changes the EQ preset for \(genreName) tracks, set under Routing")
        case .deviceDisabled(let deviceName):
            return String(localized: "A rule turns EQ off for \(deviceName). Change it under Routing.")
        case .manual, .bypassed:
            return String(localized: "Choose an EQ preset")
        }
    }

    private var equalizerPresetPickerControl: some View {
        Picker("Preset", selection: Binding<String>(
            get: { appState.activeEQPreset.id },
            set: { presetID in
                guard !isProtectedOrBlind else { return }
                if let preset = appState.eqPresets.first(where: { $0.id == presetID }) {
                    applySelectedPreset(preset)
                }
            }
        )) {
            ForEach(appState.eqPresets) { preset in
                Text(preset.displayName).tag(preset.id)
            }
        }
        .labelsHidden()
        .controlSize(.small)
        .frame(minWidth: 115, maxWidth: 170)
        .disabled(isProtectedOrBlind || isEQOffByDeviceRule)
        .help(presetRouteHelp)
        .accessibilityLabel("Equalizer preset")
    }

    @ViewBuilder
    private var deleteCustomPresetButton: some View {
        if !appState.activeEQPreset.isBuiltIn {
            Button(role: .destructive) {
                deleteActiveCustomPreset()
            } label: {
                Image(systemName: "trash")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.criticalTextColor)
            }
            .buttonStyle(.borderless)
            .disabled(isProtectedOrBlind)
            .help("Delete custom preset \"\(appState.activeEQPreset.displayName)\"")
            .accessibilityLabel("Delete custom equalizer preset")
        }
    }

    @ViewBuilder
    private var equalizerActionButtons: some View {
        Button("Reset Flat") {
            resetEqualizerFlat()
        }
        .controlSize(.small)
        .disabled(isProtectedOrBlind || isEQOffByDeviceRule)
        .help(isEQOffByDeviceRule ? presetRouteHelp : String(localized: "Set every band back to 0 dB"))

        if !isPopover {
            Button("Import APO…") {
                appState.presentImportEqualizerAPOPanel()
            }
            .controlSize(.small)
            .disabled(isProtectedOrBlind || isEQOffByDeviceRule)
            .help("Import EqualizerAPO, Peace, AutoEQ, or Squiglink .txt profile")

            Button("Export APO…") {
                appState.presentExportEqualizerAPOPanel()
            }
            .controlSize(.small)
            .help("Export current EQ as EqualizerAPO .txt")
        }

        Button("Save Preset…") {
            newPresetName = ""
            if isPopover {
                isInlineSavingPreset = true
                isInlinePresetFieldFocused = true
            } else {
                showSavePresetSheet = true
            }
        }
        .controlSize(.small)
        .disabled(isProtectedOrBlind)
    }

    private func resetPreampToZero() {
        applyDiscretePreampOrGraphic(preamp: 0.0, gains: graphicGains)
    }

    // MARK: - Parametric EQ Bands

    // Not private, so that ZZZPagePartsTests can measure it.
    func parametricEQSection(compact: Bool) -> some View {
        let blocked = appState.playbackEngine.protectedOutputDSPStatus.isBypassed || appState.isABXBlindSessionActive
        return VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                MasteringEQDeck(selected: $selectedFilter, expanded: $deckExpanded,
                                bands: parametricBands, revision: curveRevision, commit: commitDeckEdit)
                    .containerRelativeFrame(.horizontal) { width, _ in max(width, 420) }
                    // Room for the line at the bottom, which the edge of the scroll view cut off.
                    .padding(.bottom, 1)
            }
            HStack {
                Text("Parametric EQ")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    addParametricBand()
                } label: {
                    Label("Add Band", systemImage: "plus")
                }
                .disabled(blocked || parametricBands.count >= EqualizerDSP.maxActiveBands - EqualizerDSP.graphicBandCount)
                .controlSize(.small)
            }

            if parametricBands.isEmpty {
                Text("No parametric filters configured.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 4) {
                    ForEach(Array(parametricBands.enumerated()), id: \.element.id) { index, band in
                        parametricBandRow(index: index, band: band, compact: compact)
                            .disabled(blocked)
                    }
                }
            }
        }
    }

    private func parametricBandRow(index: Int, band: EQBand, compact: Bool) -> some View {
        let usesGain = EQPlotGeometry.supportsGainAdjustment(band.filterType)

        return HStack(spacing: 6) {
            Button {
                selectedFilter = band.id
            } label: {
                Text(String(index + 1)).monospacedDigit().frame(minWidth: 16)
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .tint(selectedFilter == band.id ? palette.playerAccent : palette.ink)
            .accessibilityLabel("Select filter \(index + 1)")
            .accessibilityAddTraits(selectedFilter == band.id ? .isSelected : [])
            Toggle("Enable band \(index + 1)", isOn: Binding(
                get: { band.isEnabled },
                set: { enabled in
                    updateParametricBand(at: index, immediatePersist: true) { $0.isEnabled = enabled }
                }
            ))
            .accentCheckbox()
            .labelsHidden()
            .accessibilityLabel("Enable band \(index + 1)")

            Picker("Filter Type", selection: Binding(
                get: { band.filterType },
                set: { type in
                    updateParametricBand(at: index, immediatePersist: true) { $0.filterType = type }
                }
            )) {
                Text("Peaking").tag(EQFilterType.peaking)
                Text("Low Shelf").tag(EQFilterType.lowShelf)
                Text("High Shelf").tag(EQFilterType.highShelf)
                Text("Low Pass").tag(EQFilterType.lowPass)
                Text("High Pass").tag(EQFilterType.highPass)
                Text("Notch").tag(EQFilterType.notch)
                Text("Band Pass").tag(EQFilterType.bandPass)
                Text("All Pass").tag(EQFilterType.allPass)
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: compact ? 86 : 104)
            .accessibilityLabel("Filter Type")

            HStack(spacing: 3) {
                TextField(
                    "Hz",
                    value: Binding(
                        get: { band.frequencyHz },
                        set: { val in
                            updateParametricBand(at: index, immediatePersist: true) {
                                $0.frequencyHz = EQPlotGeometry.clampFrequency(val, sampleRate: appState.playbackEngine.equalizer.sampleRate)
                            }
                        }
                    ),
                    format: .number.precision(.fractionLength(0...1))
                )
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .font(.caption.monospacedDigit())
                .frame(width: compact ? 54 : 66)
                .accessibilityLabel("Band \(index + 1) frequency in Hertz")
                Text("Hz")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 3) {
                TextField(
                    "dB",
                    value: Binding(
                        get: { band.gainDb },
                        set: { val in
                            updateParametricBand(at: index, immediatePersist: true) {
                                $0.gainDb = max(-18.0, min(18.0, val))
                            }
                        }
                    ),
                    format: .number.precision(.fractionLength(1))
                )
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .font(.caption.monospacedDigit())
                .frame(width: compact ? 44 : 52)
                .disabled(!usesGain)
                .opacity(usesGain ? 1.0 : 0.45)
                .accessibilityLabel("Band \(index + 1) gain in decibels")
                Text("dB")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 3) {
                Text("Q")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help("How narrow the band is. A higher Q affects fewer notes.")
                TextField(
                    "Q",
                    value: Binding(
                        get: { band.q },
                        set: { val in
                            updateParametricBand(at: index, immediatePersist: true) {
                                $0.q = max(0.1, min(16.0, val))
                            }
                        }
                    ),
                    format: .number.precision(.fractionLength(2))
                )
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .font(.caption.monospacedDigit())
                .frame(width: compact ? 42 : 50)
                .accessibilityLabel("Band \(index + 1) Q factor")
            }

            if !compact {
                Slider(
                    value: Binding(
                        get: { band.gainDb },
                        set: { val in
                            let snapped = (val * 10).rounded() / 10
                            if editSession.sliderState == .idle {
                                updateParametricBand(at: index, immediatePersist: true) { $0.gainDb = snapped }
                            } else {
                                updateParametricSliderGain(at: index, gainDb: snapped)
                            }
                        }
                    ),
                    in: -18.0...18.0,
                    onEditingChanged: { editing in
                        if editing {
                            flushPendingEQPersist()
                            editSession.beginParametricSlider(
                                bands: parametricBands,
                                transaction: sliderTransactionIdentity,
                                isProtected: isProtectedOrBlind
                            )
                        } else {
                            let committed = editSession.endParametricSlider(
                                finalBands: parametricBands,
                                transaction: sliderTransactionIdentity,
                                isProtected: isProtectedOrBlind,
                                engine: appState.playbackEngine.equalizer
                            ) { bands in
                                commitDeckEdit(bands)
                            }
                            if !committed {
                                syncLocalStateFromEngine()
                            }
                        }
                    }
                )
                .controlSize(.small)
                .disabled(!usesGain || isProtectedOrBlind)
                .frame(minWidth: 70)
                .accessibilityLabel("Band \(index + 1) gain slider")
            }

            Spacer(minLength: 0)

            Button(role: .destructive) {
                removeParametricBand(at: index)
            } label: {
                Image(systemName: "minus.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Remove band")
            .accessibilityLabel("Remove parametric band \(index + 1)")
        }
        .padding(.vertical, 2)
    }

    // MARK: - Headphone Correction Profiles (AutoEQ)

    func headphoneProfileSection(compact: Bool) -> some View {
        let isLocked = isProtectedOrBlind
        let activeID = appState.effectiveHeadphoneProfileID(in: appState.preferences)
        let activeProfile: HeadphoneProfile? = activeID.flatMap { id in
            appState.headphoneProfiles.first(where: { $0.id == id })
                ?? (cachedCatalogHeadphoneProfile?.id == id ? cachedCatalogHeadphoneProfile : nil)
                ?? (!id.hasPrefix("autoeq:") ? HeadphoneProfile.resolve(id: id) : nil)
        }
        let deviceSuggestion: AutoEQCatalogEntry? = {
            guard let match = cachedDeviceAutoEQMatch, match.id != activeID else { return nil }
            return match
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Headphone Profile")
                    .font(.subheadline.weight(.semibold))
                    .help("Corrects the sound of a specific headphone model using published measurements.")
                if let deviceName = appState.headphoneOverrideDeviceName {
                    deviceOverrideNote(deviceName)
                }
                Spacer()
                Button("Browse AutoEQ…") {
                    showAutoEQCatalogSheet = true
                }
                .controlSize(.small)
                .disabled(isLocked)
                Button("Import .txt…") {
                    importAutoEQFile()
                }
                .controlSize(.small)
                .disabled(isLocked)
            }

            Picker("Headphone Profile", selection: Binding<String>(
                get: { activeID ?? "" },
                set: { selectedID in
                    guard !isLocked else { return }
                    let newID: String? = selectedID.isEmpty ? nil : selectedID
                    let profile = newID.flatMap { id in
                        appState.headphoneProfiles.first(where: { $0.id == id })
                            ?? HeadphoneProfile.resolve(id: id)
                    }
                    guard newID == nil || profile != nil else { return }
                    appState.selectHeadphoneProfile(profile)
                    curveRevision &+= 1
                }
            )) {
                Text("None").tag("")
                if let activeProfile,
                   !appState.headphoneProfiles.contains(where: { $0.id == activeProfile.id }) {
                    Text("\(activeProfile.name) (\(activeProfile.source))").tag(activeProfile.id)
                }
                ForEach(appState.headphoneProfiles) { profile in
                    Text(profile.name).tag(profile.id)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .disabled(isLocked)
            .accessibilityLabel("Headphone correction profile")

            if let suggestion = deviceSuggestion {
                HStack(spacing: 6) {
                    Image(systemName: "headphones")
                        .font(.caption2)
                        .foregroundStyle(palette.accent)
                    Text("Match \(suggestion.name)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button("Apply") {
                        guard !isLocked else { return }
                        appState.selectHeadphoneProfile(suggestion.toHeadphoneProfile())
                        curveRevision &+= 1
                    }
                    .controlSize(.mini)
                    .disabled(isLocked)
                }
            }

            if let profile = activeProfile {
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(localized: "\(profile.manufacturer) · \(profile.source) · Preamp \(shownNumber("%+.1f", profile.preampDb)) dB · \(countText(profile.bands.count, "filter"))"))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)

                    if !compact {
                        let summary = profile.bands.prefix(6).map { band in
                            shownNumber("%.0fHz %+.1fdB", band.frequencyHz, band.gainDb)
                        }.joined(separator: " · ")
                        Text(summary + (profile.bands.count > 6 ? " …" : ""))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .lineLimit(2)
                    }
                }
            }
        }
        .sheet(isPresented: $showAutoEQCatalogSheet) {
            AutoEQBrowserSheet(
                selectedProfileID: activeID,
                connectedDeviceName: appState.activeOutputDevice?.name
            ) { chosen in
                guard !isProtectedOrBlind else { return }
                appState.selectHeadphoneProfile(chosen)
                curveRevision &+= 1
            }
            .skThemedPresentation(appState: appState)
        }
    }

    /// Shown beside a title when the active output has its own setting, so a change here applies to it alone.
    private func deviceOverrideNote(_ deviceName: String) -> some View {
        Text("Only for \(deviceName)")
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .help("\(deviceName) has its own setting, so changes here affect only this device. To share one setting, choose Use Global for the device in Settings > Audio.")
    }

    // MARK: - ReplayGain

    var replayGainSection: some View {
        let isLocked = isProtectedOrBlind
        let isOff = (appState.preferences.replayGain.mode == .off)
        let rgPreamp = draftRGPreampDb ?? appState.preferences.replayGain.preampDb
        let nonRGPreamp = draftNonRGPreampDb ?? appState.preferences.replayGain.nonReplayGainPreampDb
        return VStack(alignment: .leading, spacing: 9) {
            Text("ReplayGain")
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)
                .help("Plays every track at a similar loudness, using values stored in the files. The files are not changed.")

            HStack {
                Text("Mode")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
                Picker("ReplayGain Mode", selection: Binding(
                    get: { appState.preferences.replayGain.mode },
                    set: { mode in
                        guard !isLocked else { return }
                        appState.preferences.replayGain.mode = mode
                        appState.playbackEngine.replayGainSettings = appState.preferences.replayGain
                        appState.savePreferences()
                    }
                )) {
                    Text("Off").tag(ReplayGainMode.off)
                    Text("Track").tag(ReplayGainMode.track)
                    Text("Album").tag(ReplayGainMode.album)
                    Text("Auto").tag(ReplayGainMode.auto)
                }
                .segmentsOrMenu()
                .controlSize(.small)
                .disabled(isLocked)
                .accessibilityLabel("ReplayGain Mode")
                .measuredOnce()
            }
            .measuredOnce()

            labeledSliderRow(
                title: String(localized: "RG Preamp"),
                value: Binding(
                    get: { rgPreamp },
                    set: { val in
                        guard !isLocked else { return }
                        let snapped = (val * 2.0).rounded() / 2.0
                        draftRGPreampDb = snapped
                        applyLiveReplayGainDraft()
                        if activeBufferedSliderID != "rgPreamp" {
                            commitReplayGainDraft()
                        }
                    }
                ),
                range: -12.0...12.0,
                step: 0.5,
                formatted: shownNumber("%+.1f dB", rgPreamp),
                onEditingChanged: { editing in
                    if editing {
                        activeBufferedSliderID = "rgPreamp"
                    } else if activeBufferedSliderID == "rgPreamp" {
                        activeBufferedSliderID = nil
                        commitReplayGainDraft()
                    }
                }
            )
            .disabled(isOff || isLocked)
            .opacity((isOff || isLocked) ? 0.55 : 1.0)
            .help("Extra level for tracks that have a ReplayGain value")

            labeledSliderRow(
                title: String(localized: "Non-RG Preamp"),
                value: Binding(
                    get: { nonRGPreamp },
                    set: { val in
                        guard !isLocked else { return }
                        let snapped = (val * 2.0).rounded() / 2.0
                        draftNonRGPreampDb = snapped
                        applyLiveReplayGainDraft()
                        if activeBufferedSliderID != "nonRGPreamp" {
                            commitReplayGainDraft()
                        }
                    }
                ),
                range: -12.0...12.0,
                step: 0.5,
                formatted: shownNumber("%+.1f dB", nonRGPreamp),
                onEditingChanged: { editing in
                    if editing {
                        activeBufferedSliderID = "nonRGPreamp"
                    } else if activeBufferedSliderID == "nonRGPreamp" {
                        activeBufferedSliderID = nil
                        commitReplayGainDraft()
                    }
                }
            )
            .disabled(isOff || isLocked)
            .opacity((isOff || isLocked) ? 0.55 : 1.0)
            .help("Level for tracks without a ReplayGain value, so they are not louder than the rest")

            // Also drives the final peak limiter, so it stays available when ReplayGain is off.
            Toggle("Prevent Clipping", isOn: Binding(
                get: { appState.preferences.replayGain.preventClipping },
                set: { prevent in
                    guard !isLocked else { return }
                    appState.preferences.replayGain.preventClipping = prevent
                    appState.playbackEngine.replayGainSettings = appState.preferences.replayGain
                    appState.savePreferences()
                }
            ))
            .toggleStyle(SKSwitchToggleStyle())
            .controlSize(.small)
            .font(SKTokens.captionFont(textSize))
            .foregroundStyle(palette.ink)
            .disabled(isLocked)
            .opacity(isLocked ? 0.55 : 1.0)
            .help("Holds back peaks that would distort, from ReplayGain, EQ or other effects")

            if let track = appState.currentTrack {
                let trackGain = track.replayGainTrackDb.map { shownNumber("%+.2f dB", $0) } ?? String(localized: "Not set")
                let albumGain = track.replayGainAlbumDb.map { shownNumber("%+.2f dB", $0) } ?? String(localized: "Not set")
                Text("Current track · Track \(trackGain) · Album \(albumGain)")
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.tertiaryInk)
            }
        }
    }

    // MARK: - Crossfeed & Playback Transitions

    var crossfeedAndTransitionsSection: some View {
        let isLocked = isProtectedOrBlind
        let activeCrossfeed = appState.effectiveCrossfeedPreset
        let pauseFadeMs = draftPauseFadeMs ?? appState.preferences.pauseFadeMilliseconds
        let crossfadeSec = draftCrossfadeSeconds ?? appState.preferences.crossfadeSeconds
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text("Crossfeed & Transitions")
                    .font(.subheadline.weight(.semibold))
                if let deviceName = appState.crossfeedOverrideDeviceName {
                    deviceOverrideNote(deviceName)
                }
                Spacer(minLength: 0)
            }

            HStack {
                Text("BS2B Crossfeed")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("For headphones. Lets each ear hear a little of the other channel, as it would with speakers.")
                Spacer()
                Picker("Crossfeed Preset", selection: Binding(
                    get: { activeCrossfeed },
                    set: { preset in
                        guard !isLocked else { return }
                        appState.selectCrossfeedPreset(preset)
                    }
                )) {
                    Text("Off").tag(CrossfeedPreset.off)
                    Text("Default").tag(CrossfeedPreset.default)
                    Text("Chu Moy").tag(CrossfeedPreset.cmoy)
                    Text("Jan Meier").tag(CrossfeedPreset.jmeier)
                }
                .segmentsOrMenu()
                .controlSize(.small)
                .disabled(isLocked)
                .accessibilityLabel("Crossfeed Preset")
                .measuredOnce()
            }
            .measuredOnce()

            CrossfeedCurveView(
                cutoffHz: activeCrossfeed.cutoffHz,
                feedLevelDb: activeCrossfeed.feedLevelDb,
                isEnabled: activeCrossfeed != .off,
                sampleRate: appState.playbackEngine.crossfeed.sampleRate
            )
            .padding(.top, 2)

            labeledSliderRow(
                title: String(localized: "Pause Fade"),
                value: Binding(
                    get: { pauseFadeMs },
                    set: { ms in
                        guard !isLocked else { return }
                        let snapped = (ms / 5.0).rounded() * 5.0
                        draftPauseFadeMs = snapped
                        appState.playbackEngine.pauseFadeMilliseconds = snapped
                        if activeBufferedSliderID != "pauseFade" {
                            commitTransitionsDraft()
                        }
                    }
                ),
                range: 0.0...250.0,
                step: 5.0,
                formatted: String(format: "%.0f ms", pauseFadeMs),
                onEditingChanged: { editing in
                    if editing {
                        activeBufferedSliderID = "pauseFade"
                    } else if activeBufferedSliderID == "pauseFade" {
                        activeBufferedSliderID = nil
                        commitTransitionsDraft()
                    }
                }
            )
            .disabled(isLocked)

            labeledSliderRow(
                title: String(localized: "Crossfade"),
                value: Binding(
                    get: { crossfadeSec },
                    set: { sec in
                        guard !isLocked else { return }
                        let snapped = (sec * 2.0).rounded() / 2.0
                        draftCrossfadeSeconds = snapped
                        appState.playbackEngine.crossfadeSeconds = snapped
                        if activeBufferedSliderID != "crossfade" {
                            commitTransitionsDraft()
                        }
                    }
                ),
                range: 0.0...12.0,
                step: 0.5,
                formatted: crossfadeSec <= 0.05
                    ? String(localized: "Off")
                    : shownNumber("%.1f s", crossfadeSec),
                onEditingChanged: { editing in
                    if editing {
                        activeBufferedSliderID = "crossfade"
                    } else if activeBufferedSliderID == "crossfade" {
                        activeBufferedSliderID = nil
                        commitTransitionsDraft()
                    }
                }
            )
            .disabled(isLocked)

            Toggle("Keep albums gapless", isOn: Binding(
                get: { appState.preferences.playbackGestures.skipCrossfadeOnConsecutiveAlbumTracks },
                set: {
                    guard !isLocked else { return }
                    appState.setSkipCrossfadeOnConsecutiveAlbumTracks($0)
                }
            ))
            .font(.caption)
            .toggleStyle(SKSwitchToggleStyle())
            .controlSize(.small)
            .disabled(isLocked)

            if let bypassReason = appState.crossfadeBypassExplanation {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "lock.shield")
                        .font(.caption)
                        .foregroundStyle(palette.accentText)
                        .padding(.top, 1)
                    Text(bypassReason)
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(8)
                .background(palette.accentSoftFill.opacity(0.55), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
    }

    // MARK: - Save Custom Preset Sheet

    private var savePresetSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save Custom EQ Preset")
                .font(.headline)
                .foregroundStyle(palette.ink)

            TextField("Preset Name", text: $newPresetName)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    guard !newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    saveCustomPreset()
                    showSavePresetSheet = false
                }

            HStack {
                Spacer()
                Button("Cancel") {
                    showSavePresetSheet = false
                }
                .keyboardShortcut(.cancelAction)

                Button("Save") {
                    saveCustomPreset()
                    showSavePresetSheet = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 300)
        .background(palette.background)
    }

    // MARK: - Shared Row Helper

    private func labeledSliderRow(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        formatted: String,
        onEditingChanged: ((Bool) -> Void)? = nil
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .frame(width: 88, alignment: .leading)

            Slider(
                value: value,
                in: range,
                step: step,
                onEditingChanged: { editing in
                    onEditingChanged?(editing)
                }
            )
            .controlSize(.small)
            .accessibilityLabel(title)
            .accessibilityValue(formatted)
            .accessibilityAdjustableAction { direction in
                let delta = (direction == .increment) ? step : -step
                value.wrappedValue = max(range.lowerBound, min(range.upperBound, value.wrappedValue + delta))
            }

            Text(formatted)
                .font(SKTokens.monoCaption(textSize))
                .monospacedDigit()
                .foregroundStyle(palette.secondaryInk)
                .frame(width: 54, alignment: .trailing)
        }
    }

    private func applyLiveReplayGainDraft() {
        var live = appState.preferences.replayGain
        if let v = draftRGPreampDb { live.preampDb = v }
        if let v = draftNonRGPreampDb { live.nonReplayGainPreampDb = v }
        appState.playbackEngine.replayGainSettings = live
    }

    private func commitReplayGainDraft() {
        guard draftRGPreampDb != nil || draftNonRGPreampDb != nil else { return }
        if let v = draftRGPreampDb { appState.preferences.replayGain.preampDb = v }
        if let v = draftNonRGPreampDb { appState.preferences.replayGain.nonReplayGainPreampDb = v }
        draftRGPreampDb = nil
        draftNonRGPreampDb = nil
        appState.playbackEngine.replayGainSettings = appState.preferences.replayGain
        appState.scheduleSavePreferences()
    }

    private func commitTransitionsDraft() {
        guard draftPauseFadeMs != nil || draftCrossfadeSeconds != nil else { return }
        if let v = draftPauseFadeMs {
            appState.preferences.pauseFadeMilliseconds = v
            appState.playbackEngine.pauseFadeMilliseconds = v
        }
        if let v = draftCrossfadeSeconds {
            appState.preferences.crossfadeSeconds = v
            appState.playbackEngine.crossfadeSeconds = v
        }
        draftPauseFadeMs = nil
        draftCrossfadeSeconds = nil
        appState.scheduleSavePreferences()
    }

    private func flushBufferedDynamicsSliders() {
        activeBufferedSliderID = nil
        commitReplayGainDraft()
        commitTransitionsDraft()
    }

    // MARK: - Engine Sync & Full Persistence

    private func syncLocalStateFromEngine(forceCurveRefresh: Bool = false) {
        let eq = appState.playbackEngine.equalizer
        let gains = eq.graphicGainsDb
        let normalizedGains = gains.count == 10 ? gains : Array(repeating: 0.0, count: 10)
        var changed = false
        if graphicGains != normalizedGains {
            graphicGains = normalizedGains
            changed = true
        }
        if preampDb != eq.preampDb {
            preampDb = eq.preampDb
            changed = true
        }
        if parametricBands != eq.parametricBands {
            parametricBands = eq.parametricBands
            changed = true
        }
        if changed || forceCurveRefresh {
            curveRevision &+= 1
        }
    }

    private func applySelectedPreset(_ preset: EQPreset) {
        editSession.clearForExplicitPresetChange()
        appState.saveEQPreset(preset)
        syncLocalStateFromEngine()
    }

    private func resetEqualizerFlat() {
        editSession.clearForExplicitPresetChange()
        let flat = EQPreset.builtIn(id: "flat") ?? EQPreset(
            id: "flat",
            name: "Flat",
            preampDb: 0.0,
            graphicGainsDb: Array(repeating: 0.0, count: 10),
            parametricBands: [],
            isBuiltIn: true
        )
        appState.saveEQPreset(flat)
        syncLocalStateFromEngine()
    }

    private func applyDiscretePreampOrGraphic(preamp: Double, gains: [Double]) {
        let applied = editSession.applyDiscretePreampOrGraphicEdit(
            preampDb: preamp,
            graphicGains: gains,
            isProtected: isProtectedOrBlind,
            engine: appState.playbackEngine.equalizer
        ) { committedPreamp, committedGains in
            preampDb = committedPreamp
            graphicGains = committedGains
            persistLiveEQPresetNow()
        }
        if applied {
            curveRevision &+= 1
        }
    }

    private func applyLivePreampOrGraphic(preamp: Double, gains: [Double]) {
        let applied = editSession.applyPreampOrGraphicEdit(
            preampDb: preamp,
            graphicGains: gains,
            transaction: sliderTransactionIdentity,
            isProtected: isProtectedOrBlind,
            engine: appState.playbackEngine.equalizer,
            currentTransaction: { sliderTransactionIdentity },
            currentProtected: { isProtectedOrBlind },
            commit: { committedPreamp, committedGains in
                preampDb = committedPreamp
                graphicGains = committedGains
                return persistLiveEQPresetNow()?.id
            }
        )
        if applied {
            preampDb = preamp
            graphicGains = gains
            curveRevision &+= 1
        }
    }

    private func flushPendingEQPersist() {
        editSession.flushDeferredPersist(
            preampDb: preampDb,
            graphicGains: graphicGains,
            transaction: sliderTransactionIdentity,
            isProtected: isProtectedOrBlind,
            engine: appState.playbackEngine.equalizer
        ) { committedPreamp, committedGains in
            preampDb = committedPreamp
            graphicGains = committedGains
            persistLiveEQPresetNow()
        }
    }

    @discardableResult
    private func persistLiveEQPresetNow(actionName: String = String(localized: "Edit Equalizer"), registerUndo: Bool = true) -> EQPreset? {
        appState.commitRoutedEQEdit(
            preampDb: preampDb,
            graphicGainsDb: graphicGains,
            parametricBands: parametricBands,
            undoManager: registerUndo ? (undoManager ?? appState.undoManager) : nil,
            actionName: actionName
        )
    }

    private func saveCustomPreset() {
        let trimmed = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        editSession.clearForExplicitPresetChange()
        let preset = EQPreset(
            id: "user-\(UUID().uuidString.lowercased())",
            name: trimmed,
            preampDb: preampDb,
            graphicGainsDb: graphicGains,
            parametricBands: parametricBands,
            isBuiltIn: false
        )
        appState.saveEQPreset(preset)
        syncLocalStateFromEngine()
        appState.showToast(String(localized: "Saved EQ Preset"), detail: trimmed)
    }

    private func deleteActiveCustomPreset() {
        let target = appState.activeEQPreset
        guard !target.isBuiltIn else { return }
        editSession.clearForExplicitPresetChange()
        appState.deleteEQPreset(id: target.id)
        syncLocalStateFromEngine()
        appState.showToast(String(localized: "Deleted EQ Preset"), detail: target.name)
    }

    private func commitDeckEdit(_ next: [EQBand]) {
        guard !isProtectedOrBlind else {
            editSession.handleOwnershipChange(newTransaction: sliderTransactionIdentity, engine: appState.playbackEngine.equalizer) {
                syncLocalStateFromEngine()
            }
            return
        }
        flushPendingEQPersist()
        parametricBands = next
        persistLiveEQPresetNow(actionName: String(localized: "Edit Parametric EQ"), registerUndo: true)
        syncLocalStateFromEngine()
    }

    private func addParametricBand() {
        guard !isProtectedOrBlind else { return }
        let defaultFreqs: [Double] = [80, 250, 1000, 3200, 8000, 12000]
        let freq = EQPlotGeometry.clampFrequency(defaultFreqs[parametricBands.count % defaultFreqs.count],
                                                sampleRate: appState.playbackEngine.equalizer.sampleRate)
        let newBand = EQBand(frequencyHz: freq, gainDb: 0.0, q: 1.41, filterType: .peaking, isEnabled: true)
        selectedFilter = newBand.id
        commitDeckEdit(parametricBands + [newBand])
    }

    private func updateParametricSliderGain(at index: Int, gainDb: Double) {
        guard parametricBands.indices.contains(index) else { return }
        var next = parametricBands
        next[index].gainDb = gainDb
        if editSession.updateParametricSlider(
            nextBands: next,
            transaction: sliderTransactionIdentity,
            isProtected: isProtectedOrBlind,
            engine: appState.playbackEngine.equalizer
        ) {
            selectedFilter = next[index].id
            parametricBands = next
            curveRevision &+= 1
        }
    }

    private func updateParametricBand(at index: Int, immediatePersist: Bool, mutate: (inout EQBand) -> Void) {
        guard !isProtectedOrBlind, parametricBands.indices.contains(index) else { return }
        selectedFilter = parametricBands[index].id
        var next = parametricBands
        mutate(&next[index])
        if immediatePersist {
            commitDeckEdit(next)
        }
    }

    private func removeParametricBand(at index: Int) {
        guard !isProtectedOrBlind, parametricBands.indices.contains(index) else { return }
        var next = parametricBands
        next.remove(at: index)
        commitDeckEdit(next)
    }

    private func importAutoEQFile() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import AutoEQ Headphone Profile (.txt)")
        panel.allowedContentTypes = [.plainText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let text = try TextEncodingDetector.text(of: url)
            let inferredName = url.deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: " ParametricEQ", with: "")
                .replacingOccurrences(of: " GraphicEQ", with: "")
            defer { appState.showEqualizerFileWarnings(EqualizerAPOCodec.parse(text)) }
            guard let parsed = HeadphoneProfile.parseAutoEQText(text, name: inferredName) else {
                appState.showToast(
                    String(localized: "Invalid AutoEQ File"),
                    detail: String(localized: "No ParametricEQ or GraphicEQ filter definitions found in \(url.lastPathComponent)."),
                    isError: true
                )
                return
            }

            appState.saveCustomHeadphoneProfile(parsed)
            curveRevision &+= 1
            appState.showToast(
                String(localized: "Imported AutoEQ Profile"),
                detail: String(localized: "\(parsed.name) (\(countText(parsed.bands.count, "filter")), preamp \(shownNumber("%+.1f", parsed.preampDb)) dB)")
            )
        } catch {
            appState.showToast(String(localized: "AutoEQ Import Failed"), detail: error.plainText, isError: true)
        }
    }
}

// MARK: - Vertical EQ Fader

private struct VerticalEQFader: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    let label: String
    let spokenLabel: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let isActive: Bool
    let trackHeight: CGFloat
    let onDragStateChanged: (Bool) -> Void
    let onDiscreteValueChange: (Double) -> Void

    @State private var isDragging: Bool = false
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 4) {
            Text(shownNumber("%+.1f", value))
                .font(SKTokens.monoCaption(textSize))
                .monospacedDigit()
                .foregroundStyle(abs(value) > 0.05 && isActive ? palette.accentText : palette.secondaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(height: 14)

            GeometryReader { geo in
                let h = max(20, geo.size.height)
                let midX = geo.size.width * 0.5
                let midY = h * 0.5
                let norm = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
                let thumbY = h - CGFloat(max(0, min(1, norm))) * h

                ZStack {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(palette.ink.opacity(0.14))
                        .frame(width: 3, height: h)
                        .position(x: midX, y: midY)

                    Rectangle()
                        .fill(palette.ink.opacity(0.28))
                        .frame(width: 10, height: 0.75)
                        .position(x: midX, y: midY)

                    let fillTop = min(midY, thumbY)
                    let fillHeight = abs(thumbY - midY)
                    if fillHeight > 0.5 {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(isActive ? palette.accent : palette.secondaryInk.opacity(0.45))
                            .frame(width: 3, height: fillHeight)
                            .position(x: midX, y: fillTop + fillHeight * 0.5)
                    }

                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(palette.surface)
                        .frame(width: 14, height: 9)
                        .overlay(
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .strokeBorder(
                                    (isDragging || isFocused) ? palette.accent : palette.ink.opacity(0.32),
                                    lineWidth: (isDragging || isFocused) ? 1.25 : 0.75
                                )
                        )
                        .position(x: midX, y: min(max(thumbY, 4.5), h - 4.5))
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            if NSApp.currentEvent?.clickCount == 2 && abs(drag.translation.height) < 3 {
                                return
                            }
                            if !isDragging {
                                isDragging = true
                                onDragStateChanged(true)
                            }
                            let ratio = 1.0 - Double(drag.location.y / h)
                            let clamped = max(0.0, min(1.0, ratio))
                            let raw = range.lowerBound + clamped * (range.upperBound - range.lowerBound)
                            let snapped = (raw * 2.0).rounded() / 2.0
                            value = abs(snapped) < 0.25 ? 0.0 : snapped
                        }
                        .onEnded { drag in
                            if NSApp.currentEvent?.clickCount == 2 && abs(drag.translation.height) < 3 && !isDragging {
                                onDiscreteValueChange(0.0)
                                return
                            }
                            let wasDragging = isDragging
                            isDragging = false
                            if wasDragging {
                                onDragStateChanged(false)
                            }
                        }
                )
            }
            .frame(height: trackHeight)

            Text(label)
                .font(SKTokens.monoCaption(textSize))
                .monospacedDigit()
                .foregroundStyle(palette.secondaryInk)
                .frame(height: 14)
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity)
        .keyboardRing(isFocused)
        .focusable()
        .focused($isFocused)
        .focusEffectDisabledIfAvailable()
        .onKeyPressIfAvailable(.upArrow) {
            let next = min(range.upperBound, ((value + 0.5) * 2.0).rounded() / 2.0)
            onDiscreteValueChange(next)
            return .handled
        }
        .onKeyPressIfAvailable(.downArrow) {
            let next = max(range.lowerBound, ((value - 0.5) * 2.0).rounded() / 2.0)
            onDiscreteValueChange(next)
            return .handled
        }
        .help("\(spokenLabel): \(shownNumber("%+.1f dB", value)). Double-click or use arrow keys to adjust.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(spokenLabel) equalizer band")
        .accessibilityValue("\(shownNumber("%+.1f", value)) decibels")
        .accessibilityAdjustableAction { direction in
            let delta: Double = (direction == .increment) ? 1.0 : -1.0
            let next = max(range.lowerBound, min(range.upperBound, value + delta))
            onDiscreteValueChange(next)
        }
        .accessibilityAction(named: "Reset to 0 decibels") {
            onDiscreteValueChange(0.0)
        }
    }
}
