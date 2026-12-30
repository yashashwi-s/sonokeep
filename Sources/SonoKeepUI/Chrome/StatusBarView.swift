import SwiftUI
import SonoKeepCore

/// Optional 24 pt workspace footer status bar (Studio Pass chrome; each toggle drives an existing free feature).
public struct StatusBarView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    public init() {}

    private struct StatsRefreshKey: Equatable {
        let selectionRevision: Int
        let destination: SidebarDestination
        let searchQuery: String
        let displayedRevision: Int
        let virtualizedRevision: Int
        let libraryRevision: Int
        let hasFilters: Bool
        let metadataPivotCount: Int
        let extraFacetSelectionCount: Int
    }

    private var statsRefreshKey: StatsRefreshKey {
        StatsRefreshKey(
            selectionRevision: appState.selectionRevision,
            destination: appState.destination,
            searchQuery: appState.searchQuery,
            displayedRevision: appState.displayedTracksRevision,
            virtualizedRevision: appState.virtualizedQueryRevision,
            libraryRevision: appState.libraryDataRevision,
            hasFilters: appState.hasActiveTrackFilters,
            metadataPivotCount: appState.metadataPivotFilters.count,
            extraFacetSelectionCount: appState.extraFacetSelections.values.reduce(0) { $0 + $1.count }
        )
    }

    public var body: some View {
        GeometryReader { geo in
            // Blueprint A4 strict collapse order:
            // 1. Drop file size first (< 1020 pt)
            // 2. Drop filter details second (< 880 pt)
            // 3. Collapse secondary switches into More third (< 760 pt)
            let showFileSize = geo.size.width >= 1020
            let showFilterDetails = geo.size.width >= 880
            let collapseSwitches = geo.size.width < 760
            VStack(spacing: 0) {
                Rectangle()
                    .fill(palette.hairline)
                    .frame(height: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))

                HStack(spacing: 10) {
                    // Leading: Cached single-scope selection / filtered / library totals (zero body scans)
                    Text(scopeSummary(includeSize: showFileSize))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 8)

                    // Center: Active filter summary when applicable (collapses after file size, before switches)
                    if showFilterDetails, let filterText = activeFilterSummary {
                        HStack(spacing: 5) {
                            Image(systemName: "line.3.horizontal.decrease")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(palette.accentText)
                            Text(filterText)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(palette.ink)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Button {
                                clearActiveFilters()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(palette.secondaryInk)
                            }
                            .buttonStyle(.plain)
                            .help("Clear Active Filter")
                            .accessibilityLabel("Clear active filter")
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(palette.accentSoftFill, in: Capsule())
                        .frame(maxWidth: 260)

                        Spacer(minLength: 8)
                    }

                    // Trailing: Compact free-feature switches
                    HStack(spacing: 8) {
                        statusToggleButton(
                            symbol: "sidebar.leading",
                            label: nil,
                            active: appState.studioSidebar && !appState.isInNowPlaying,
                            help: appState.isInNowPlaying ? String(localized: "Sidebar unavailable in Now Playing") : String(localized: "Toggle Sidebar"),
                            accessibilityLabel: String(localized: "Toggle Sidebar")
                        ) {
                            appState.editDetails { $0.sidebar.toggle() }
                        }
                        .disabled(appState.isInNowPlaying)
                        .opacity(appState.isInNowPlaying ? 0.45 : 1.0)

                        if !collapseSwitches {
                            statusToggleButton(
                                symbol: "infinity",
                                label: String(localized: "Auto-DJ"),
                                active: appState.isAutoDJActive,
                                help: appState.isAutoDJActive ? String(localized: "Auto-DJ Active (click to configure)") : String(localized: "Open Auto-DJ & Queue"),
                                accessibilityLabel: String(localized: "Auto-DJ and Queue"),
                                accessibilityValue: appState.isAutoDJActive ? String(localized: "Active") : String(localized: "Inactive"),
                                accessibilityHint: String(localized: "Opens Queue and Auto-DJ controls")
                            ) {
                                appState.navigate(to: .playQueue)
                            }

                            statusToggleButton(
                                symbol: "waveform.path",
                                label: replayGainShortLabel,
                                active: appState.preferences.replayGain.mode != .off,
                                help: String(localized: "Cycle ReplayGain Mode")
                            ) {
                                cycleReplayGain()
                            }

                            statusToggleButton(
                                symbol: "slider.vertical.3",
                                label: "EQ",
                                active: appState.isEQEnabled,
                                help: appState.isEQEnabled ? String(localized: "Disable Equalizer") : String(localized: "Enable Equalizer")
                            ) {
                                appState.setEQEnabled(!appState.isEQEnabled)
                            }
                        } else {
                            Menu {
                                Button(appState.isAutoDJActive ? "Auto-DJ: Active (Open)" : "Open Auto-DJ & Queue") {
                                    appState.navigate(to: .playQueue)
                                }
                                Button("ReplayGain: \(replayGainShortLabel) (Cycle)") {
                                    cycleReplayGain()
                                }
                                Button(appState.isEQEnabled ? "Disable Equalizer" : "Enable Equalizer") {
                                    appState.setEQEnabled(!appState.isEQEnabled)
                                }
                                if activeFilterSummary != nil {
                                    Divider()
                                    Button("Clear Active Filter") { clearActiveFilters() }
                                }
                            } label: {
                                Label("More", systemImage: "ellipsis.circle")
                                    .labelStyle(.iconOnly)
                                    .font(.caption2)
                                    .foregroundStyle(palette.secondaryInk)
                            }
                            .menuStyle(.button).buttonStyle(.plain)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help("Status Bar Controls")
                            .accessibilityLabel("More status bar controls")
                        }

                        statusToggleButton(
                            symbol: "sidebar.trailing",
                            label: nil,
                            active: !appState.studioWorkspace.rightPanelSlots.isEmpty,
                            help: String(localized: "Toggle Right Panel (⌥⌘I)"),
                            accessibilityLabel: String(localized: "Toggle Right Panel")
                        ) {
                            appState.toggleStudioRightPanel()
                        }
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 23)
            }
            .frame(width: geo.size.width, height: 24)
            .background(palette.surface)
        }
        .frame(height: 24)
        .onAppear {
            appState.refreshStatusBarStats()
        }
        .onChange(of: statsRefreshKey) { _, _ in
            appState.refreshStatusBarStats()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Status Bar")
    }

    private func statusToggleButton(
        symbol: String,
        label: String?,
        active: Bool,
        help: String,
        accessibilityLabel: String? = nil,
        accessibilityValue: String? = nil,
        accessibilityHint: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: active ? .semibold : .regular))
                if let label {
                    Text(label)
                        .font(.caption2.weight(active ? .semibold : .regular))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(active ? palette.accentText : palette.secondaryInk)
            .padding(.horizontal, label == nil ? 3 : 5)
            .padding(.vertical, 2)
            .background(active ? palette.accentSoftFill : .clear, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(accessibilityLabel ?? label ?? help)
        .accessibilityValue(accessibilityValue ?? (active ? String(localized: "On") : String(localized: "Off")))
        .accessibilityHint(accessibilityHint ?? "")
    }

    private var replayGainShortLabel: String {
        switch appState.preferences.replayGain.mode {
        case .off: return String(localized: "RG Off")
        case .track: return String(localized: "RG Track")
        case .album: return String(localized: "RG Album")
        case .auto: return String(localized: "RG Auto")
        }
    }

    private func cycleReplayGain() {
        let all = ReplayGainMode.allCases
        let current = appState.preferences.replayGain.mode
        let nextIdx = ((all.firstIndex(of: current) ?? 0) + 1) % all.count
        var settings = appState.preferences.replayGain
        settings.mode = all[nextIdx]
        appState.updateReplayGainSettings(settings)
    }

    private func scopeSummary(includeSize: Bool) -> String {
        let stats = appState.statusBarStats
        var parts: [String] = []
        switch stats.scope {
        case .selection:
            parts.append(stats.count == 1 ? String(localized: "1 selected") : String(localized: "\(stats.count.formatted()) selected"))
        case .filtered:
            parts.append(String(localized: "\(stats.count) of \(stats.totalLibraryCount) tracks"))
        case .library:
            parts.append(countText(stats.count, "track"))
        }
        if let formattedDur = formatDuration(stats.durationSeconds) {
            parts.append(formattedDur)
        }
        if includeSize && stats.totalBytes > 0 {
            parts.append(fileSizeText(stats.totalBytes))
        }
        return parts.joined(separator: " · ")
    }

    private var activeFilterSummary: String? {
        var bits: [String] = []
        let query = appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty { bits.append(String(localized: "Search · \(query)")) }
        for pivot in appState.metadataPivotFilters {
            bits.append(pivot.chipLabel)
        }
        for (field, values) in appState.columnBrowserSelections where !values.isEmpty {
            let preview = values.sorted().prefix(2).map(ActiveFilterRules.shownValue).joined(separator: ", ")
            bits.append("\(field.displayName) · \(preview)")
        }
        for (key, values) in appState.extraFacetSelections where !values.isEmpty {
            let preview = values.sorted().prefix(2).map(ActiveFilterRules.shownValue).joined(separator: ", ")
            bits.append("\(ActiveFilterRules.name(ofExtra: key, virtualTags: appState.virtualTags)) · \(preview)")
        }
        if appState.focusFilter.isActive {
            bits.append(String(localized: "Filter bar active"))
        }
        guard !bits.isEmpty else { return nil }
        return bits.prefix(2).joined(separator: " · ")
    }

    private func clearActiveFilters() {
        let wasSuppressed = appState.suppressDisplayedTracksRecompute
        appState.suppressDisplayedTracksRecompute = true
        if !appState.searchQuery.isEmpty { appState.searchQuery = "" }
        appState.clearColumnBrowserSelections()
        if !appState.metadataPivotFilters.isEmpty {
            appState.clearAllMetadataPivotFilters()
        }
        if appState.focusFilter.isActive {
            appState.clearFocusFilter()
        }
        appState.suppressDisplayedTracksRecompute = wasSuppressed
        appState.recomputeDisplayedTracks()
    }

    private func formatDuration(_ seconds: Double) -> String? {
        guard seconds > 0 else { return nil }
        let total = Int(clamped: seconds.rounded())
        if total < 60 { return String(localized: "<1 min") }
        return total >= 3600 ? shortTimeText(seconds.rounded()) : String(localized: "\(total / 60) min")
    }
}
