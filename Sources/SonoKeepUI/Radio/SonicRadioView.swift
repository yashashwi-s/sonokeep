import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepAudio

// MARK: - Radio Mode Presentation Helper

/// Transparent presentation model for the Radio header mode badge and popover (Opus Spec §6).
public struct SonicRadioModePresentation: Equatable, Sendable {
    public let mode: RadioMode
    public let badgeText: String
    public let popoverLine1: String
    public let popoverLine2: String
    public let isSonicActive: Bool
    public let showsAnalyzeAction: Bool

    public init(mode: RadioMode) {
        self.mode = mode
        self.badgeText = mode.badgeText
        self.isSonicActive = mode.isSonic

        switch mode {
        case .sonic(let analyzed, let total):
            let formattedAnalyzed = Self.formatCount(analyzed)
            let formattedTotal = Self.formatCount(total)
            self.popoverLine1 = String(localized: "Matching tracks on this Mac with on-device audio fingerprints (\(formattedAnalyzed) of \(formattedTotal) analyzed).")
            self.popoverLine2 = String(localized: "Transitions follow timbre, energy, and tempo, all without the internet.")
            self.showsAnalyzeAction = analyzed < total
        case .metadata(let reason, let analyzed, let total):
            let formattedAnalyzed = Self.formatCount(analyzed)
            let formattedTotal = Self.formatCount(total)
            switch reason {
            case .libraryUnderThreshold:
                self.popoverLine1 = String(localized: "Using genre, era, artist, composer, and rating affinity for your \(formattedTotal)-track library.")
                self.popoverLine2 = String(localized: "Radio chooses by sound once 10,000 tracks are analyzed.")
                self.showsAnalyzeAction = true
            case .insufficientVectors:
                self.popoverLine1 = String(localized: "Using metadata affinity while on-device Sonic analysis runs (\(formattedAnalyzed) of \(formattedTotal) tracks analyzed).")
                self.popoverLine2 = String(localized: "Analyze your library so that Radio can choose by sound.")
                self.showsAnalyzeAction = true
            case .presetIsMetadataDriven:
                self.popoverLine1 = String(localized: "Curated directly from your local play history, ratings, and listening dates.")
                self.popoverLine2 = String(localized: "No seed track is needed for this station.")
                self.showsAnalyzeAction = analyzed < total
            }
        }
    }

    public static func resolve(
        totalLibraryCount: Int,
        analyzedVectorsCount: Int,
        preset: RadioPreset,
        seedHasVector: Bool,
        service: SonicRadioService = SonicRadioService()
    ) -> SonicRadioModePresentation {
        let mode = service.resolveMode(
            totalLibraryCount: totalLibraryCount,
            analyzedVectorsCount: analyzedVectorsCount,
            preset: preset,
            seedHasVector: seedHasVector
        )
        return SonicRadioModePresentation(mode: mode)
    }

    private static func formatCount(_ count: Int) -> String {
        count.formatted()
    }
}

// MARK: - SonicRadioView (Opus Spec §6; absorbs Auto-DJ & Mixes)

