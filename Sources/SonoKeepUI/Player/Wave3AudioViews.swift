import SwiftUI
import SonoKeepCore
import SonoKeepAudio

// MARK: - High-Contrast Accessible Switch Style (WCAG >= 4.5:1 in Light, Dark & Increase Contrast)

private struct SKAccessibleSwitchToggleStyle: ToggleStyle {
    @Environment(\.skPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let isOn = configuration.isOn
        let isHighContrast = (contrast == .increased)
        let trackFill: Color = {
            if !isEnabled {
                return palette.ink.opacity(0.14)
            }
            if isOn {
                return palette.accentText
            }
            return colorScheme == .dark
                ? Color.white.opacity(isHighContrast ? 0.24 : 0.18)
                : Color.black.opacity(isHighContrast ? 0.26 : 0.18)
        }()
        let trackStroke: Color = {
            if !isEnabled {
                return palette.ink.opacity(0.32)
            }
            if isOn {
                return colorScheme == .dark ? Color.white.opacity(isHighContrast ? 0.90 : 0.35) : palette.accentText
            }
            return colorScheme == .dark
                ? Color.white.opacity(isHighContrast ? 0.85 : 0.55)
                : Color.black.opacity(isHighContrast ? 0.78 : 0.52)
        }()
        // Dark ON track uses bright `palette.accentText` (>7:1 vs dark card), so use a deep obsidian thumb (>7:1 vs track!)
        // while Dark OFF and Light ON/OFF keep a crisp white thumb with >5.5:1 contrast.
        let thumbFill: Color = (colorScheme == .dark && isOn && isEnabled)
            ? Color(red: 0.06, green: 0.08, blue: 0.12)
            : Color.white
        let thumbStroke: Color = (colorScheme == .dark && isOn && isEnabled)
            ? Color.black.opacity(0.65)
            : (colorScheme == .dark ? Color.black.opacity(0.45) : Color.black.opacity(0.40))

        HStack(spacing: 8) {
            configuration.label
            Button {
                guard isEnabled else { return }
                configuration.isOn.toggle()
            } label: {
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule(style: .continuous)
                        .fill(trackFill)
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(trackStroke, lineWidth: isHighContrast ? 1.5 : 1.0)
                        )
                        .frame(width: 30, height: 17)

                    Circle()
                        .fill(thumbFill)
                        .overlay(
                            Circle()
                                .strokeBorder(thumbStroke, lineWidth: 0.75)
                        )
                        .frame(width: 13, height: 13)
                        .padding(2)
                }
            }
            .buttonStyle(.plain)
            .opacity(isEnabled ? 1.0 : 0.55)
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(isOn ? "On" : "Off")
        }
    }
}

// MARK: - C2: Clickable Auto-EQ Status Pill & Explanation Popover

public struct AutoEQStatusPillView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    @State private var showPopover: Bool = false

    public init() {}

    public var body: some View {
        let route = appState.activeAutoEQRoute
        Button {
            showPopover.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: iconName(for: route.source))
                    .font(.system(size: 10, weight: .semibold))
                Text(route.pillText)
                    .font(SKTokens.captionFont(textSize, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(pillForeground(for: route.source))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(pillBackground(for: route.source))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(pillBorder(for: route.source), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .help("Inspect why this equalizer profile is active")
        .accessibilityLabel("Active Auto-EQ route: \(route.pillText)")
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: iconName(for: route.source))
                        .foregroundStyle(palette.accentText)
                    Text("Active Equalizer Routing")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                }

                Text(route.explanation)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Text("Priority Order")
                        .font(SKTokens.captionFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("1. Output device profile (unless set to Defer to Genre)")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                    Text("2. First matching enabled genre rule in visible order")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                    Text("3. Preserved manual fallback preset")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }

                if let hp = appState.playbackEngine.equalizer.headphoneProfile {
                    Divider()
                    HStack(spacing: 6) {
                        Image(systemName: "headphones")
                            .font(.caption)
                            .foregroundStyle(palette.accentText)
                        Text("Headphone Correction remains separate: \(hp.name)")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                }

                HStack {
                    Spacer()
                    Button("Configure Routing…") {
                        showPopover = false
                        appState.eqConsoleTab = .routing
                        appState.navigate(to: .eqAndDSP)
                    }
                    .controlSize(.small)
                }
            }
            .padding(14)
            .frame(width: 340)
            .background(palette.background)
            .skThemedPresentation(appState: appState)
        }
    }

    private func iconName(for source: ResolvedAutoEQRoute.Source) -> String {
        switch source {
        case .bypassed: return "shield.lefthalf.filled"
        case .devicePreset, .deviceDisabled: return "hifispeaker"
        case .genre: return "tag"
        case .manual: return "slider.vertical.3"
        }
    }

    private func pillForeground(for source: ResolvedAutoEQRoute.Source) -> Color {
        switch source {
        case .bypassed: return palette.cautionTextColor
        case .devicePreset, .genre: return palette.accentText
        case .deviceDisabled, .manual: return palette.secondaryInk
        }
    }

    private func pillBackground(for source: ResolvedAutoEQRoute.Source) -> Color {
        switch source {
        case .bypassed: return palette.cautionTextColor.opacity(0.14)
        case .devicePreset, .genre: return palette.accent.opacity(0.12)
        case .deviceDisabled, .manual: return palette.surface
        }
    }

    private func pillBorder(for source: ResolvedAutoEQRoute.Source) -> Color {
        switch source {
        case .bypassed: return palette.cautionTextColor.opacity(0.45)
        case .devicePreset, .genre: return palette.accent.opacity(0.35)
        case .deviceDisabled, .manual: return palette.hairline
        }
    }
}

