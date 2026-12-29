import AppKit
import Foundation
import SwiftUI
import SonoKeepCore
import SonoKeepIntegrations

// MARK: - B1 + B5: Preferences -> Playback (Free)

public struct PlaybackSettingsView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    public var onOpenAudioSettings: (() -> Void)?

    @State private var sliderSaveTask: Task<Void, Never>?
    @State private var hasPendingSliderSave: Bool = false

    public init(onOpenAudioSettings: (() -> Void)? = nil) {
        self.onOpenAudioSettings = onOpenAudioSettings
    }

    public var body: some View {
        SettingsPaneScaffold(pane: .playback) {
            SettingsSectionCard(title: String(localized: "Track Actions")) {
                VStack(alignment: .leading, spacing: 8) {
                    SettingsRow(label: String(localized: "Double-click track")) {
                        Picker("Double-click track", selection: Binding(
                            get: { appState.preferences.playbackGestures.doubleClickAction },
                            set: { next in
                                appState.updatePlaybackGestures { $0.doubleClickAction = next }
                            }
                        )) {
                            ForEach(TrackDoubleClickAction.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .frame(minWidth: 210, maxWidth: 250, alignment: .trailing)
                        .accessibilityLabel("Double-click track action")
                    }

                    Text(appState.preferences.playbackGestures.doubleClickAction.explanation)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)
                }

                SettingsCardDivider()

                SettingsRow(
                    label: String(localized: "Middle-click metadata cell"),
                    subtitle: String(localized: "Apply an exact-value filter chip in the current workspace tab without clearing unrelated filters.")
                ) {
                    Toggle("Middle-click metadata cell filters current tab", isOn: Binding(
                        get: { appState.preferences.playbackGestures.middleClickFiltersMetadata },
                        set: { val in
                            appState.updatePlaybackGestures { $0.middleClickFiltersMetadata = val }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                }

                SettingsCardDivider()

                SettingsRow(
                    label: String(localized: "Middle-click sidebar item"),
                    subtitle: String(localized: "Open a sidebar destination or playlist in a new workspace tab.")
                ) {
                    Toggle("Middle-click sidebar opens in new tab", isOn: Binding(
                        get: { appState.preferences.playbackGestures.middleClickOpensSidebarInNewTab },
                        set: { val in
                            appState.updatePlaybackGestures { $0.middleClickOpensSidebarInNewTab = val }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                }
            }

            SettingsSectionCard(title: String(localized: "Transitions")) {
                SettingsRow(label: String(localized: "Crossfade")) {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { appState.preferences.crossfadeSeconds },
                                set: { val in
                                    let snapped = (val * 2.0).rounded() / 2.0
                                    appState.preferences.crossfadeSeconds = snapped
                                    appState.playbackEngine.crossfadeSeconds = snapped
                                    scheduleSliderSave()
                                }
                            ),
                            in: 0.0...12.0,
                            step: 0.5,
                            onEditingChanged: { editing in
                                if !editing { flushSliderSave() }
                            }
                        )
                        .tint(palette.accent)
                        .accessibilityLabel("Crossfade")
                        .accessibilityValue(
                            appState.preferences.crossfadeSeconds <= 0.05
                                ? String(localized: "Off")
                                : String(localized: "\(shownNumber("%.1f", appState.preferences.crossfadeSeconds)) seconds")
                        )
                        .frame(minWidth: 140, idealWidth: 185, maxWidth: 200)

                        SettingsReadout(text: appState.preferences.crossfadeSeconds <= 0.05
                            ? String(localized: "Off")
                            : shownNumber("%.1f s", appState.preferences.crossfadeSeconds), minWidth: 46)
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    label: String(localized: "Skip crossfade on consecutive album tracks"),
                    subtitle: String(localized: "Keep consecutive tracks from the same album and CUE sheet boundaries gapless even when crossfade is on.")
                ) {
                    Toggle("Skip crossfade on consecutive album tracks", isOn: Binding(
                        get: { appState.preferences.playbackGestures.skipCrossfadeOnConsecutiveAlbumTracks },
                        set: { val in
                            appState.setSkipCrossfadeOnConsecutiveAlbumTracks(val)
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                }

                if let bypassReason = appState.crossfadeBypassExplanation {
                    SettingsCardDivider()
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .font(.caption)
                            .foregroundStyle(palette.accentText)
                            .padding(.top, 1)
                        Text(bypassReason)
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(palette.accentSoftFill.opacity(0.6))
                }

                if let onOpenAudioSettings {
                    SettingsCardDivider()
                    SettingsRow(
                        label: String(localized: "Audio output and pause fade"),
                        subtitle: String(localized: "Configure DAC hardware, exclusive mode, ReplayGain, and pause fade in Audio settings.")
                    ) {
                        Button("Open Audio Settings…") {
                            onOpenAudioSettings()
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .onDisappear {
            flushSliderSave()
        }
    }

    private func scheduleSliderSave() {
        hasPendingSliderSave = true
        sliderSaveTask?.cancel()
        sliderSaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            hasPendingSliderSave = false
            sliderSaveTask = nil
            appState.savePreferences()
        }
    }

    private func flushSliderSave() {
        sliderSaveTask?.cancel()
        sliderSaveTask = nil
        guard hasPendingSliderSave else { return }
        hasPendingSliderSave = false
        appState.savePreferences()
    }
}

// MARK: - B2: Preferences -> Shortcuts (Free)

public struct ShortcutConflictPrompt: Identifiable, Equatable {
    public let id = UUID()
    public let targetCommand: SonoKeepCommandID
    public let proposedCombo: ShortcutKeyCombo
    public let proposedScope: ShortcutScope
    public let existingCommand: SonoKeepCommandID
    public let existingScope: ShortcutScope

    public init(
        targetCommand: SonoKeepCommandID,
        proposedCombo: ShortcutKeyCombo,
        proposedScope: ShortcutScope,
        existingCommand: SonoKeepCommandID,
        existingScope: ShortcutScope
    ) {
        self.targetCommand = targetCommand
        self.proposedCombo = proposedCombo
        self.proposedScope = proposedScope
        self.existingCommand = existingCommand
        self.existingScope = existingScope
    }
}

public struct ShortcutsSettingsView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    public enum FilterTab: String, CaseIterable, Identifiable {
        case all = "All"
        case assigned = "Assigned"
        case conflicts = "Conflicts"

        public var id: String { rawValue }
    }

    @MainActor
    private final class KeyMonitorHolder: ObservableObject {
        nonisolated(unsafe) var monitor: Any?

        func remove() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
    }

    @State private var searchText: String = ""
    @State private var filterTab: FilterTab = .all
    @State private var recordingCommand: SonoKeepCommandID? = nil
    @StateObject private var keyMonitorHolder = KeyMonitorHolder()
    @State private var pendingConflict: ShortcutConflictPrompt? = nil
    @State private var showRestoreDefaultsAlert: Bool = false

    public init(initialConflict: ShortcutConflictPrompt? = nil) {
        _pendingConflict = State(initialValue: initialConflict)
    }

    private var assignments: [SonoKeepCommandID: ShortcutAssignment] {
        appState.resolvedShortcutAssignments
    }

    private var conflictingIDs: Set<SonoKeepCommandID> {
        ShortcutConflictValidator.conflictingCommandIDs(in: assignments)
    }

    private var groupedCommands: [(category: String, commands: [SonoKeepCommandID])] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = SonoKeepCommandID.assignableCommands.filter { cmd in
            let assignment = assignments[cmd] ?? ShortcutAssignment(combo: nil, scope: .app)
            switch filterTab {
            case .all:
                break
            case .assigned:
                guard assignment.combo != nil else { return false }
            case .conflicts:
                guard conflictingIDs.contains(cmd) else { return false }
            }
            if q.isEmpty { return true }
            let shortcutText = assignment.combo?.displayString ?? ""
            return cmd.title.localizedStandardContains(q)
                || cmd.category.displayName.localizedStandardContains(q)
                || cmd.targetScopeDescription(for: assignment.scope).localizedStandardContains(q)
                || shortcutText.localizedStandardContains(q)
        }
        var order: [String] = []
        var buckets: [String: [SonoKeepCommandID]] = [:]
        for cmd in filtered {
            let catTitle = cmd.category.displayName
            if buckets[catTitle] == nil {
                order.append(catTitle)
            }
            buckets[catTitle, default: []].append(cmd)
        }
        return order.map { ($0, buckets[$0] ?? []) }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerSection
                .id("Keyboard Shortcuts")
            Divider()

            if let errorMessage = appState.shortcutStatusError {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(palette.criticalTextColor)
                        .padding(.top, 1)
                    Text(errorMessage)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.criticalTextColor)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Dismiss") {
                        appState.shortcutStatusError = nil
                    }
                    .controlSize(.mini)
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(palette.criticalTextColor.opacity(0.08))
                Divider()
            }

            if let conflict = pendingConflict {
                conflictBanner(conflict)
                Divider()
            }

            tableColumnHeader
            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: []) {
                    if groupedCommands.isEmpty {
                        VStack(spacing: 6) {
                            Text(filterTab == .conflicts ? "No Shortcut Conflicts" : "No Matching Commands")
                                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                                .foregroundStyle(palette.ink)
                            Text(filterTab == .conflicts
                                ? "Every assigned App and Global shortcut uses a unique key combination."
                                : "Try a different command name or switch to All.")
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 44)
                    } else {
                        ForEach(groupedCommands, id: \.category) { group in
                            sectionHeader(group.category, count: group.commands.count)
                            ForEach(group.commands) { cmd in
                                shortcutRow(for: cmd)
                                Divider()
                                    .padding(.leading, 16)
                            }
                        }
                    }
                }
                .padding(.bottom, 16)
            }
        }
        .background(palette.background)
        .onDisappear {
            stopRecording()
        }
        .alert("Restore Default Shortcuts?", isPresented: $showRestoreDefaultsAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Restore Defaults", role: .destructive) {
                stopRecording()
                pendingConflict = nil
                appState.restoreAllDefaultShortcuts()
            }
        } message: {
            Text("This resets all App and Global keyboard shortcuts back to SonoKeep's defaults.")
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Shortcuts")
                        .font(.system(size: textSize.bodyFontSize + 6, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("Click any shortcut cell to record. Press Escape to cancel or Delete to clear.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                Spacer(minLength: 8)
                Toggle("Global Shortcuts", isOn: Binding(
                    get: { appState.preferences.globalHotkeysEnabled },
                    set: { enabled in
                        if !enabled { stopRecording() }
                        appState.preferences.globalHotkeysEnabled = enabled
                        appState.savePreferences()
                    }
                ))
                .toggleStyle(SKSwitchToggleStyle())
                .controlSize(.small)
                .help("Allow Global shortcuts to work while SonoKeep is in the background")
            }

            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(palette.tertiaryInk)
                    TextField("Search \(SonoKeepCommandID.assignableCommands.count) commands…", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(SKTokens.bodyFont(textSize))
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(palette.tertiaryInk)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear shortcut search")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
                )
                .frame(minWidth: 160, maxWidth: .infinity)

                Picker("Filter shortcuts", selection: $filterTab) {
                    ForEach(FilterTab.allCases) { tab in
                        if tab == .conflicts && !conflictingIDs.isEmpty {
                            Text(verbatim: "\(String(localized: "Conflicts")) (\(conflictingIDs.count.formatted()))").tag(tab)
                        } else {
                            Text(LocalizedStringKey(tab.rawValue)).tag(tab)
                        }
                    }
                }
                .segmentsOrMenu()
                .controlSize(.small)

                Button("Restore Defaults…") {
                    showRestoreDefaultsAlert = true
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(palette.surface)
    }

    private func conflictBanner(_ conflict: ShortcutConflictPrompt) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(palette.criticalTextColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Shortcut Conflict: \(conflict.proposedCombo.displayString)")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("\(conflict.proposedCombo.displayString) is already assigned to \"\(conflict.existingCommand.title)\" (\(conflict.existingScope.displayName)). Replacing it clears the previous command's shortcut.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
            }

            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") {
                    pendingConflict = nil
                }
                .keyboardShortcut(.cancelAction)
                .controlSize(.small)

                Button("Replace Assignment") {
                    let result = appState.assignShortcut(
                        conflict.proposedCombo,
                        scope: conflict.proposedScope,
                        for: conflict.targetCommand,
                        replaceConflicts: true
                    )
                    if result == .assigned {
                        pendingConflict = nil
                    } else if case .systemRejected = result {
                        pendingConflict = nil
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonFillColor)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(palette.surface)
        .overlay(
            Rectangle()
                .fill(palette.criticalTextColor)
                .frame(width: 3),
            alignment: .leading
        )
    }

    private var tableColumnHeader: some View {
        HStack(spacing: 10) {
            Text("Command")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Shortcut")
                .frame(width: 146, alignment: .leading)
            Text("Scope")
                .frame(width: 96, alignment: .leading)
            Text("")
                .frame(width: 24)
        }
        .font(SKTokens.captionFont(textSize, weight: .semibold))
        .foregroundStyle(palette.secondaryInk)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(palette.surface.opacity(0.65))
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(palette.secondaryInk)
            Text("(\(count))")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(palette.tertiaryInk)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(palette.surface.opacity(0.5))
    }

    private func shortcutRow(for cmd: SonoKeepCommandID) -> some View {
        let assignment = assignments[cmd] ?? ShortcutAssignment(combo: nil, scope: .app)
        let defaultAssignment = cmd.defaultShortcutAssignment ?? ShortcutAssignment(combo: nil, scope: .app)
        let isRecordingThis = (recordingCommand == cmd)
        let isCustomized = (assignment != defaultAssignment)
        let hasConflict = conflictingIDs.contains(cmd)
        let scopeNote = cmd.targetScopeDescription(for: assignment.scope)

        return HStack(alignment: .center, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: cmd.systemImage)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(cmd.title)
                        .font(SKTokens.bodyFont(textSize, weight: .medium))
                        .foregroundStyle(palette.ink)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if !scopeNote.isEmpty {
                        Text(scopeNote)
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 4) {
                Button {
                    if isRecordingThis {
                        stopRecording()
                    } else {
                        startRecording(for: cmd)
                    }
                } label: {
                    HStack(spacing: 5) {
                        if isRecordingThis {
                            Text("Press shortcut…")
                                .font(SKTokens.captionFont(textSize, weight: .medium))
                                .foregroundStyle(palette.accentText)
                        } else if let combo = assignment.combo {
                            Text(combo.displayString)
                                .font(.caption.monospaced().weight(.medium))
                                .foregroundStyle(hasConflict ? palette.criticalTextColor : palette.ink)
                        } else {
                            Text("Record Shortcut")
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(cmd.title) shortcut")
                .accessibilityValue(isRecordingThis ? String(localized: "Press shortcut") : (assignment.combo?.displayString ?? String(localized: "Unassigned")))

                if !isRecordingThis && assignment.combo != nil {
                    Button {
                        appState.clearShortcut(for: cmd)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(palette.tertiaryInk)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Clear shortcut for \(cmd.title)")
                    .accessibilityLabel("Clear shortcut for \(cmd.title)")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(width: 146, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isRecordingThis ? palette.accentSoftFill : palette.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(
                        isRecordingThis
                            ? palette.accent
                            : (hasConflict ? palette.criticalTextColor : palette.hairline),
                        lineWidth: isRecordingThis || hasConflict ? 1.2 : SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                    )
            )

            Menu {
                Button {
                    _ = appState.updateShortcutScope(.app, for: cmd)
                } label: {
                    Label("App Only", systemImage: assignment.scope == .app ? "checkmark" : "macwindow")
                }
                Button {
                    _ = appState.updateShortcutScope(.global, for: cmd)
                } label: {
                    Label(
                        cmd.supportsGlobalShortcut ? "Global (System-Wide)" : "Global (App Only)",
                        systemImage: assignment.scope == .global ? "checkmark" : "globe"
                    )
                }
                .disabled(!cmd.supportsGlobalShortcut)
            } label: {
                HStack(spacing: 4) {
                    if assignment.scope == .global {
                        Image(systemName: "globe")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(palette.accentText)
                    }
                    Text(assignment.scope.displayName)
                        .font(SKTokens.captionFont(textSize, weight: assignment.scope == .global ? .semibold : .regular))
                        .foregroundStyle(assignment.scope == .global ? palette.accentText : palette.secondaryInk)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8.5))
                        .foregroundStyle(palette.tertiaryInk)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .frame(width: 96)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(assignment.scope == .global ? palette.accentSoftFill : palette.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(
                            assignment.scope == .global ? palette.accent.opacity(0.45) : palette.hairline,
                            lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                        )
                )
            }
            .menuStyle(.button).buttonStyle(.plain)
            .menuIndicator(.hidden)
            .frame(width: 96, alignment: .leading)
            .accessibilityLabel("Scope for \(cmd.title)")
            .accessibilityValue(assignment.scope.displayName)

            Group {
                if isCustomized {
                    Button {
                        let outcome = appState.resetShortcutToDefault(for: cmd, replaceConflicts: false)
                        if case .conflict(let existingCmd, let existingScope) = outcome,
                           let def = cmd.defaultShortcutAssignment,
                           let defCombo = def.combo {
                            pendingConflict = ShortcutConflictPrompt(
                                targetCommand: cmd,
                                proposedCombo: defCombo,
                                proposedScope: def.scope,
                                existingCommand: existingCmd,
                                existingScope: existingScope
                            )
                        }
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .buttonStyle(.plain)
                    .help("Reset \(cmd.title) to default")
                    .accessibilityLabel("Reset \(cmd.title) to default")
                } else {
                    Color.clear
                }
            }
            .frame(width: 24, height: 22)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(isRecordingThis ? palette.accentSoftFill.opacity(0.35) : Color.clear)
    }

    private func startRecording(for cmd: SonoKeepCommandID) {
        stopRecording()
        recordingCommand = cmd
        pendingConflict = nil
        appState.shortcutStatusError = nil
        appState.setShortcutRecordingActive(true)

        let settings = NSApp.keyWindow
        let hadSettingsWindow = settings != nil
        let recordingCommandBinding = $recordingCommand
        let pendingConflictBinding = $pendingConflict
        keyMonitorHolder.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak settings, weak keyMonitorHolder, weak appState] event in
            let cancelRecording = {
                keyMonitorHolder?.remove()
                recordingCommandBinding.wrappedValue = nil
                appState?.setShortcutRecordingActive(false)
            }
            // Somebody went on in another window: what is typed there is no shortcut.
            if hadSettingsWindow, settings == nil || event.window !== settings {
                cancelRecording()
                return event
            }
            guard let appState else {
                cancelRecording()
                return event
            }
            let code = UInt32(event.keyCode)
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])

            // Escape cancels recording
            if code == 53 && mods.isEmpty {
                cancelRecording()
                return nil
            }
            // Delete / Forward Delete clears assignment
            if (code == 51 || code == 117) && mods.isEmpty {
                appState.clearShortcut(for: cmd)
                cancelRecording()
                return nil
            }
            // Ignore bare modifier keys
            let modifierOnlyCodes: Set<UInt32> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
            if modifierOnlyCodes.contains(code) {
                return nil
            }

            var bits: UInt32 = 0
            if mods.contains(.command) { bits |= ShortcutKeyCombo.commandBit }
            if mods.contains(.option) { bits |= ShortcutKeyCombo.optionBit }
            if mods.contains(.control) { bits |= ShortcutKeyCombo.controlBit }
            if mods.contains(.shift) { bits |= ShortcutKeyCombo.shiftBit }

            let isFunctionKey = ShortcutKeyCombo.functionKeyCodes.contains(code)
            let currentScope = appState.shortcutAssignment(for: cmd).scope
            if bits == 0 && !isFunctionKey {
                appState.shortcutStatusError = String(localized: "Include at least one modifier key (⌘, ⌥, ⌃, or ⇧) or press a function key (F1 to F12).")
                return nil
            }
            if currentScope == .global && bits == ShortcutKeyCombo.shiftBit && !isFunctionKey {
                appState.shortcutStatusError = String(localized: "Global shortcuts require ⌘, ⌥, or ⌃ (or a function key) so typing in other apps is unaffected.")
                return nil
            }

            let combo = ShortcutKeyCombo(pressedKey: code, modifierBits: bits)
            let outcome = appState.assignShortcut(combo, scope: currentScope, for: cmd, replaceConflicts: false)
            switch outcome {
            case .assigned:
                cancelRecording()
            case .reservedSystem:
                cancelRecording()
            case .conflict(let existingCmd, let existingScope):
                cancelRecording()
                pendingConflictBinding.wrappedValue = ShortcutConflictPrompt(
                    targetCommand: cmd,
                    proposedCombo: combo,
                    proposedScope: currentScope,
                    existingCommand: existingCmd,
                    existingScope: existingScope
                )
            case .systemRejected:
                cancelRecording()
            }
            return nil
        }
    }

    private func stopRecording() {
        keyMonitorHolder.remove()
        recordingCommand = nil
        appState.setShortcutRecordingActive(false)
    }
}