public struct SonicRadioView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public var initialSeedTrack: Track?
    public var initialPreset: RadioPreset
    public var onAnalyzeLibrary: (() -> Void)?

    @State private var selectedPreset: RadioPreset
    @State private var discovery: RadioDiscoveryLevel = .balanced
    @State private var seedTrack: Track?
    /// The cross was clicked. Without this, the song that plays or is selected took the empty place at once.
    @State private var isSeedCleared = false
    @State private var queueItems: [SonicRadioQueueItem] = []
    @State private var selectedQueueTrackID: UUID?
    @State private var dislikedByPreset: [RadioPreset: Set<UUID>] = [:]
    @State private var vectorsByTrackID: [UUID: SonicFeatureVector] = [:]
    /// Whether `vectorsByTrackID` holds everything that has been analyzed so far.
    @State private var hasLoadedAnalysis = false
    @State private var resolvedMode: RadioMode = .metadata(reason: .libraryUnderThreshold, analyzedCount: 0, totalLibraryCount: 0)

    @State private var isDropTargeted: Bool = false
    @State private var showModePopover: Bool = false
    @State private var showSeedPickerPopover: Bool = false
    @State private var seedPickerQuery: String = ""

    @State private var isGenerating: Bool = false
    @State private var generationNonce: UInt64 = 1

    private let radioService = SonicRadioService()

    public init(
        initialSeedTrack: Track? = nil,
        initialPreset: RadioPreset = .sonicMix,
        onAnalyzeLibrary: (() -> Void)? = nil
    ) {
        self.initialSeedTrack = initialSeedTrack
        self.initialPreset = initialPreset
        self.onAnalyzeLibrary = onAnalyzeLibrary
        _selectedPreset = State(initialValue: initialPreset)
        _seedTrack = State(initialValue: initialSeedTrack)
    }

    private var hairline: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    private var totalLibraryCount: Int {
        max(appState.libraryStats.totalTracks, appState.allTracks.count)
    }

    private var presetRequiresSeed: Bool {
        selectedPreset == .sonicMix || selectedPreset == .similarArtists
    }

    private var modePresentation: SonicRadioModePresentation {
        SonicRadioModePresentation(mode: resolvedMode)
    }

    private var generationKey: String {
        "\(selectedPreset.rawValue)|\(discovery.rawValue)|\(seedTrack?.id.uuidString ?? "none")|\(appState.allTracks.count)|\(generationNonce)"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            radioWorkspaceSwitcherBar.heightOfItsOwn()
            Divider().overlay(palette.hairline)

            switch appState.radioWorkspaceMode {
            // The bar above answers the click, the chosen part follows in the next frame.
            case .mixer:
                LaterSection(turn: 1, fills: true) {
                    WeightedPlaylistMixerView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            case .discover:
                LaterSection(turn: 1, fills: true) {
                    Wave6DiscoveryLabView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            case .liveRadio:
                LaterSection(turn: 1, fills: true) {
                    InternetRadioTunerView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            case .seed:
                LaterSection(turn: 1, fills: true) {
                    VStack(alignment: .leading, spacing: 0) {
                        headerBar.heightOfItsOwn()
                        Divider().overlay(palette.hairline)

                        stationControls.heightOfItsOwn()

                        Divider().overlay(palette.hairline)

                        queueSection
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.background)
        .onAppear {
            bootstrapSeedIfNeeded()
        }
        .task(id: generationKey) {
            guard appState.radioWorkspaceMode == .seed else { return }
            bootstrapSeedIfNeeded()
            await runModeAndQueueRefresh()
        }
        // Opened with another part of the page, nothing was put together yet.
        .onChange(of: appState.radioWorkspaceMode) { _, mode in
            if mode == .seed, queueItems.isEmpty { refreshModeAndQueue() }
        }
        // "Start Radio from Selection" while this page is open.
        .onReceive(appState.$activeRadioSeedTrack.dropFirst()) { seed in
            if let seed { seedTrack = seed }
        }
        // The song and the analysis are those of the library before.
        .onChange(of: appState.activeLibraryGeneration) { _, _ in
            appState.activeRadioSeedTrack = nil
            seedTrack = nil
            isSeedCleared = false
            queueItems = []
            hasLoadedAnalysis = false
            refreshModeAndQueue()
        }
        .onChange(of: appState.isAnalyzingSonicLibrary) { _, isAnalyzing in
            guard !isAnalyzing else { return }
            hasLoadedAnalysis = false
            refreshModeAndQueue()
        }
        .onReceive(NotificationCenter.default.publisher(for: .commandPaletteRadioNotThis)) { note in
            guard note.isMeant(for: appState) else { return }
            guard appState.radioWorkspaceMode == .seed else { return }
            if let selID = selectedQueueTrackID ?? queueItems.first?.track.id,
               let item = queueItems.first(where: { $0.track.id == selID }) {
                dismissQueueItem(item)
            }
        }
    }

    // The parts are not private, so that ZZZPagePartsTests can measure them one by one.
    var radioWorkspaceSwitcherBar: some View {
        HStack(spacing: SKTokens.space12) {
            Picker("Radio Mode", selection: $appState.radioWorkspaceMode) {
                ForEach(RadioWorkspaceMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .segmentsOrMenu()
            .controlSize(.small)
            .accessibilityLabel("Radio workspace mode")

            Spacer(minLength: SKTokens.space8)

            AutoDJHeaderControl()
        }
        .padding(.horizontal, SKTokens.space24)
        .padding(.vertical, 10)
        .background(palette.surface)
    }

    private var stationControls: some View {
        VStack(alignment: .leading, spacing: SKTokens.space16) {
            stationTilesRow
            discoveryAndActionsBar
        }
        .padding(.horizontal, SKTokens.space24)
        .padding(.top, SKTokens.space16)
        .padding(.bottom, SKTokens.space12)
    }

    // MARK: - Header (Seed Drop Slot + Transparent Mode Badge)

    var headerBar: some View {
        HStack(alignment: .center, spacing: SKTokens.space16) {
            seedDropSlot

            Spacer(minLength: SKTokens.space12)

            modeBadgeButton
        }
        .padding(.horizontal, SKTokens.space24)
        .padding(.vertical, SKTokens.space16)
        .background(palette.surface)
    }

    var seedDropSlot: some View {
        HStack(spacing: SKTokens.space12) {
            if let seed = seedTrack {
                CachedArtworkView(
                    hash: seed.artworkHash,
                    fallbackPath: seed.filePath,
                    size: 44,
                    cornerRadius: SKTokens.artworkRadius
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text("SEED TRACK")
                        .font(SKTokens.monoCaption(textSize, weight: .semibold))
                        .foregroundStyle(palette.tertiaryInk)
                    Text(seed.displayTitle)
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Text(verbatim: "\(seed.artistDisplay.isEmpty ? String(localized: "Unknown Artist") : seed.artistDisplay) · \(seed.formatBadge)")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                        .fill(palette.background)
                        .frame(width: 44, height: 44)
                        .overlay(
                            RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                                .strokeBorder(
                                    isDropTargeted ? palette.accent : palette.hairline,
                                    style: StrokeStyle(lineWidth: isDropTargeted ? 1.5 : hairline, dash: [4, 3])
                                )
                        )
                    Image(systemName: "waveform")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(isDropTargeted ? palette.accent : palette.tertiaryInk)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("SEED TRACK")
                        .font(SKTokens.monoCaption(textSize, weight: .semibold))
                        .foregroundStyle(palette.tertiaryInk)
                    Text(isDropTargeted ? "Drop track to seed station" : "Drop a track here or pick one")
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: SKTokens.space8) {
                Button {
                    showSeedPickerPopover.toggle()
                } label: {
                    Text(seedTrack == nil ? "Pick Track…" : "Change…")
                        .font(SKTokens.captionFont(textSize, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .frame(minHeight: 24)
                .popover(isPresented: $showSeedPickerPopover, arrowEdge: .bottom) {
                    seedPickerPopoverContent
                        .skThemedPresentation(appState: appState)
                }

                if let current = appState.currentTrack, current.id != seedTrack?.id {
                    Button("Use Playing") {
                        seedTrack = current
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(minHeight: 24)
                    .help("Seed radio from the currently playing track")
                }

                if seedTrack != nil {
                    Button {
                        isSeedCleared = true
                        seedTrack = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.secondaryInk)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear seed track")
                }
            }
        }
        .padding(.horizontal, SKTokens.space12)
        .padding(.vertical, SKTokens.space8)
        .background(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .fill(isDropTargeted ? palette.accent.opacity(0.08) : palette.background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .stroke(isDropTargeted ? palette.accent : palette.hairline, lineWidth: isDropTargeted ? 1.5 : hairline)
        )
        .onDrop(of: [.sonoKeepTrackID, .fileURL, .utf8PlainText], isTargeted: $isDropTargeted) { providers in
            handleSeedDrop(providers: providers)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(seedTrack.map { "Seed track: \($0.displayTitle) by \($0.artistDisplay)" } ?? "Seed track slot, empty")
        .accessibilityHint("Drop a track here or pick one to start a station")
    }

    private var seedPickerPopoverContent: some View {
        VStack(alignment: .leading, spacing: SKTokens.space8) {
            Text("Choose Seed Track")
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)

            TextField("Search title, artist, or album…", text: $seedPickerQuery)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)

            FoundSongs(query: seedPickerQuery, limit: 40) { found in
                let matches = found ?? []
                if found == nil {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, minHeight: 60)
                } else if matches.isEmpty {
                    Text("No tracks match your search.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                        .padding(.vertical, SKTokens.space12)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(matches) { track in
                                Button {
                                    seedTrack = track
                                    showSeedPickerPopover = false
                                } label: {
                                    HStack(spacing: SKTokens.space8) {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(track.displayTitle)
                                                .font(SKTokens.captionFont(textSize, weight: .medium))
                                                .foregroundStyle(palette.ink)
                                                .lineLimit(1)
                                            Text(track.artistDisplay.isEmpty ? track.album : track.artistDisplay)
                                                .font(SKTokens.captionFont(textSize))
                                                .foregroundStyle(palette.secondaryInk)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        if seedTrack?.id == track.id {
                                            Image(systemName: "checkmark")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(palette.accent)
                                        }
                                    }
                                    .padding(.horizontal, SKTokens.space8)
                                    .padding(.vertical, SKTokens.space4)
                                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 240)
                }
            }
        }
        .padding(SKTokens.space12)
        .frame(width: 320)
    }

    var modeBadgeButton: some View {
        let info = modePresentation
        return Button {
            showModePopover.toggle()
        } label: {
            HStack(spacing: SKTokens.space8) {
                Circle()
                    .fill(info.isSonicActive ? palette.accent : palette.tertiaryInk)
                    .frame(width: 6, height: 6)
                Text(info.badgeText)
                    .font(SKTokens.monoCaption(textSize, weight: .medium))
                    .foregroundStyle(info.isSonicActive ? palette.ink : palette.secondaryInk)
                    .monospacedDigit()
                Image(systemName: "info.circle")
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryInk)
            }
            .padding(.horizontal, SKTokens.space12)
            .padding(.vertical, 6)
            .frame(minHeight: 28)
            .background(
                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                    .fill(palette.background)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                    .stroke(palette.hairline, lineWidth: hairline)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Radio engine mode: \(info.badgeText)")
        .accessibilityHint("Click to view engine details and library analysis options")
        .popover(isPresented: $showModePopover, arrowEdge: .bottom) {
            modePopoverContent(info)
                .skThemedPresentation(appState: appState)
        }
    }

    private func modePopoverContent(_ info: SonicRadioModePresentation) -> some View {
        VStack(alignment: .leading, spacing: SKTokens.space12) {
            Text(info.isSonicActive ? "On-Device Sonic Radio" : "Metadata Radio")
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)

            VStack(alignment: .leading, spacing: SKTokens.space4) {
                Text(info.popoverLine1)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                Text(info.popoverLine2)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if appState.isAnalyzingSonicLibrary {
                let completed = appState.sonicAnalysisCompleted
                let total = appState.sonicAnalysisTotal
                VStack(alignment: .leading, spacing: SKTokens.space4) {
                    ProgressView(value: Double(completed), total: Double(max(1, total)))
                        .tint(palette.accent)
                    HStack {
                        Text("Analyzing \(completed) of \(countText(total, "track"))…")
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .monospacedDigit()
                        Spacer()
                        Button("Stop") {
                            appState.cancelSonicLibraryAnalysis()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            } else if info.showsAnalyzeAction {
                HStack {
                    Button("Analyze Library") {
                        startLibrarySonicAnalysis()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(minHeight: 24)
                    Spacer()
                }
            }
        }
        .padding(SKTokens.space16)
        .frame(width: 320)
    }

    // MARK: - Station Tiles (4 tiles in a row, 160pt wide, hairline card, two-word subtitle)

    var stationTilesRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: SKTokens.space12) {
                ForEach(RadioPreset.allCases, id: \.self) { preset in
                    stationTile(for: preset)
                }
            }
            .padding(.vertical, 1)
        }
    }

    private func stationTile(for preset: RadioPreset) -> some View {
        let isSelected = selectedPreset == preset
        let isMetadataFallback = (preset == .sonicMix && !modePresentation.isSonicActive)
        let resolvedTitle = isMetadataFallback ? String(localized: "Metadata Mix") : preset.displayName
        let resolvedSubtitle = isMetadataFallback ? String(localized: "Library flow") : preset.subtitle
        return Button {
            withAnimation(SKTokens.standardAnimation(reduceMotion: reduceMotion)) {
                selectedPreset = preset
            }
        } label: {
            VStack(alignment: .leading, spacing: SKTokens.space4) {
                Rectangle()
                    .fill(isSelected ? palette.accent : Color.clear)
                    .frame(height: 2)

                VStack(alignment: .leading, spacing: 2) {
                    Text(resolvedTitle)
                        .font(SKTokens.bodyFont(textSize, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? palette.ink : palette.secondaryInk)
                        .lineLimit(1)
                    Text(resolvedSubtitle)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                        .lineLimit(1)
                }
                .padding(.horizontal, SKTokens.space12)
                .padding(.top, SKTokens.space8)
                .padding(.bottom, SKTokens.space12)
                .frame(minWidth: 160, alignment: .leading)
            }
            .fixedSize(horizontal: true, vertical: false)
            .background(palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                    .stroke(isSelected ? palette.ink.opacity(0.30) : palette.hairline, lineWidth: hairline)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(stationTooltip(for: preset))
        .accessibilityLabel("\(resolvedTitle), \(resolvedSubtitle)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private func stationTooltip(for preset: RadioPreset) -> String {
        switch preset {
        case .sonicMix:
            return String(localized: "Build a continuous station from your seed track.")
        case .similarArtists:
            return String(localized: "Blend tracks from your seed artist and adjacent catalog artists.")
        case .forgottenFavorites:
            return String(localized: "Loved, rated 4 stars or more, or played at least 10 times, and not heard for half a year.")
        case .neverPlayed:
            return String(localized: "Unheard tracks from your library, no seed required.")
        }
    }

    // MARK: - Discovery Segmented Control & Queue Actions

    var discoveryAndActionsBar: some View {
        HStack(spacing: SKTokens.space16) {
            HStack(spacing: SKTokens.space8) {
                Text("Discovery")
                    .font(SKTokens.captionFont(textSize, weight: .medium))
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                Picker("Discovery", selection: $discovery) {
                    ForEach(RadioDiscoveryLevel.allCases, id: \.self) { level in
                        Text(level.displayName).tag(level)
                    }
                }
                .segmentsOrMenu()
                .disabled(!presetRequiresSeed)
            }

            Spacer()

            if !queueItems.isEmpty {
                Text(countText(queueItems.count, "track"))
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.tertiaryInk)
                    .monospacedDigit()
            }

            Button("Refresh") {
                generationNonce &+= 1
                refreshModeAndQueue()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .frame(minHeight: 24)
            .disabled(presetRequiresSeed && seedTrack == nil)

            if !queueItems.isEmpty {
                Button("Add to Queue") {
                    let tracks = queueItems.map(\.track)
                    guard !tracks.isEmpty else { return }
                    appState.appendToQueue(tracks)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .frame(minHeight: 24)

                // One primary button per view (Opus Spec §12.3)
                Button("Play Station") {
                    playStation(startingAt: 0)
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.small)
                .frame(minHeight: 24)
            }
        }
    }

    // MARK: - Generated Queue List & Empty State

    @ViewBuilder
    var queueSection: some View {
        if presetRequiresSeed && seedTrack == nil {
            VStack(spacing: SKTokens.space12) {
                Spacer()
                Text("Pick any track to start a station.")
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel("Pick any track to start a station. Never Played and Forgotten Favorites work without a seed.")
        } else if isGenerating && queueItems.isEmpty {
            VStack(spacing: SKTokens.space12) {
                Spacer()
                ProgressView()
                    .controlSize(.small)
                Text("Building station…")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if queueItems.isEmpty {
            VStack(spacing: SKTokens.space12) {
                Spacer()
                Text("No matching tracks available for this station yet.")
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                // Hidden shortcut button for Cmd+Delete "Not this" on selected row
                Button("Not this") {
                    if let selID = selectedQueueTrackID ?? queueItems.first?.track.id,
                       let item = queueItems.first(where: { $0.track.id == selID }) {
                        dismissQueueItem(item)
                    }
                }
                .keyboardShortcut(.delete, modifiers: [.command])
                .frame(width: 0, height: 0)
                .opacity(0.001)
                .accessibilityHidden(true)

                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(queueItems.enumerated()), id: \.element.id) { index, item in
                            queueRow(item: item, index: index)
                            Divider().overlay(palette.hairline)
                        }
                    }
                }
            }
        }
    }

    private func queueRow(item: SonicRadioQueueItem, index: Int) -> some View {
        let isSelected = selectedQueueTrackID == item.track.id
        let isCurrentlyPlaying = appState.currentTrack?.id == item.track.id

        return HStack(spacing: SKTokens.space12) {
            Text(String(format: "%02d", index + 1))
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(isCurrentlyPlaying ? palette.accent : palette.tertiaryInk)
                .monospacedDigit()
                .frame(width: 24, alignment: .trailing)

            CachedArtworkView(
                hash: item.track.artworkHash,
                fallbackPath: item.track.filePath,
                size: 34,
                cornerRadius: SKTokens.artworkRadius
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(item.track.displayTitle)
                    .font(SKTokens.bodyFont(textSize, weight: isCurrentlyPlaying ? .semibold : .medium))
                    .foregroundStyle(isCurrentlyPlaying ? palette.accent : palette.ink)
                    .lineLimit(1)

                HStack(spacing: SKTokens.space8) {
                    Text(item.track.artistDisplay.isEmpty ? String(localized: "Unknown Artist") : item.track.artistDisplay)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)

                    if !item.track.album.isEmpty {
                        Text("·")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.tertiaryInk)
                        Text(item.track.album)
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                    }
                }

                // Required tertiary "why" caption (Opus Spec §6)
                Text(item.reason)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
                    .lineLimit(1)
            }

            Spacer(minLength: SKTokens.space12)

            Text(WorkbenchFormatters.duration(item.track.effectiveDurationSeconds))
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(palette.secondaryInk)
                .monospacedDigit()

            Button {
                playStation(startingAt: index)
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .frame(width: 26, height: 24)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                            .stroke(palette.hairline, lineWidth: hairline)
                    )
            }
            .buttonStyle(.plain)
            .help("Play from this track")
            .accessibilityLabel("Play \(item.track.displayTitle)")

            Button {
                dismissQueueItem(item)
            } label: {
                Text("Not this")
                    .font(SKTokens.captionFont(textSize))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .frame(minHeight: 24)
            .help("Skip and down-weight this track for \(selectedPreset.displayName) (Cmd+Delete)")
            .accessibilityLabel("Not this: skip and down-weight \(item.track.displayTitle)")
        }
        .padding(.horizontal, SKTokens.space24)
        .padding(.vertical, SKTokens.space8)
        .background(isSelected ? palette.accentSoftFill : Color.clear)
        .contentShape(Rectangle())
        .focusable()
        .onKeyPressIfAvailable(.return) {
            selectedQueueTrackID = item.track.id
            playStation(startingAt: index)
            return .handled
        }
        .onTapGesture {
            selectedQueueTrackID = item.track.id
            if NSApp.currentEvent?.clickCount == 2 {
                playStation(startingAt: index)
            }
        }
    }

    // MARK: - Actions & Background Queue Generation

    private func bootstrapSeedIfNeeded() {
        if seedTrack == nil, !isSeedCleared {
            if let initial = initialSeedTrack {
                seedTrack = initial
            } else if let selected = appState.selectedTracks.first {
                seedTrack = selected
            } else if let playing = appState.currentTrack {
                seedTrack = playing
            }
        }
    }

    private func playStation(startingAt index: Int) {
        let tracks = queueItems.map(\.track)
        guard !tracks.isEmpty, index >= 0, index < tracks.count else { return }
        Task {
            await appState.playTracks(tracks, startAt: index)
        }
    }

    private func dismissQueueItem(_ item: SonicRadioQueueItem) {
        var set = dislikedByPreset[selectedPreset, default: []]
        set.insert(item.track.id)
        dislikedByPreset[selectedPreset] = set

        queueItems.removeAll { $0.track.id == item.track.id }
        if selectedQueueTrackID == item.track.id {
            selectedQueueTrackID = queueItems.first?.track.id
        }

        // If the dismissed track is currently playing, advance playback
        if appState.currentTrack?.id == item.track.id {
            Task { await appState.nextTrack() }
        }

        // VoiceOver announcement
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: String(localized: "Skipped and down-weighted \(item.track.displayTitle)"),
                .priority: NSAccessibilityPriorityLevel.medium.rawValue
            ]
        )

        refreshModeAndQueue()
    }

    private func refreshModeAndQueue() {
        generationNonce &+= 1
    }

    private func runModeAndQueueRefresh() async {
        let preset = selectedPreset
        let disc = discovery
        let seed = seedTrack
        let allSongs = appState.allTracks
        let totalCount = totalLibraryCount
        let disliked = dislikedByPreset[preset] ?? []
        let recent = Set(appState.playHistory.prefix(15).map(\.trackID))
        let nonce = generationNonce
        let service = radioService
        let database = appState.database

        isGenerating = true
        // Replaced by a newer one, this one says nothing about the station that is being built.
        defer { if !Task.isCancelled { self.isGenerating = false } }
        let library = await Task.detached(priority: .userInitiated) { allSongs.filter { !$0.isSkippedInAutomation } }.value
        guard !Task.isCancelled else { return }

        if !hasLoadedAnalysis {
            let loaded = await Task.detached(priority: .userInitiated) {
                let known = Set(library.lazy.map(\.id))
                let records = (try? await database.fetchAllSonicFeatures()) ?? [:]
                return records.compactMapValues { record in
                    guard known.contains(record.trackID), let vector = SonicFeatureVector(bytes: record.vector), vector.isNonZero else { return nil }
                    return vector
                } as [UUID: SonicFeatureVector]
            }.value
            guard !Task.isCancelled else { return }
            vectorsByTrackID = loaded
            hasLoadedAnalysis = true
        }
        let vectors = vectorsByTrackID
        let seedHasVec = seed.map { vectors[$0.id] != nil } ?? false

        let result = await Task.detached(priority: .userInitiated) {
            let resolved = service.resolveMode(
                totalLibraryCount: totalCount,
                analyzedVectorsCount: vectors.count,
                preset: preset,
                seedHasVector: seedHasVec
            )
            let generated = service.generateQueue(
                preset: preset,
                seedTrack: seed,
                library: library,
                vectorsByTrackID: vectors,
                count: 25,
                discovery: disc,
                recentHistoryTrackIDs: recent,
                dislikedTrackIDs: disliked,
                randomSeed: nonce
            )
            return (resolved, generated.items)
        }.value

        guard !Task.isCancelled else { return }
        self.resolvedMode = result.0
        self.queueItems = result.1
        if let currentSel = self.selectedQueueTrackID,
           !result.1.contains(where: { $0.track.id == currentSel }) {
            self.selectedQueueTrackID = result.1.first?.track.id
        }
    }

    private func startLibrarySonicAnalysis() {
        if let onAnalyzeLibrary {
            onAnalyzeLibrary()
            return
        }
        // P1-16: Delegate Sonic library analysis to AppState so it survives navigating away without duplicating or orphaning work.
        appState.startSonicLibraryAnalysis()
    }

    // MARK: - Seed Track Drag-and-Drop

    private func handleSeedDrop(providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        let tracksSnapshot = appState.allTracks

        Task {
            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(UTType.sonoKeepTrackID.identifier),
                   let str = await loadDroppedString(from: provider, typeID: UTType.sonoKeepTrackID.identifier),
                   let uuid = UUID(uuidString: str.trimmingCharacters(in: .whitespacesAndNewlines)),
                   let match = appState.tracksByID[uuid] ?? tracksSnapshot.first(where: { $0.id == uuid }) {
                    await MainActor.run { self.seedTrack = match }
                    return
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier),
                   let str = await loadDroppedString(from: provider, typeID: UTType.utf8PlainText.identifier) {
                    let firstLine = str.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if let uuid = UUID(uuidString: firstLine),
                       let match = appState.tracksByID[uuid] ?? tracksSnapshot.first(where: { $0.id == uuid }) {
                        await MainActor.run { self.seedTrack = match }
                        return
                    }
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
                   let url = await loadDroppedFileURL(from: provider) {
                    let targetPath = url.standardizedFileURL.path.lowercased()
                    if let match = tracksSnapshot.first(where: {
                        URL(fileURLWithPath: $0.filePath).standardizedFileURL.path.lowercased() == targetPath
                    }) {
                        await MainActor.run { self.seedTrack = match }
                        return
                    }
                }
            }
        }
        return true
    }

    private func loadDroppedString(from provider: NSItemProvider, typeID: String) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: typeID) { data, _ in
                if let data, let s = String(data: data, encoding: .utf8) {
                    continuation.resume(returning: s)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func loadDroppedFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                if let data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