// MARK: - C1: Audio Units Effect Chain Tab

public struct AudioUnitsChainView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    /// Optional render-test override only when explicitly supplied; nil reads live engine protected-output status.
    public let previewProtectedBypassReason: String?
    @State private var draggedSlotID: UUID? = nil
    @State private var isMutatingChain: Bool = false
    @State private var draftWetBySlot: [UUID: Double] = [:]
    @State private var wetCommitTasks: [UUID: Task<Void, Never>] = [:]

    public init(previewProtectedBypassReason: String? = nil) {
        self.previewProtectedBypassReason = previewProtectedBypassReason
    }

    private var effectiveBypassReason: String? {
        previewProtectedBypassReason ?? appState.playbackEngine.audioUnitsBypassReason
    }

    private var isABXLocked: Bool {
        appState.isABXBlindSessionActive
    }

    private func runChainMutation(_ work: @escaping @MainActor () async -> Void) {
        guard !isMutatingChain, !isABXLocked else { return }
        isMutatingChain = true
        Task {
            defer { isMutatingChain = false }
            await work()
        }
    }

    private func scheduleWetCommit(slotID: UUID, percent: Double, immediate: Bool) {
        wetCommitTasks[slotID]?.cancel()
        wetCommitTasks[slotID] = Task { @MainActor in
            if !immediate {
                try? await Task.sleep(nanoseconds: 60_000_000)
                guard !Task.isCancelled else { return }
            }
            await appState.setAudioUnitWetPercent(id: slotID, percent: percent)
            if immediate {
                draftWetBySlot.removeValue(forKey: slotID)
            }
            wetCommitTasks.removeValue(forKey: slotID)
        }
    }

    private var totalLatencyMs: Double {
        guard !appState.audioUnitMasterBypass && effectiveBypassReason == nil else { return 0.0 }
        return appState.audioUnitSlots
            .filter { !$0.isBypassed && !$0.status.isFailed }
            .reduce(0.0) { $0 + ($1.latencySeconds * 1000.0) }
    }

    private var totalLatencySamples: Int {
        guard !appState.audioUnitMasterBypass && effectiveBypassReason == nil else { return 0 }
        return appState.audioUnitSlots
            .filter { !$0.isBypassed && !$0.status.isFailed }
            .reduce(0) { $0 + $1.latencySamples }
    }

    private var activeSlotCount: Int {
        guard !appState.audioUnitMasterBypass && effectiveBypassReason == nil else { return 0 }
        return appState.audioUnitSlots.filter { !$0.isBypassed && !$0.status.isFailed }.count
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Top bar: status summary, master bypass, and Add Audio Unit button
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Audio Units")
                            .font(SKTokens.bodyFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.ink)
                        InfoPopoverButton(
                            title: "Audio Units",
                            message: "Insert installed macOS AUv2 or AUv3 stereo effects in top-to-bottom order. AUv3 plugins host out-of-process when supported; failing plugins isolate via automatic bypass."
                        )
                    }
                    Text(chainStatusSummary)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }

                Spacer(minLength: 8)

                Toggle("Master Bypass", isOn: Binding(
                    get: { appState.audioUnitMasterBypass },
                    set: { appState.setAudioUnitMasterBypass($0) }
                ))
                .toggleStyle(SKAccessibleSwitchToggleStyle())
                .font(SKTokens.captionFont(textSize, weight: .medium))
                .foregroundStyle(palette.ink)
                .disabled(isABXLocked)
                .accessibilityLabel("Master Bypass all Audio Units")

                Button {
                    if appState.availableAudioUnits.isEmpty {
                        appState.refreshAvailableAudioUnits()
                    }
                    appState.showAudioUnitPickerSheet = true
                } label: {
                    Label("Add Audio Unit…", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isABXLocked || isMutatingChain)
            }

            // Single persistent contextual bypass banner during Exclusive Output or DSD playback
            if let bypassReason = effectiveBypassReason {
                HStack(spacing: 10) {
                    Image(systemName: "shield.lefthalf.filled")
                        .foregroundStyle(palette.cautionTextColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(bypassReason)
                            .font(SKTokens.bodyFont(textSize, weight: .medium))
                            .foregroundStyle(palette.ink)
                        Text("Your effect chain and plugin presets remain saved and resume automatically on standard PCM output.")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                    Spacer()
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.cautionTextColor.opacity(0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.cautionTextColor.opacity(0.4), lineWidth: 1)
                )
            }

            // Overload warning with safe one-click recovery
            if let overload = appState.audioUnitOverloadWarning {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(palette.criticalTextColor)
                    Text(overload)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    Button("Bypass All Effects") {
                        appState.setAudioUnitMasterBypass(true)
                    }
                    .controlSize(.small)
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.criticalTextColor.opacity(0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.criticalTextColor.opacity(0.4), lineWidth: 1)
                )
            }

            // Ordered chain rows (drag-reorderable + keyboard/menu accessible) or clean empty state
            if appState.audioUnitSlots.isEmpty {
                emptyChainCard
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(appState.audioUnitSlots.enumerated()), id: \.element.id) { index, slot in
                        audioUnitRow(slot: slot, index: index, total: appState.audioUnitSlots.count)
                            .draggable(slot.id.uuidString) {
                                Text(slot.descriptor.name)
                                    .font(SKTokens.captionFont(textSize, weight: .semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(palette.surface))
                            }
                            .dropDestination(for: String.self) { items, _ in
                                guard !isMutatingChain, !isABXLocked,
                                      let droppedStr = items.first,
                                      let sourceID = UUID(uuidString: droppedStr),
                                      let fromIdx = appState.audioUnitSlots.firstIndex(where: { $0.id == sourceID }),
                                      fromIdx != index else { return false }
                                let destIdx = fromIdx < index ? index + 1 : index
                                runChainMutation {
                                    await appState.moveAudioUnits(from: IndexSet(integer: fromIdx), to: destIdx)
                                }
                                return true
                            }
                    }
                }
            }

            // Footer: latency readout
            HStack(spacing: 12) {
                Text(String(format: "Combined chain latency: %.1f ms (%d samples)", totalLatencyMs, totalLatencySamples))
                    .font(SKTokens.monoCaption(textSize))
                    .monospacedDigit()
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
            }
            .padding(.top, 2)
        }
        .onDisappear {
            for (_, task) in wetCommitTasks { task.cancel() }
            wetCommitTasks.removeAll()
            draftWetBySlot.removeAll()
        }
        .sheet(isPresented: $appState.showAudioUnitPickerSheet) {
            AudioUnitPickerSheetView()
                .environmentObject(appState)
                .skThemedPresentation(appState: appState)
        }
    }

    private var chainStatusSummary: String {
        if effectiveBypassReason != nil {
            return "Chain paused · \(appState.audioUnitSlots.count) effect(s) saved"
        }
        if appState.audioUnitSlots.isEmpty {
            return "Empty chain · Zero DSP overhead"
        }
        if appState.audioUnitMasterBypass {
            return "Master Bypass active · \(appState.audioUnitSlots.count) effect(s) paused"
        }
        let failed = appState.audioUnitSlots.filter { $0.status.isFailed }.count
        if failed > 0 {
            return "\(activeSlotCount) active · \(failed) isolated due to error"
        }
        return "\(activeSlotCount) of \(appState.audioUnitSlots.count) effect(s) active"
    }

    private var emptyChainCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "waveform.badge.plus")
                    .font(.title2)
                    .foregroundStyle(palette.accentText)
                VStack(alignment: .leading, spacing: 3) {
                    Text("No Audio Units Added")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("Insert installed macOS AUv2 or AUv3 stereo effects in processing order. The chain stays inactive until you add an effect.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                Spacer()
                Button("Add Audio Unit…") {
                    if appState.availableAudioUnits.isEmpty {
                        appState.refreshAvailableAudioUnits()
                    }
                    appState.showAudioUnitPickerSheet = true
                }
                .controlSize(.small)
                .disabled(isABXLocked || isMutatingChain)
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
        )
    }

    private func audioUnitRow(slot: AudioUnitChainSlot, index: Int, total: Int) -> some View {
        let isEffectivelyBypassed = appState.audioUnitMasterBypass || effectiveBypassReason != nil || isABXLocked || slot.isBypassed || slot.status.isFailed
        let displayedWet = draftWetBySlot[slot.id] ?? slot.wetPercent

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                // Slot order & reorder controls
                VStack(spacing: 2) {
                    Image(systemName: "line.3.horizontal")
                        .font(.caption)
                        .foregroundStyle(palette.tertiaryInk)
                    Text("\(index + 1)")
                        .font(SKTokens.monoCaption(textSize))
                        .monospacedDigit()
                        .foregroundStyle(palette.tertiaryInk)
                }
                .frame(width: 22)

                // Individual bypass toggle
                Toggle("", isOn: Binding(
                    get: { !slot.isBypassed && !slot.status.isFailed },
                    set: { _ in
                        runChainMutation {
                            await appState.toggleAudioUnitBypass(id: slot.id)
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(SKAccessibleSwitchToggleStyle())
                .disabled(slot.status.isFailed || effectiveBypassReason != nil || isABXLocked || isMutatingChain)
                .accessibilityLabel("Enable \(slot.descriptor.name)")

                // Plugin identity
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(slot.descriptor.name)
                            .font(SKTokens.bodyFont(textSize, weight: .semibold))
                            .foregroundStyle(isEffectivelyBypassed ? palette.secondaryInk : palette.ink)
                            .lineLimit(1)
                        Text(slot.descriptor.typeBadge)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.secondaryInk)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(palette.background)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(palette.hairline, lineWidth: 0.75)
                            )
                    }
                    HStack(spacing: 6) {
                        Text(slot.descriptor.manufacturerName)
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                        if slot.latencySamples > 0 {
                            Text(String(format: "· %.1f ms", slot.latencySeconds * 1000.0))
                                .font(SKTokens.monoCaption(textSize))
                                .monospacedDigit()
                                .foregroundStyle(palette.tertiaryInk)
                        }
                    }
                }
                .frame(minWidth: 160, alignment: .leading)

                Spacer(minLength: 8)

                // Latency-compensated Wet/Dry slider or clear disabled explanation
                if slot.supportsCompensatedWetDry {
                    HStack(spacing: 6) {
                        Text("Wet")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                        Slider(
                            value: Binding(
                                get: { displayedWet },
                                set: { pct in
                                    draftWetBySlot[slot.id] = pct
                                    scheduleWetCommit(slotID: slot.id, percent: pct, immediate: false)
                                }
                            ),
                            in: 0...100,
                            step: 5,
                            onEditingChanged: { editing in
                                if !editing, let finalPct = draftWetBySlot[slot.id] {
                                    scheduleWetCommit(slotID: slot.id, percent: finalPct, immediate: true)
                                }
                            }
                        )
                        .controlSize(.small)
                        .frame(width: 84)
                        .disabled(isEffectivelyBypassed)
                        .accessibilityLabel("\(slot.descriptor.name) wet mix")
                        Text("\(Int(displayedWet.rounded()))%")
                            .font(SKTokens.monoCaption(textSize))
                            .monospacedDigit()
                            .foregroundStyle(palette.secondaryInk)
                            .frame(width: 34, alignment: .trailing)
                    }
                } else {
                    Text("100% Wet")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                        .help(slot.wetDryUnavailableReason ?? "Dry latency compensation unavailable for this plugin.")
                }

                // Open Editor button
                Button("Open Editor") {
                    appState.openAudioUnitEditorWindow(slotID: slot.id)
                }
                .controlSize(.small)
                .disabled(slot.status.isFailed || isABXLocked)

                // More menu (Move Up/Down, Retry, Remove)
                Menu {
                    Button("Open Editor") {
                        appState.openAudioUnitEditorWindow(slotID: slot.id)
                    }
                    .disabled(slot.status.isFailed || isABXLocked)

                    if index > 0 {
                        Button("Move Up") {
                            runChainMutation {
                                await appState.moveAudioUnits(from: IndexSet(integer: index), to: index - 1)
                            }
                        }
                        .disabled(isMutatingChain || isABXLocked)
                    }
                    if index < total - 1 {
                        Button("Move Down") {
                            runChainMutation {
                                await appState.moveAudioUnits(from: IndexSet(integer: index), to: index + 2)
                            }
                        }
                        .disabled(isMutatingChain || isABXLocked)
                    }
                    if slot.status.isFailed || slot.failureCount > 0 {
                        Button("Retry Plugin") {
                            runChainMutation {
                                await appState.retryAudioUnit(id: slot.id)
                            }
                        }
                        .disabled(isMutatingChain || isABXLocked)
                    }
                    Divider()
                    Button("Remove", role: .destructive) {
                        runChainMutation {
                            await appState.removeAudioUnit(id: slot.id)
                        }
                    }
                    .disabled(isMutatingChain || isABXLocked)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.body)
                        .foregroundStyle(palette.secondaryInk)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 24)
                .accessibilityLabel("More actions for \(slot.descriptor.name)")
            }
            .frame(minHeight: 42)

            // Failed plugin isolated inline error banner with Retry & Remove
            if case .failed(let reason) = slot.status {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(palette.criticalTextColor)
                    Text(reason)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.criticalTextColor)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    Button("Retry") {
                        runChainMutation {
                            await appState.retryAudioUnit(id: slot.id)
                        }
                    }
                    .controlSize(.small)
                    .disabled(isMutatingChain || isABXLocked)
                    Button("Remove", role: .destructive) {
                        runChainMutation {
                            await appState.removeAudioUnit(id: slot.id)
                        }
                    }
                    .controlSize(.small)
                    .disabled(isMutatingChain || isABXLocked)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(palette.criticalTextColor.opacity(0.10))
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    slot.status.isFailed ? palette.criticalTextColor.opacity(0.5) : palette.hairline,
                    lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                )
        )
    }
}

// MARK: - C1: Searchable Manufacturer-Grouped Audio Unit Picker Sheet

public struct AudioUnitPickerSheetView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.dismiss) private var dismiss

    @State private var query: String = ""
    @State private var addingComponentID: AudioUnitComponentDescriptor.ID? = nil

    public init() {}

    private var filteredComponents: [AudioUnitComponentDescriptor] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return appState.availableAudioUnits }
        return appState.availableAudioUnits.filter { comp in
            comp.name.localizedCaseInsensitiveContains(trimmed)
                || comp.manufacturerName.localizedCaseInsensitiveContains(trimmed)
                || comp.typeBadge.localizedCaseInsensitiveContains(trimmed)
        }
    }

    private var groupedByManufacturer: [(manufacturer: String, items: [AudioUnitComponentDescriptor])] {
        let grouped = Dictionary(grouping: filteredComponents, by: { $0.manufacturerName.isEmpty ? "Other" : $0.manufacturerName })
        return grouped.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.map { key in
            (manufacturer: key, items: grouped[key] ?? [])
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add Audio Unit")
                        .font(.headline)
                        .foregroundStyle(palette.ink)
                    Text("Select a stereo macOS Audio Unit effect (AUv2 or AUv3) to append to the chain.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                Spacer()
                Button("Rescan") {
                    appState.refreshAvailableAudioUnits()
                }
                .controlSize(.small)
                .disabled(appState.isDiscoveringAudioUnits)
            }
            .padding(16)

            Divider()

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(palette.secondaryInk)
                TextField("Filter by plugin name or manufacturer…", text: $query)
                    .textFieldStyle(.plain)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(palette.tertiaryInk)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(palette.surface)

            Divider()

            if appState.isDiscoveringAudioUnits {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Scanning installed macOS Audio Units…")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if groupedByManufacturer.isEmpty {
                VStack(spacing: 6) {
                    Text("No Matching Audio Units")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("Try clearing your search or rescanning installed Audio Units.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(groupedByManufacturer, id: \.manufacturer) { group in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(group.manufacturer)
                                    .font(SKTokens.captionFont(textSize, weight: .semibold))
                                    .foregroundStyle(palette.secondaryInk)
                                    .textCase(.uppercase)

                                VStack(spacing: 4) {
                                    ForEach(group.items) { comp in
                                        HStack(spacing: 10) {
                                            VStack(alignment: .leading, spacing: 2) {
                                                HStack(spacing: 6) {
                                                    Text(comp.name)
                                                        .font(SKTokens.bodyFont(textSize, weight: .medium))
                                                        .foregroundStyle(comp.isCompatible ? palette.ink : palette.secondaryInk)
                                                    Text(comp.typeBadge)
                                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                                        .foregroundStyle(palette.secondaryInk)
                                                        .padding(.horizontal, 5)
                                                        .padding(.vertical, 1)
                                                        .background(
                                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                                .fill(palette.background)
                                                        )
                                                    Text("v\(comp.versionString)")
                                                        .font(SKTokens.monoCaption(textSize))
                                                        .foregroundStyle(palette.tertiaryInk)
                                                }
                                                if !comp.isCompatible, let reason = comp.incompatibilityReason {
                                                    Text(reason)
                                                        .font(SKTokens.captionFont(textSize))
                                                        .foregroundStyle(palette.cautionTextColor)
                                                }
                                            }
                                            Spacer()
                                            Button(addingComponentID == comp.id ? "Adding…" : "Add") {
                                                guard addingComponentID == nil else { return }
                                                addingComponentID = comp.id
                                                Task {
                                                    defer { addingComponentID = nil }
                                                    await appState.addAudioUnit(comp)
                                                    dismiss()
                                                }
                                            }
                                            .controlSize(.small)
                                            .disabled(!comp.isCompatible || addingComponentID != nil)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 8)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(palette.surface)
                                        )
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }

            Divider()

            HStack {
                Text("\(filteredComponents.count) Audio Unit(s)")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
                Button("Close") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .frame(width: 520, height: 460)
        .background(palette.background)
    }
}

// MARK: - C1: Generic AUParameterTree Fallback Editor

public struct AudioUnitGenericEditorView: View {
    @ObservedObject private var appState: AppState
    let slotID: UUID

    @State private var parameters: [AudioUnitParameterSnapshot] = []

    public init(appState: AppState, slotID: UUID) {
        self.appState = appState
        self.slotID = slotID
    }

    private var slot: AudioUnitChainSlot? {
        appState.audioUnitSlots.first(where: { $0.id == slotID })
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let slot {
                VStack(alignment: .leading, spacing: 2) {
                    Text(slot.descriptor.name)
                        .font(.headline)
                    Text("\(slot.descriptor.manufacturerName) · Generic Parameter Editor")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            if parameters.isEmpty {
                Text("No writable Audio Unit parameters reported for this plugin.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(parameters) { param in
                            HStack(spacing: 10) {
                                Text(param.displayName)
                                    .font(.caption)
                                    .frame(width: 150, alignment: .leading)
                                    .lineLimit(1)
                                Slider(
                                    value: Binding(
                                        get: { Double(param.currentValue) },
                                        set: { next in
                                            let f = Float(next)
                                            if let idx = parameters.firstIndex(where: { $0.address == param.address }) {
                                                parameters[idx].currentValue = f
                                            }
                                            appState.setAudioUnitParameter(slotID: slotID, address: param.address, value: f)
                                        }
                                    ),
                                    in: Double(param.minValue)...Double(max(param.minValue + 0.001, param.maxValue))
                                )
                                .disabled(!param.isWritable)
                                Text(String(format: "%.2f %@", param.currentValue, param.unitLabel))
                                    .font(.system(.caption, design: .monospaced))
                                    .monospacedDigit()
                                    .frame(width: 78, alignment: .trailing)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(16)
        .frame(minWidth: 420, minHeight: 280)
        .onAppear {
            parameters = appState.audioUnitParameters(forSlotID: slotID)
        }
    }
}

// MARK: - C2: Per-Device & Per-Genre Auto-EQ Routing Tab

public struct AutoEQRoutingView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var newGenreName: String = ""
    @State private var newGenrePresetID: String = "flat"

    public init() {}

    private var routing: AutoEQRoutingPreferences {
        appState.preferences.autoEQRouting
    }

    private var configuredAndConnectedDevices: [(uid: String, name: String, isConnected: Bool)] {
        var result: [(uid: String, name: String, isConnected: Bool)] = []
        var seen = Set<String>()
        for dev in appState.outputDevices {
            if seen.insert(dev.uid).inserted {
                result.append((dev.uid, dev.name, true))
            }
        }
        if let active = appState.activeOutputDevice, seen.insert(active.uid).inserted {
            result.append((active.uid, active.name, true))
        }
        for rule in routing.deviceRules {
            if seen.insert(rule.deviceUID).inserted {
                result.append((rule.deviceUID, rule.deviceName, false))
            }
        }
        return result
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Active decision explanation card (single header pill lives in Equalizer & Effects bar above)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("Active Route:")
                            .font(SKTokens.captionFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.secondaryInk)
                        Text(appState.activeAutoEQRoute.pillText)
                            .font(SKTokens.captionFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.accentText)
                    }
                    Text(appState.activeAutoEQRoute.explanation)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                Spacer()
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
            )

            // Section 1: Output Devices (Priority 1)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Output Devices")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    InfoPopoverButton(
                        title: "Output Devices (Priority 1)",
                        message: "Explicit output device profiles take priority over genre rules unless set to Defer to Genre."
                    )
                    Spacer()
                }

                if configuredAndConnectedDevices.isEmpty {
                    Text("Connect an audio output device to assign a device EQ profile.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(palette.surface))
                } else {
                    VStack(spacing: 6) {
                        ForEach(configuredAndConnectedDevices, id: \.uid) { dev in
                            deviceRuleRow(uid: dev.uid, name: dev.name, isConnected: dev.isConnected)
                        }
                    }
                }
            }

            Divider()

            // Section 2: Genres (Priority 2, ordered list)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Genres")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    InfoPopoverButton(
                        title: "Genres (Priority 2)",
                        message: "For multi-genre tracks, the first matching enabled rule in visible order wins. Drag rows to reorder priority."
                    )
                    Spacer()
                }

                if routing.genreRules.isEmpty {
                    Text("No genre routing rules configured yet. Add a genre below to switch EQ automatically per track.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(palette.surface))
                } else {
                    VStack(spacing: 6) {
                        ForEach(Array(routing.genreRules.enumerated()), id: \.element.id) { index, rule in
                            genreRuleRow(rule: rule, index: index, total: routing.genreRules.count)
                                .draggable(rule.id.uuidString) {
                                    Text(rule.genreName)
                                        .font(SKTokens.captionFont(textSize, weight: .semibold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(RoundedRectangle(cornerRadius: 6).fill(palette.surface))
                                }
                                .dropDestination(for: String.self) { items, _ in
                                    guard let droppedStr = items.first,
                                          let sourceID = UUID(uuidString: droppedStr),
                                          let fromIdx = routing.genreRules.firstIndex(where: { $0.id == sourceID }),
                                          fromIdx != index else { return false }
                                    let destIdx = fromIdx < index ? index + 1 : index
                                    appState.moveGenreEQRules(from: IndexSet(integer: fromIdx), to: destIdx)
                                    return true
                                }
                        }
                    }
                }

                // Inline add genre rule row
                HStack(spacing: 8) {
                    TextField("Genre (e.g. Jazz, Classical, Electronic)", text: $newGenreName)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(minWidth: 180)
                        .onSubmit { addNewGenreRule() }

                    Picker("Preset", selection: $newGenrePresetID) {
                        ForEach(appState.eqPresets) { preset in
                            Text(preset.name).tag(preset.id)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 150)

                    Button("Add Genre Rule") {
                        addNewGenreRule()
                    }
                    .controlSize(.small)
                    .disabled(newGenreName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.top, 4)
            }

            Divider()

            // Section 3: Manual Fallback Preset (Priority 3)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Manual Fallback")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    InfoPopoverButton(
                        title: "Manual Fallback (Priority 3)",
                        message: "Used whenever no explicit device or genre rule matches. Automated routing never overwrites this preset, and AutoEQ Headphone Correction always stays independent."
                    )
                    Spacer()
                }

                HStack(spacing: 12) {
                    Toggle("Enable Manual EQ Fallback", isOn: Binding(
                        get: { routing.manualFallbackEQEnabled },
                        set: { enabled in
                            appState.setManualFallbackEQ(presetID: routing.manualFallbackPresetID, enabled: enabled)
                        }
                    ))
                    .toggleStyle(SKAccessibleSwitchToggleStyle())
                    .font(SKTokens.bodyFont(textSize, weight: .medium))
                    .foregroundStyle(palette.ink)
                    .accessibilityLabel("Enable manual equalizer fallback preset")

                    Spacer()

                    Picker("Manual Fallback Preset", selection: Binding(
                        get: { routing.manualFallbackPresetID },
                        set: { presetID in
                            appState.setManualFallbackEQ(presetID: presetID, enabled: routing.manualFallbackEQEnabled)
                        }
                    )) {
                        ForEach(appState.eqPresets) { preset in
                            Text(preset.name).tag(preset.id)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 170)
                    .disabled(!routing.manualFallbackEQEnabled)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.surface))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
                )

                if let hp = appState.playbackEngine.equalizer.headphoneProfile {
                    HStack(spacing: 6) {
                        Image(systemName: "headphones")
                            .font(.caption)
                            .foregroundStyle(palette.accentText)
                        Text("Active Headphone AutoEQ: \(hp.name)")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .padding(.top, 2)
                }
            }
        }
        .onAppear {
            syncNewGenrePresetSelection()
        }
        .onChange(of: appState.eqPresets.map(\.id)) { _, _ in
            syncNewGenrePresetSelection()
        }
    }

    private func syncNewGenrePresetSelection() {
        if !appState.eqPresets.contains(where: { $0.id == newGenrePresetID }) {
            newGenrePresetID = appState.eqPresets.first?.id ?? "flat"
        }
    }

    private func addNewGenreRule() {
        let trimmed = newGenreName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        appState.addGenreEQRule(genreName: trimmed, presetID: newGenrePresetID)
        newGenreName = ""
    }

    private func deviceRuleRow(uid: String, name: String, isConnected: Bool) -> some View {
        let existingRule = routing.deviceRules.first(where: { $0.deviceUID == uid })
        let currentAction = existingRule?.action ?? .deferToGenre
        let isActiveDev = appState.activeOutputDevice?.uid == uid

        return HStack(spacing: 10) {
            Image(systemName: "hifispeaker")
                .foregroundStyle(isActiveDev ? palette.accentText : palette.secondaryInk)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name)
                        .font(SKTokens.bodyFont(textSize, weight: .medium))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    if isActiveDev {
                        Text("Active")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.accentText)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(palette.accent.opacity(0.14)))
                    } else if !isConnected {
                        Text("Disconnected")
                            .font(.system(size: 10))
                            .foregroundStyle(palette.tertiaryInk)
                    }
                }
            }

            Spacer(minLength: 8)

            Picker("Mode", selection: Binding<String>(
                get: { currentAction.kindTag },
                set: { newTag in
                    switch newTag {
                    case "preset":
                        let fallbackID = appState.eqPresets.first?.id ?? "flat"
                        appState.setDeviceEQRule(deviceUID: uid, deviceName: name, action: .usePreset(fallbackID))
                    case "disable":
                        appState.setDeviceEQRule(deviceUID: uid, deviceName: name, action: .disableEQ)
                    default:
                        appState.setDeviceEQRule(deviceUID: uid, deviceName: name, action: .deferToGenre)
                    }
                }
            )) {
                Text("Defer to Genre").tag("defer")
                Text("Use Preset").tag("preset")
                Text("Disable EQ").tag("disable")
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 132)

            if case .usePreset(let presetID) = currentAction {
                Picker("Device Preset", selection: Binding<String>(
                    get: { presetID },
                    set: { nextPresetID in
                        appState.setDeviceEQRule(deviceUID: uid, deviceName: name, action: .usePreset(nextPresetID))
                    }
                )) {
                    ForEach(appState.eqPresets) { preset in
                        Text(preset.name).tag(preset.id)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 140)
            }

            if let existingRule, !isConnected {
                Button(role: .destructive) {
                    appState.removeDeviceEQRule(id: existingRule.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Remove saved rule for disconnected device")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.surface))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
        )
    }

    private func genreRuleRow(rule: GenreEQRule, index: Int, total: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.caption2)
                .foregroundStyle(palette.tertiaryInk)
                .accessibilityHidden(true)

            Text("\(index + 1)")
                .font(SKTokens.monoCaption(textSize))
                .monospacedDigit()
                .foregroundStyle(palette.tertiaryInk)
                .frame(width: 18, alignment: .trailing)

            Toggle("", isOn: Binding(
                get: { rule.isEnabled },
                set: { enabled in
                    var updated = rule
                    updated.isEnabled = enabled
                    appState.updateGenreEQRule(updated)
                }
            ))
            .labelsHidden()
            .toggleStyle(SKAccessibleSwitchToggleStyle())
            .accessibilityLabel("Enable \(rule.genreName) genre rule")

            Text(rule.genreName)
                .font(SKTokens.bodyFont(textSize, weight: .medium))
                .foregroundStyle(rule.isEnabled ? palette.ink : palette.secondaryInk)
                .frame(minWidth: 110, alignment: .leading)

            Spacer(minLength: 6)

            Picker("Genre Preset", selection: Binding<String>(
                get: { rule.presetID },
                set: { nextPreset in
                    var updated = rule
                    updated.presetID = nextPreset
                    appState.updateGenreEQRule(updated)
                }
            )) {
                ForEach(appState.eqPresets) { preset in
                    Text(preset.name).tag(preset.id)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 150)
            .disabled(!rule.isEnabled)

            HStack(spacing: 2) {
                Button {
                    appState.moveGenreEQRules(from: IndexSet(integer: index), to: max(0, index - 1))
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.caption2)
                }
                .buttonStyle(.borderless)
                .disabled(index == 0)
                .accessibilityLabel("Move \(rule.genreName) rule up")

                Button {
                    appState.moveGenreEQRules(from: IndexSet(integer: index), to: min(total, index + 2))
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.caption2)
                }
                .buttonStyle(.borderless)
                .disabled(index == total - 1)
                .accessibilityLabel("Move \(rule.genreName) rule down")
            }

            Button(role: .destructive) {
                appState.removeGenreEQRule(id: rule.id)
            } label: {
                Image(systemName: "trash")
                    .font(.caption)
                    .foregroundStyle(palette.criticalTextColor)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Remove \(rule.genreName) rule")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.surface))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
        )
    }
}
