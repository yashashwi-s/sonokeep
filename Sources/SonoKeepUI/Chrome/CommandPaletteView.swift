import AppKit
import SwiftUI
import SonoKeepCore

public extension Notification.Name {
    static let commandPaletteFileInbox = Notification.Name("audio.sonokeep.commandPaletteFileInbox")
    static let commandPaletteKeepDuplicate = Notification.Name("audio.sonokeep.commandPaletteKeepDuplicate")
    static let commandPaletteTrashDuplicates = Notification.Name("audio.sonokeep.commandPaletteTrashDuplicates")
    static let commandPaletteRadioNotThis = Notification.Name("audio.sonokeep.commandPaletteRadioNotThis")
}

extension Notification {
    /// A command goes to the pages of one window. The same page in another window must not carry it out as well.
    @MainActor func isMeant(for state: AppState) -> Bool {
        guard let window = userInfo?["stateID"] as? ObjectIdentifier else { return true }
        return window == ObjectIdentifier(state)
    }
}

public struct CommandPaletteView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.laterSectionsAtOnce) private var laterSectionsAtOnce

    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @State private var baseCandidates: [ResolvedEntry] = []
    @State private var entries: [ResolvedEntry] = []
    @State private var hasLoadedEntries: Bool = false
    @State private var trackSearchTask: Task<Void, Never>?
    @FocusState private var isQueryFocused: Bool

    public init() {}

    private struct ResolvedEntry: Identifiable {
        let item: CommandPaletteItem
        let score: Int
        let isKeyShortcut: Bool
        let action: @MainActor () -> Void
        var id: String { item.id }

        init(item: CommandPaletteItem, score: Int, action: @escaping @MainActor () -> Void) {
            self.item = item
            self.score = score
            self.isKeyShortcut = item.shortcutHint.map { hint in
                hint.contains("⌘") || hint.contains("⇧") || hint.contains("⌥") || hint.contains("⌃")
                    || hint == "[" || hint == "]" || hint == "\\"
            } ?? false
            self.action = action
        }
    }

    @MainActor
    private struct LocalizedPaletteStrings {
        static var cachedKey: String = ""
        static var cached: LocalizedPaletteStrings?

        static func current() -> LocalizedPaletteStrings {
            let probe = String(localized: "View")
            let key = "\(Locale.current.identifier)|\(ObjectIdentifier(type(of: Bundle.main)))|\(probe)"
            if cachedKey == key, let cached {
                return cached
            }
            let built = LocalizedPaletteStrings()
            cachedKey = key
            cached = built
            return built
        }

        // Categories
        let catView = String(localized: "View")
        let catAudio = String(localized: "Audio")
        let catInspect = String(localized: "Inspect")
        let catListen = String(localized: "Listen")
        let catTools = String(localized: "Tools")
        let catInsights = String(localized: "Insights")
        let catInbox = String(localized: "Inbox")
        let catDuplicates = String(localized: "Duplicates")
        let catRadio = String(localized: "Radio")
        let catLayout = String(localized: "Layout")
        let catAppearance = String(localized: "Appearance")
        let catPlayback = String(localized: "Playback")
        let catAction = String(localized: "Action")
        let catAutoDJ = String(localized: "Auto-DJ")
        let catPlaylist = String(localized: "Playlist")
        let catTrack = String(localized: "Track")

        // Reusable badges / labels
        let badgeActive = String(localized: "Active")
        let badgeOn = String(localized: "On")
        let smartPlaylistSubtitle = String(localized: "Smart Playlist")
        let oneTrackSubtitle = String(localized: "1 track")
        let switchTrailingSidePanel = String(localized: "Switch trailing side panel")
        let rightPanelHide = String(localized: "Right Panel: Hide")
        let rowDensitySubtitle = String(localized: "Adjust vertical row spacing across tables, sidebar, and queue")

        // Static destinations (title, subtitle)
        let destHomeTitle = String(localized: "Home / Listen Now")
        let destHomeSub = String(localized: "Customizable local listening hub, instant mixes & forgotten gems")
        let destAllTracksTitle = String(localized: "All Tracks")
        let destAllTracksSub = String(localized: "Main track library")
        let destRecentTitle = String(localized: "Recently Added")
        let destRecentSub = String(localized: "Newest tracks in library")
        let destAlbumsTitle = String(localized: "Albums")
        let destAlbumsSub = String(localized: "Album grid and multi-disc tracklists")
        let destArtistsTitle = String(localized: "Artists")
        let destArtistsSub = String(localized: "Artist browser")
        let destGenresTitle = String(localized: "Genres")
        let destGenresSub = String(localized: "Browse by genre")
        let destClassicalTitle = String(localized: "Classical")
        let destClassicalSub = String(localized: "Composers, works, conductors, and movements")
        let destInboxTitle = String(localized: "Go to Inbox")
        let destInboxSub = String(localized: "Review and file staged albums into library")
        let destRadioTitle = String(localized: "Go to Radio")
        let destRadioSub = String(localized: "Sonic Radio and metadata stations")
        let destInsightsTitle = String(localized: "Go to Insights")
        let destInsightsSub = String(localized: "Collection Insights and Year in Review")
        let destYIRTitle = String(localized: "Year in Review")
        let destYIRSub = String(localized: "Local listening report and export card")
        let destFoldersTitle = String(localized: "Folders")
        let destFoldersSub = String(localized: "Filesystem folder hierarchy")
        let destYearsTitle = String(localized: "Years & Decades")
        let destYearsSub = String(localized: "Timeline and decade filter")
        let destFormatsTitle = String(localized: "Formats & Hi-Res")
        let destFormatsSub = String(localized: "Filter by codec, sample rate, and bit depth")
        let destWorkbenchTitle = String(localized: "Tag Workbench")
        let destWorkbenchSub = String(localized: "Find & Replace, Case, Auto-Tag, ReplayGain")
        let destHealthTitle = String(localized: "Library Health")
        let destHealthSub = String(localized: "Audit covers, missing tags, and rip verification")
        let destDuplicatesTitle = String(localized: "Duplicates")
        let destDuplicatesSub = String(localized: "Quality matrix duplicate review")
        let destGenreCleanupTitle = String(localized: "Genre Cleanup")
        let destGenreCleanupSub = String(localized: "Normalize and merge genre names")
        let destVirtualTagsTitle = String(localized: "Virtual Tags")
        let destVirtualTagsSub = String(localized: "Computed expression tags for columns and search")
        let destCueTitle = String(localized: "CUE & Convert")
        let destCueSub = String(localized: "Split CUE sheets and convert formats")
        let destImportExportTitle = String(localized: "Import & Export")
        let destImportExportSub = String(localized: "Import wizard, incremental re-import, CSV/JSON, and M3U8")
        let destEQTitle = String(localized: "Equalizer & Effects")
        let destEQSub = String(localized: "Parametric EQ, AutoEQ headphones, crossfeed")
        let destQueueTitle = String(localized: "Queue & History")
        let destQueueSub = String(localized: "Reorder queue and view play history")
        let destDevicesTitle = String(localized: "Go to Devices")
        let destDevicesSub = String(localized: "Portable players, SD cards, USB, car drives, and Rockbox sync")

        // Static commands
        let dspLabTitle = String(localized: "Audiophile DSP Lab")
        let dspLabSub = String(localized: "Interactive EQ curve, Convolution IR, Stereo Matrix, Sweet Fades & Silence Trimmer")
        let nightContourTitle = String(localized: "Night Contour & Clipping Meter")
        let nightContourSub = String(localized: "ISO 226:2023 loudness contour, NIOSH/WHO hearing dose, clipping LED & DAC fine trim")
        let toneConsoleTitle = String(localized: "Tone Console & Ear-Match Bench")
        let toneConsoleSub = String(localized: "6-band Tone Console, EqualizerAPO text import and export, ear resonance sweep")
        let importAPOTitle = String(localized: "Import EqualizerAPO (.txt)…")
        let importAPOSub = String(localized: "Parse EqualizerAPO / AutoEQ parametric text filters directly into SonoKeep EQ")
        let pressingTitle = String(localized: "Pressing Forensics & Bit Comparator")
        let pressingSub = String(localized: "Compare two files sample by sample, check files for damage, and compare editions of an album")
        let folioTitle = String(localized: "Annotated Folio (Track Marginalia)")
        let folioSub = String(localized: "Time-coded listening notes, PDF booklet page anchors & Markdown/JSON export")
        let metersTitle = String(localized: "Analytical Meters (Spectrum & Stereo dBFS)")
        let metersSub = String(localized: "Open live 48-band spectrum, stereo RMS & peak-hold meters in the Right Panel")
        let abxTitle = String(localized: "Double-Blind ABX Comparator")
        let abxSub = String(localized: "Compare two versions at the same loudness without knowing which one plays")
        let liveRadioTitle = String(localized: "Live Internet Radio Tuner")
        let liveRadioSub = String(localized: "Stream lossless FLAC and curated independent stations on demand")
        let discoveryLabTitle = String(localized: "Discovery Lab (Sonic Journeys & Credits)")
        let discoveryLabSub = String(localized: "A → B musical bridges, Mood & Energy Quadrant, Album of the Day, and local credits graph")
        let verifierTitle = String(localized: "Batch Audio Integrity Verifier")
        let verifierSub = String(localized: "Stream-decode lossless files read-only to detect truncated or corrupt tracks")
        let journalTitle = String(localized: "Listening Journal & Streaks")
        let journalSub = String(localized: "Browse full play history, listening streaks, and export or import CSV/JSON")
        let lyricsStudioTitle = String(localized: "Synchronized Lyrics Studio (.lrc)")
        let lyricsStudioSub = String(localized: "Tap-to-sync timestamps and save a sidecar .lrc file for the active track")
        let scanIntegrityTitle = String(localized: "Scan Library Spectral Integrity")
        let scanIntegritySub = String(localized: "Check lossless files for fake hi-res, upsampling, and lossy transcodes")
        let inboxFileTitle = String(localized: "File into Library")
        let inboxFileSub = String(localized: "Move selected Inbox albums into your library")
        let dupKeepTitle = String(localized: "Keep Copy")
        let dupKeepSub = String(localized: "Mark focused duplicate copy as Recommended Keep")
        let dupTrashTitle = String(localized: "Trash Other Copies")
        let dupTrashSub = String(localized: "Move non-kept duplicate copies to Trash")
        let radioNotThisTitle = String(localized: "Not This")
        let radioNotThisSub = String(localized: "Skip and down-weight selected Radio track")
        let saveLayoutTitle = String(localized: "Save Current Layout…")
        let saveLayoutSub = String(localized: "Save columns, browser panes, right panel, and sort order")
        let manageLayoutsTitle = String(localized: "Manage Layouts…")
        let manageLayoutsSub = String(localized: "Rename, duplicate, reset, or delete saved layouts")
        let configColumnsTitle = String(localized: "Configure Table Columns…")
        let customizeSidebarTitle = String(localized: "Customize Sidebar…")
        let customizeSidebarSub = String(localized: "Show, hide, or reorder sidebar sections and destinations")
        let spectrogramTitle = String(localized: "Show Spectrogram")
        let spectrogramSub = String(localized: "Inspect spectral cutoff and integrity verdict")
        let randomAlbumTitle = String(localized: "Play Random Album")
        let randomAlbumSub = String(localized: "Start an album session from a random album in the current view")
        let randomUnheardTitle = String(localized: "Play Random Unheard Album")
        let randomUnheardSub = String(localized: "Pick an unplayed album from the current view and play it front-to-back")
        let stopNeedleDropTitle = String(localized: "Stop Needle Drop Audition")
        let startNeedleDropTitle = String(localized: "Needle Drop Audition (15s)")
        let needleDropSub = String(localized: "Quick-audition queue tracks at 25% for 15 seconds each")
        let copyTrackInfoTitle = String(localized: "Copy Track Info")
        let copyTrackInfoSub = String(localized: "Copy formatted Artist – Title [Format · DR] for selected or playing track")
        let startRadioTitle = String(localized: "Start Radio from Selection")
        let startRadioSub = String(localized: "Seed Sonic or Metadata Radio from selected or playing track")
        let openBookletTitle = String(localized: "Open Digital Booklet")
        let openBookletSub = String(localized: "Open PDF booklet and folder scans in dedicated window")
        let outputDevicesTitle = String(localized: "Output Devices & AirPlay")
        let outputDevicesSub = String(localized: "Switch CoreAudio DAC or AirPlay output")
        let volumeUpTitle = String(localized: "Volume Up")
        let volumeUpSub = String(localized: "Increase in-app playback volume")
        let volumeDownTitle = String(localized: "Volume Down")
        let volumeDownSub = String(localized: "Decrease in-app playback volume")
        let biggerTextTitle = String(localized: "Bigger Text")
        let biggerTextSub = String(localized: "Increase UI and table text size")
        let smallerTextTitle = String(localized: "Smaller Text")
        let smallerTextSub = String(localized: "Decrease UI and table text size")
        let restartTrackTitle = String(localized: "Restart Track")
        let restartTrackSub = String(localized: "Clear saved resume position and start from 0:00")
        let exportYIRTitle = String(localized: "Export Year in Review Card")
        let exportYIRSub = String(localized: "Render local Story, Square, or Wide PNG summary")
        let pausePlaybackTitle = String(localized: "Pause Playback")
        let playResumeTitle = String(localized: "Play / Resume Playback")
        let playSelectedOrFirstSub = String(localized: "Play selected or first track")
        let nextTrackTitle = String(localized: "Next Track")
        let nextTrackSub = String(localized: "Advance queue")
        let prevTrackTitle = String(localized: "Previous Track")
        let prevTrackSub = String(localized: "Restart or previous track")
        let disableStopAfterTitle = String(localized: "Disable Stop After Current Track")
        let stopAfterTitle = String(localized: "Stop After Current Track")
        let stopAfterSub = String(localized: "Stop playback when the current track ends")
        let disableStopAfterAlbumTitle = String(localized: "Disable Stop After Current Album")
        let stopAfterAlbumTitle = String(localized: "Stop After Current Album")
        let stopAfterAlbumSub = String(localized: "Stop playback after the last track of the current album")
        let fadeOutStopTitle = String(localized: "Fade Out & Stop (3s)")
        let fadeOutStopSub = String(localized: "Smoothly ramp down volume over 3 seconds and stop playback")
        let disableCursorFollowsTitle = String(localized: "Disable Cursor Follows Playback")
        let cursorFollowsTitle = String(localized: "Cursor Follows Playback")
        let cursorFollowsSub = String(localized: "Keep track selection synced to the active playing track")
        let disablePlaybackFollowsTitle = String(localized: "Disable Playback Follows Cursor")
        let playbackFollowsTitle = String(localized: "Playback Follows Cursor")
        let playbackFollowsSub = String(localized: "Play the currently highlighted track when the active track ends")
        let disableAutoSkipTitle = String(localized: "Disable Auto-Skip ≤ 1★ in Shuffle")
        let autoSkipTitle = String(localized: "Auto-Skip ≤ 1★ in Shuffle")
        let autoSkipSub = String(localized: "Skip tracks rated 1 star or lower during shuffle playback")
        let turnOffAlbumShuffleTitle = String(localized: "Turn Off Album Shuffle")
        let shuffleWholeAlbumsTitle = String(localized: "Shuffle Whole Albums")
        let shuffleWholeAlbumsSub = String(localized: "Keep tracks within each album ordered")
        let autoDJNeverTitle = String(localized: "Auto-DJ: Never Played Mix")
        let autoDJNeverSub = String(localized: "Queue unplayed tracks")
        let autoDJForgottenTitle = String(localized: "Auto-DJ: Forgotten Favorites Mix")
        let autoDJForgottenSub = String(localized: "Queue highly rated tracks not heard recently")
        let autoDJHiResTitle = String(localized: "Auto-DJ: Hi-Res Discovery Mix")
        let autoDJHiResSub = String(localized: "Queue Hi-Res PCM, DSD, and lossless tracks")
        let toggleMiniPlayerTitle = String(localized: "Toggle Mini Player")
        let toggleMiniPlayerSub = String(localized: "Show or hide compact player window")
        let runHealthScanTitle = String(localized: "Run Library Health Scan")
        let runHealthScanSub = String(localized: "Audit artwork, missing tags, and file integrity")
        let createBackupTitle = String(localized: "Create Database Backup")
        let createBackupSub = String(localized: "Save a dated copy of the library")
        let scanSourcesTitle = String(localized: "Scan All Library Sources")
        let scanSourcesSub = String(localized: "Re-index online monitored folders")
        let newSmartTitle = String(localized: "New Smart Playlist…")
        let newSmartSub = String(localized: "Create a rule-based playlist")
        let newManualTitle = String(localized: "New Manual Playlist…")
        let newManualSub = String(localized: "Create an empty playlist")
        let hideColumnBrowserTitle = String(localized: "Hide Column Browser")
        let showColumnBrowserTitle = String(localized: "Show Column Browser")
        let toggleColumnBrowserSub = String(localized: "Toggle cascading column browser panes")
        let hideInspectorTitle = String(localized: "Hide Inspector")
        let showInspectorTitle = String(localized: "Show Inspector")
        let toggleInspectorSub = String(localized: "Toggle right-hand inspector drawer")
        let toggleFilterBarTitle = String(localized: "Toggle Filter Bar")
        let hideFilterBarSub = String(localized: "Hide filter bar")
        let showFilterBarSub = String(localized: "Show filter bar")
        let newTabTitle = String(localized: "New Workspace Tab")
        let newTabSub = String(localized: "Open an independent library browsing tab")
        let tagActionGroupsTitle = String(localized: "Tag Action Groups")
        let tagActionGroupsSub = String(localized: "Run multi-step tag transformation pipelines")
        let revealCurrentTitle = String(localized: "Go to Current Track")
        let loopATitle = String(localized: "Set Loop Point A")
        let loopASub = String(localized: "Mark A-B loop start at current playhead")
        let loopBTitle = String(localized: "Set Loop Point B")
        let loopBSub = String(localized: "Mark A-B loop end at current playhead")
        let loopClearTitle = String(localized: "Clear A-B Loop")
        let loopClearSub = String(localized: "Remove active A-B loop points")
        let onboardingTitle = String(localized: "Open Library Setup…")
        let onboardingSub = String(localized: "Add folders, file safety policy, and XML import")
    }

    public var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.22)
                .ignoresSafeArea()
                .onTapGesture {
                    dismissPalette()
                }

            VStack(spacing: 0) {
                headerSearchBar
                palette.hairline.frame(height: SKTokens.hairlineWidth(increaseContrast: colorSchemeContrast == .increased))
                resultsList
                palette.hairline.frame(height: SKTokens.hairlineWidth(increaseContrast: colorSchemeContrast == .increased))
                footerHintBar
            }
            .frame(width: 560)
            .frame(maxHeight: 420)
            .background(palette.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        palette.hairline,
                        lineWidth: colorSchemeContrast == .increased ? 1.0 : 0.75
                    )
            )
            .shadow(color: .black.opacity(0.22), radius: 22, x: 0, y: 10)
            .padding(.top, 64)
            .accessibilityAddTraits(.isModal)
            .accessibilityLabel("Command Palette")
        }
        .onAppear {
            selectedIndex = 0
            takeTheKeyboard()
            if laterSectionsAtOnce {
                ensureCandidatesLoaded()
            }
        }
        .task {
            guard !hasLoadedEntries else { return }
            try? await Task.sleep(for: .milliseconds(20))
            guard !Task.isCancelled else { return }
            ensureCandidatesLoaded()
        }
        .onDisappear {
            trackSearchTask?.cancel()
            trackSearchTask = nil
        }
        .onChange(of: query) { _, newValue in
            selectedIndex = 0
            if !hasLoadedEntries {
                baseCandidates = buildCandidates()
                hasLoadedEntries = true
            }
            refreshResults(for: newValue)
        }
        .onKeyPressIfAvailable(.upArrow) {
            ensureCandidatesLoaded()
            moveSelection(delta: -1)
            return .handled
        }
        .onKeyPressIfAvailable(.downArrow) {
            ensureCandidatesLoaded()
            moveSelection(delta: 1)
            return .handled
        }
        .onKeyPressIfAvailable(.escape) {
            dismissPalette()
            return .handled
        }
        .onKeyPressIfAvailable(.return) {
            ensureCandidatesLoaded()
            executeSelected()
            return .handled
        }
    }

    private func ensureCandidatesLoaded() {
        guard !hasLoadedEntries else { return }
        baseCandidates = buildCandidates()
        refreshResults(for: query)
        hasLoadedEntries = true
    }

    /// The page underneath can hold on to the keyboard while the palette appears; typing and Esc would then go nowhere.
    /// So ask until the text field really has it.
    private func takeTheKeyboard() {
        // Someone may be typing in the search field below. Its text is not the palette's.
        NSApp.keyWindow?.makeFirstResponder(nil)
        isQueryFocused = true
        Task { @MainActor in
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(30))
                guard appState.isCommandPalettePresented else { return }
                if NSApp.keyWindow?.firstResponder is NSTextView { return }
                isQueryFocused = false
                await Task.yield()
                isQueryFocused = true
            }
        }
    }

    // MARK: - Subviews

    private var headerSearchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: max(13, textSize.bodyFontSize + 1), weight: .regular))
                .foregroundStyle(palette.secondaryInk)
                .accessibilityHidden(true)

            TextField("Jump to view, layout, playlist, track, or command…", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: max(13, textSize.bodyFontSize + 1)))
                .foregroundStyle(palette.ink)
                .focused($isQueryFocused)
                .onSubmit {
                    ensureCandidatesLoaded()
                    executeSelected()
                }
                .accessibilityLabel("Command Palette search")

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.secondaryInk)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }

            Button {
                dismissPalette()
            } label: {
                Text("Esc")
                    .font(SKTokens.captionFont(textSize, weight: .medium))
                    .foregroundStyle(palette.secondaryInk)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .overlay(
                        RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: colorSchemeContrast == .increased))
                    )
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction) // Esc closes the palette wherever the keyboard is.
            .accessibilityLabel("Close Command Palette")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(palette.surface)
    }

    private var resultsList: some View {
        Group {
            if !hasLoadedEntries {
                Color.clear
                    .frame(maxWidth: .infinity, minHeight: 140)
            } else if entries.isEmpty {
                VStack(spacing: 6) {
                    Text("No matching commands, playlists, or tracks")
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                .frame(maxWidth: .infinity, minHeight: 140)
            } else {
                ScrollViewReader { proxy in
                    let activeID = entries.indices.contains(clampedIndex(in: entries))
                        ? entries[clampedIndex(in: entries)].id
                        : nil
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(entries) { entry in
                                paletteRow(entry: entry, isSelected: entry.id == activeID)
                                    .id(entry.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        if let idx = entries.firstIndex(where: { $0.id == entry.id }) {
                                            selectedIndex = idx
                                        }
                                        execute(entry)
                                    }
                            }
                        }
                        .padding(.vertical, 5)
                        .padding(.horizontal, 6)
                    }
                    .onChange(of: selectedIndex) { _, newIdx in
                        if entries.indices.contains(newIdx) {
                            proxy.scrollTo(entries[newIdx].id, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func paletteRow(entry: ResolvedEntry, isSelected: Bool) -> some View {
        let secondaryText = isSelected ? palette.secondaryInk : palette.tertiaryInk
        let iconTint = isSelected ? palette.accentText : palette.secondaryInk
        let isKeyShortcut = entry.isKeyShortcut

        return HStack(spacing: 9) {
            Image(systemName: entry.item.systemImage)
                .font(SKTokens.bodyFont(textSize))
                .foregroundStyle(iconTint)
                .frame(width: 18, alignment: .center)

            VStack(alignment: .leading, spacing: 1) {
                Text(entry.item.title)
                    .font(SKTokens.bodyFont(textSize, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                if !entry.item.subtitle.isEmpty {
                    Text(entry.item.subtitle)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(secondaryText)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Text(entry.item.category)
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(secondaryText)

            if let hint = entry.item.shortcutHint {
                if isKeyShortcut {
                    Text(hint)
                        .font(SKTokens.monoCaption(textSize, weight: .medium))
                        .foregroundStyle(isSelected ? palette.accentText : palette.secondaryInk)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1.5)
                        .overlay(
                            RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                                .strokeBorder(
                                    isSelected ? palette.selectionBorder : palette.hairline,
                                    lineWidth: SKTokens.hairlineWidth(increaseContrast: colorSchemeContrast == .increased)
                                )
                        )
                } else {
                    Text(hint)
                        .font(SKTokens.captionFont(textSize, weight: .medium))
                        .foregroundStyle(isSelected ? palette.accentText : palette.secondaryInk)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isSelected ? palette.accentSoftFill : palette.ink.opacity(0.07))
                        )
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                    .fill(palette.selectionBackground)
            }
        }
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                    .strokeBorder(
                        palette.selectionBorder,
                        lineWidth: SKTokens.hairlineWidth(increaseContrast: colorSchemeContrast == .increased)
                    )
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.item.title), \(entry.item.category)")
        .accessibilityValue(entry.item.subtitle)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var footerHintBar: some View {
        HStack(spacing: 14) {
            Text("↑↓ Navigate")
            Text("↵ Run")
            Text("Esc Close")
            Spacer()
            Text(entries.count == 1 ? "1 result" : "\(entries.count) results")
                .monospacedDigit()
        }
        .font(SKTokens.captionFont(textSize))
        .foregroundStyle(palette.secondaryInk)
        .padding(.horizontal, 14)
        .frame(height: 26)
        .background(palette.surface)
    }

    // MARK: - Search Engine (Zero Main-Thread Stutter at 200k Tracks)

    private func refreshResults(for rawQuery: String) {
        trackSearchTask?.cancel()
        trackSearchTask = nil

        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            entries = baseCandidates
            return
        }

        var scoredCommands: [ResolvedEntry] = []
        scoredCommands.reserveCapacity(32)
        for candidate in baseCandidates {
            let titleScore = fuzzyScore(query: trimmed, target: candidate.item.title)
            let subtitleScore = candidate.item.subtitle.isEmpty ? 0 : fuzzyScore(query: trimmed, target: candidate.item.subtitle)
            let categoryScore = fuzzyScore(query: trimmed, target: candidate.item.category)
            let combined = max(titleScore * 2, max(subtitleScore, categoryScore))
            if combined > 0 {
                scoredCommands.append(ResolvedEntry(item: candidate.item, score: combined, action: candidate.action))
            }
        }

        scoredCommands.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.item.title.localizedStandardCompare(rhs.item.title) == .orderedAscending
        }

        guard trimmed.count >= 2 else {
            entries = Array(scoredCommands.prefix(40))
            return
        }

        let allTracksSnapshot = appState.allTracks
        // Audit #1: When in virtualized mode with unhydrated `allTracks`, query SQLite directly so Command Palette finds tracks!
        if appState.isVirtualizedLibraryMode && allTracksSnapshot.isEmpty {
            entries = Array(scoredCommands.prefix(40))
            let baseCommands = scoredCommands
            let queryCopy = trimmed
            let db = appState.database
            let vtags = appState.virtualTags
            trackSearchTask = Task.detached(priority: .userInitiated) {
                let matched = (try? await db.searchTracks(query: queryCopy, virtualTags: vtags, limit: 12)) ?? []
                // Scored as in a small library. With less, "creep" and Return made a backup: its letters are in "Create Database Backup".
                let options = Self.compareOptions(for: queryCopy)
                let trackMatches = matched.enumerated().map { (idx, t) in
                    (track: t, score: max(Self.score(of: t, for: queryCopy, options: options), 460 - idx))
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard query.trimmingCharacters(in: .whitespacesAndNewlines) == queryCopy else { return }
                    showFoundTracks(mergeEntries(commands: baseCommands, trackMatches: trackMatches))
                }
            }
            return
        }

        // Fast synchronous path for small libraries (<= 4,000 tracks)
        if allTracksSnapshot.count <= 4_000 {
            let trackMatches = Self.fastSearchTracks(allTracksSnapshot, query: trimmed, limit: 12)
            entries = mergeEntries(commands: scoredCommands, trackMatches: trackMatches)
            return
        }

        // Immediate command results while capped track search runs off main thread
        entries = Array(scoredCommands.prefix(40))
        let baseCommands = scoredCommands
        let queryCopy = trimmed

        trackSearchTask = Task.detached(priority: .userInitiated) {
            let trackMatches = Self.fastSearchTracks(allTracksSnapshot, query: queryCopy, limit: 12)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard query.trimmingCharacters(in: .whitespacesAndNewlines) == queryCopy else { return }
                showFoundTracks(mergeEntries(commands: baseCommands, trackMatches: trackMatches))
            }
        }
    }

    /// The songs of a large library come a moment after the commands. The row chosen with the arrow keys meanwhile stays chosen.
    private func showFoundTracks(_ merged: [ResolvedEntry]) {
        let chosen = selectedIndex > 0 && entries.indices.contains(selectedIndex) ? entries[selectedIndex].id : nil
        entries = merged
        if let chosen, let place = merged.firstIndex(where: { $0.id == chosen }) { selectedIndex = place }
    }

    private func mergeEntries(
        commands: [ResolvedEntry],
        trackMatches: [(track: Track, score: Int)]
    ) -> [ResolvedEntry] {
        var combined = commands
        combined.reserveCapacity(commands.count + trackMatches.count)
        for match in trackMatches {
            let track = match.track
            let subtitleParts = [
                track.artistDisplay,
                track.album,
                SonoKeepFormatters.duration(track.effectiveDurationSeconds)
            ].filter { !$0.isEmpty }
            let item = CommandPaletteItem(
                id: "track-\(track.id.uuidString)",
                title: track.displayTitle,
                subtitle: subtitleParts.joined(separator: " · "),
                category: LocalizedPaletteStrings.current().catTrack,
                systemImage: track.isOffline ? "externaldrive.badge.xmark" : "music.note",
                shortcutHint: track.computedIsHiRes ? "Hi-Res" : nil
            )
            combined.append(ResolvedEntry(item: item, score: match.score) {
                Task { await appState.playTrack(track, inContext: appState.allTracks) }
            })
        }
        combined.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.item.title.localizedStandardCompare(rhs.item.title) == .orderedAscending
        }
        return Array(combined.prefix(40))
    }

    private nonisolated static func compareOptions(for query: String) -> String.CompareOptions {
        [.caseInsensitive, .diacriticInsensitive]
    }

    /// How well a song fits what was typed. 0 when it is neither in its title nor in its artist or album.
    nonisolated static func score(of track: Track, for query: String, options: String.CompareOptions) -> Int {
        let title = track.displayTitle, artist = track.artistDisplay, album = track.album
        if let r = title.range(of: query, options: options) { return r.lowerBound == title.startIndex ? 1100 : 820 }
        if let r = artist.range(of: query, options: options) { return r.lowerBound == artist.startIndex ? 920 : 680 }
        if let r = album.range(of: query, options: options) { return r.lowerBound == album.startIndex ? 880 : 640 }
        return 0
    }

    private nonisolated static func fastSearchTracks(
        _ tracks: [Track],
        query: String,
        limit: Int
    ) -> [(track: Track, score: Int)] {
        let compareOptions = Self.compareOptions(for: query)

        var prefixMatches: [(track: Track, score: Int)] = []
        var substringMatches: [(track: Track, score: Int)] = []
        prefixMatches.reserveCapacity(limit)
        substringMatches.reserveCapacity(limit)

        for (idx, track) in tracks.enumerated() {
            if (idx & 2047) == 0 && Task.isCancelled { return [] }

            let bestScore = Self.score(of: track, for: query, options: compareOptions)

            if bestScore >= 900 {
                prefixMatches.append((track, bestScore))
                if prefixMatches.count >= limit {
                    return prefixMatches
                }
            } else if bestScore > 0 && substringMatches.count < limit {
                substringMatches.append((track, bestScore))
            }
        }

        let remaining = limit - prefixMatches.count
        return prefixMatches + substringMatches.prefix(remaining)
    }

    @MainActor
    private static func dynamicShortcutHint(_ command: SonoKeepCommandID, in appState: AppState) -> String? {
        let assignment = appState.shortcutAssignment(for: command)
        return assignment.combo?.displayString
    }

    // MARK: - Candidate Builder

    @MainActor
    internal static func candidateItemsForTesting(in appState: AppState) -> [CommandPaletteItem] {
        buildEntries(for: appState).map(\.item)
    }

    private func buildCandidates() -> [ResolvedEntry] {
        Self.buildEntries(for: appState)
    }

    @MainActor
    private static func buildEntries(for appState: AppState) -> [ResolvedEntry] {
        let s = LocalizedPaletteStrings.current()
        var list: [ResolvedEntry] = []
        list.reserveCapacity(96 + appState.savedLayouts.count + appState.smartPlaylists.count + appState.manualPlaylists.count)
        let hasCurrentTrack = (appState.currentTrack != nil)
        let hasSelectionOrTrack = (!appState.selectedTrackIDs.isEmpty || hasCurrentTrack)
        let hasLibraryTracks = !appState.shouldShowEmptyLibrary
        func hint(_ command: SonoKeepCommandID) -> String? {
            dynamicShortcutHint(command, in: appState)
        }

        let destinations: [(SidebarDestination, String, String, String, String?)] = [
            (.home, s.destHomeTitle, s.destHomeSub, "house", nil),
            (.allTracks, s.destAllTracksTitle, s.destAllTracksSub, "music.note.list", hint(.goToAllTracks)),
            (.recentlyAdded, s.destRecentTitle, s.destRecentSub, "clock", "⌥⌘2"),
            (.albums, s.destAlbumsTitle, s.destAlbumsSub, "square.stack", hint(.goToAlbums)),
            (.artists, s.destArtistsTitle, s.destArtistsSub, "music.mic", hint(.goToArtists)),
            (.genres, s.destGenresTitle, s.destGenresSub, "guitars", "⌥⌘5"),
            (.classical, s.destClassicalTitle, s.destClassicalSub, "music.quarternote.3", "⌥⌘6"),
            (.inbox, s.destInboxTitle, s.destInboxSub, "tray", hint(.goToInbox)),
            (.radio, s.destRadioTitle, s.destRadioSub, "dot.radiowaves.left.and.right", "⌥⌘8"),
            (.insights(.overview), s.destInsightsTitle, s.destInsightsSub, "chart.bar.xaxis", "⌥⌘9"),
            (.insights(.yearInReview), s.destYIRTitle, s.destYIRSub, "calendar.badge.clock", nil),
            (.folders, s.destFoldersTitle, s.destFoldersSub, "folder", hint(.goToFolders)),
            (.yearsAndDecades, s.destYearsTitle, s.destYearsSub, "calendar", nil),
            (.hiResAndFormats, s.destFormatsTitle, s.destFormatsSub, "hifispeaker", nil),
            (.tagWorkbench, s.destWorkbenchTitle, s.destWorkbenchSub, "tag", hint(.openTagWorkbench)),
            (.libraryHealth, s.destHealthTitle, s.destHealthSub, "checkmark.seal", hint(.openLibraryHealth)),
            (.duplicateFinder, s.destDuplicatesTitle, s.destDuplicatesSub, "doc.on.doc", nil),
            (.genreCleanup, s.destGenreCleanupTitle, s.destGenreCleanupSub, "text.badge.checkmark", nil),
            (.virtualTags, s.destVirtualTagsTitle, s.destVirtualTagsSub, "function", nil),
            (.cueAndConverter, s.destCueTitle, s.destCueSub, "arrow.triangle.2.circlepath", nil),
            (.importExport, s.destImportExportTitle, s.destImportExportSub, "arrow.left.arrow.right.square", nil),
            (.eqAndDSP, s.destEQTitle, s.destEQSub, "slider.vertical.3", hint(.openEqualizer)),
            (.playQueue, s.destQueueTitle, s.destQueueSub, "list.bullet.indent", hint(.showQueue))
        ]

        for (dest, title, sub, icon, shortcut) in destinations {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(id: "view-\(title)", title: title, subtitle: sub, category: s.catView, systemImage: icon, shortcutHint: shortcut),
                score: 0
            ) {
                appState.navigate(to: dest)
            })
        }

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "view-devices",
                title: s.destDevicesTitle,
                subtitle: s.destDevicesSub,
                category: s.catView,
                systemImage: "externaldrive",
                shortcutHint: "⌥⌘0"
            ),
            score: 0
        ) {
            if let deviceID = appState.pairedDevices.first(where: { !$0.kind.isComingSoon })?.id {
                appState.navigate(to: .device(deviceID))
            } else {
                appState.navigate(to: .devices)
            }
        })

        for surface in MusicSurface.allCases {
            list.append(ResolvedEntry(item: CommandPaletteItem(id: "music-" + surface.rawValue,
                title: surface.musicTitle, subtitle: "", category: s.catView, systemImage: "waveform", shortcutHint: nil),
                score: 0) { appState.openMusic(surface) })
        }
        list.append(ResolvedEntry(item: CommandPaletteItem(id: "music-gatefold",
            title: musicText("deck.gatefold", "Gatefold"), subtitle: MusicSurface.rehearsal.musicTitle,
            category: s.catView, systemImage: "book", shortcutHint: nil), score: 0) {
                appState.openMusic(.rehearsal, gatefold: true)
        })
        list.append(ResolvedEntry(item: CommandPaletteItem(id: "music-flight",
            title: musicText("flight.title", "Listening Room"), subtitle: musicText("flight.count", "3 sample albums · 7 tracks · Offline"),
            category: s.catView, systemImage: "headphones", shortcutHint: nil), score: 0) {
                appState.showsListeningFlight = true
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-open-dsp-lab",
                title: s.dspLabTitle,
                subtitle: s.dspLabSub,
                category: s.catAudio,
                systemImage: "waveform.path.ecg"
            ),
            score: 0
        ) {
            appState.openDSPLab()
        })

        // Wave N Reference Instruments & Desktop Power Gems
        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-waven-night-contour",
                title: s.nightContourTitle,
                subtitle: s.nightContourSub,
                category: s.catAudio,
                systemImage: "moon.stars"
            ),
            score: 0
        ) {
            appState.openNightContourAndClipping()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-waven-tone-console",
                title: s.toneConsoleTitle,
                subtitle: s.toneConsoleSub,
                category: s.catAudio,
                systemImage: "tuningfork"
            ),
            score: 0
        ) {
            appState.openToneConsoleAndEarMatch()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-waven-import-apo",
                title: s.importAPOTitle,
                subtitle: s.importAPOSub,
                category: s.catAudio,
                systemImage: "square.and.arrow.down"
            ),
            score: 0
        ) {
            appState.presentImportEqualizerAPOPanel()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-waven-pressing-forensics",
                title: s.pressingTitle,
                subtitle: s.pressingSub,
                category: s.catInspect,
                systemImage: "checkmark.shield"
            ),
            score: 0
        ) {
            appState.openPressingForensics()
        })

        if hasCurrentTrack {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-waven-annotated-folio",
                    title: s.folioTitle,
                    subtitle: s.folioSub,
                    category: s.catInspect,
                    systemImage: "book.pages"
                ),
                score: 0
            ) {
                appState.openAnnotatedFolio()
            })
        }

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-open-analytical-meters",
                title: s.metersTitle,
                subtitle: s.metersSub,
                category: s.catAudio,
                systemImage: "chart.bar.xaxis"
            ),
            score: 0
        ) {
            appState.openAnalyticalMeters()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-open-abx-comparator",
                title: s.abxTitle,
                subtitle: s.abxSub,
                category: s.catAudio,
                systemImage: "ear.and.waveform"
            ),
            score: 0
        ) {
            appState.openABXComparator()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-open-live-radio",
                title: s.liveRadioTitle,
                subtitle: s.liveRadioSub,
                category: s.catListen,
                systemImage: "antenna.radiowaves.left.and.right"
            ),
            score: 0
        ) {
            appState.openLiveInternetRadio()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-open-discovery-lab",
                title: s.discoveryLabTitle,
                subtitle: s.discoveryLabSub,
                category: s.catListen,
                systemImage: "waveform.path"
            ),
            score: 0
        ) {
            appState.openDiscoveryLab()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-open-integrity-verifier",
                title: s.verifierTitle,
                subtitle: s.verifierSub,
                category: s.catTools,
                systemImage: "checkmark.shield"
            ),
            score: 0
        ) {
            appState.openAudioIntegrityVerifier()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-open-listening-journal",
                title: s.journalTitle,
                subtitle: s.journalSub,
                category: s.catInsights,
                systemImage: "calendar.badge.clock"
            ),
            score: 0
        ) {
            appState.openListeningJournal()
        })

        if hasSelectionOrTrack {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-open-lyrics-sync-studio",
                    title: s.lyricsStudioTitle,
                    subtitle: s.lyricsStudioSub,
                    category: s.catInspect,
                    systemImage: "text.quote"
                ),
                score: 0
            ) {
                appState.openLyricsSyncStudio()
            })
        }

        // P1-29: context-scoped v2 shortcuts in Command Palette with shortcutHint (Opus §10)
        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "action-scan-integrity",
                title: s.scanIntegrityTitle,
                subtitle: s.scanIntegritySub,
                category: s.catTools,
                systemImage: "waveform.path.ecg",
                shortcutHint: nil
            ),
            score: 0
        ) {
            Task { await appState.scanLibraryIntegrity() }
        })
        if appState.destination == .inbox {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "inbox-file-into-library",
                    title: s.inboxFileTitle,
                    subtitle: s.inboxFileSub,
                    category: s.catInbox,
                    systemImage: "tray.and.arrow.down",
                    shortcutHint: "⌘↩"
                ),
                score: 0
            ) {
                NotificationCenter.default.post(
                    name: .commandPaletteFileInbox,
                    object: nil,
                    userInfo: ["stateID": ObjectIdentifier(appState)]
                )
            })
        }
        if appState.destination == .duplicateFinder {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "dup-keep-copy",
                    title: s.dupKeepTitle,
                    subtitle: s.dupKeepSub,
                    category: s.catDuplicates,
                    systemImage: "checkmark.circle",
                    shortcutHint: "K"
                ),
                score: 0
            ) {
                NotificationCenter.default.post(
                    name: .commandPaletteKeepDuplicate,
                    object: nil,
                    userInfo: ["stateID": ObjectIdentifier(appState)]
                )
            })
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "dup-trash-others",
                    title: s.dupTrashTitle,
                    subtitle: s.dupTrashSub,
                    category: s.catDuplicates,
                    systemImage: "trash",
                    shortcutHint: "⌘⌫"
                ),
                score: 0
            ) {
                NotificationCenter.default.post(
                    name: .commandPaletteTrashDuplicates,
                    object: nil,
                    userInfo: ["stateID": ObjectIdentifier(appState)]
                )
            })
        }
        if appState.destination == .radio {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "radio-not-this",
                    title: s.radioNotThisTitle,
                    subtitle: s.radioNotThisSub,
                    category: s.catRadio,
                    systemImage: "hand.thumbsdown",
                    shortcutHint: "⌘⌫"
                ),
                score: 0
            ) {
                NotificationCenter.default.post(
                    name: .commandPaletteRadioNotThis,
                    object: nil,
                    userInfo: ["stateID": ObjectIdentifier(appState)]
                )
            })
        }

        // Unified Workspace Layouts (Built-in + User Saved Layouts)
        let activeLayoutID = appState.effectiveActiveLayoutID
        for layout in appState.savedLayouts {
            let isActive = (layout.id == activeLayoutID)
            let shortcutHint: String?
            if let kind = layout.builtInKind {
                let cmd: SonoKeepCommandID = {
                    switch kind.shortcutDigit {
                    case 1: return .switchLayout1
                    case 2: return .switchLayout2
                    case 3: return .switchLayout3
                    default: return .switchLayout4
                    }
                }()
                shortcutHint = hint(cmd)
            } else {
                shortcutHint = isActive ? s.badgeActive : nil
            }
            let subtitle = isActive
                ? String(localized: "Active · \(layout.summaryDescription)")
                : layout.summaryDescription
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "layout-\(layout.id.uuidString)",
                    title: String(localized: "Layout: \(layout.displayName)"),
                    subtitle: subtitle,
                    category: s.catLayout,
                    systemImage: "rectangle.3.group",
                    shortcutHint: shortcutHint
                ),
                score: 0
            ) {
                appState.applyLayout(layout)
            })
        }

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-save-layout",
                title: s.saveLayoutTitle,
                subtitle: s.saveLayoutSub,
                category: s.catLayout,
                systemImage: "square.and.arrow.down"
            ),
            score: 0
        ) {
            appState.activeSheet = .saveLayout
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-manage-layouts",
                title: s.manageLayoutsTitle,
                subtitle: s.manageLayoutsSub,
                category: s.catLayout,
                systemImage: "slider.horizontal.3"
            ),
            score: 0
        ) {
            appState.isManageLayoutsSheetPresented = true
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-configure-columns",
                title: s.configColumnsTitle,
                subtitle: String(localized: "Toggle, reorder, and set column widths for \(appState.activeLayout.displayName)"),
                category: s.catAppearance,
                systemImage: "tablecells"
            ),
            score: 0
        ) {
            appState.isColumnConfigSheetPresented = true
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-customize-sidebar",
                title: s.customizeSidebarTitle,
                subtitle: s.customizeSidebarSub,
                category: s.catAppearance,
                systemImage: "sidebar.leading"
            ),
            score: 0
        ) {
            appState.isSidebarCustomizationSheetPresented = true
        })

        for mode in RightPanelMode.allCases {
            let isCurrent = (mode == .none)
                ? !appState.isRightPanelVisible
                : (appState.studioWorkspace.panelMode == mode)
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-right-panel-\(mode.rawValue)",
                    title: mode == .none ? s.rightPanelHide : String(localized: "Right Panel: \(mode.displayName)"),
                    subtitle: s.switchTrailingSidePanel,
                    category: s.catView,
                    systemImage: mode.systemImage,
                    shortcutHint: isCurrent ? s.badgeActive : nil
                ),
                score: 0
            ) {
                appState.setStudioRightPanel(mode)
            })
        }

        for density in SKRowDensity.allCases {
            let isCurrent = (appState.studioDensity == density)
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-row-density-\(density.rawValue)",
                    title: String(localized: "Row Density: \(density.displayName)"),
                    subtitle: s.rowDensitySubtitle,
                    category: s.catAppearance,
                    systemImage: "line.3.horizontal",
                    shortcutHint: isCurrent ? s.badgeActive : nil
                ),
                score: 0
            ) {
                appState.setStudioRowDensity(density)
            })
        }

        // v2 Opus §10 Quick Actions
        if hasSelectionOrTrack {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-spectrogram",
                    title: s.spectrogramTitle,
                    subtitle: s.spectrogramSub,
                    category: s.catInspect,
                    systemImage: "waveform.path.ecg",
                    shortcutHint: "⇧⌘Y"
                ),
                score: 0
            ) {
                appState.openSpectrogram()
            })
        }

        if hasLibraryTracks {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-play-random-album",
                    title: s.randomAlbumTitle,
                    subtitle: s.randomAlbumSub,
                    category: s.catPlayback,
                    systemImage: "die.face.5",
                    shortcutHint: "⌥⌘R"
                ),
                score: 0
            ) {
                Task { _ = await appState.playRandomAlbum(unheardOnly: false) }
            })

            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-play-random-unheard-album",
                    title: s.randomUnheardTitle,
                    subtitle: s.randomUnheardSub,
                    category: s.catPlayback,
                    systemImage: "dice"
                ),
                score: 0
            ) {
                Task { _ = await appState.playRandomAlbum(unheardOnly: true) }
            })
        }

        if hasLibraryTracks || appState.isNeedleDropActive {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-needle-drop",
                    title: appState.isNeedleDropActive ? s.stopNeedleDropTitle : s.startNeedleDropTitle,
                    subtitle: s.needleDropSub,
                    category: s.catPlayback,
                    systemImage: "record.circle",
                    shortcutHint: appState.isNeedleDropActive ? s.badgeOn : nil
                ),
                score: 0
            ) {
                if appState.isNeedleDropActive {
                    appState.stopNeedleDrop()
                } else {
                    Task { await appState.startNeedleDrop() }
                }
            })
        }

        if hasSelectionOrTrack {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-copy-track-info",
                    title: s.copyTrackInfoTitle,
                    subtitle: s.copyTrackInfoSub,
                    category: s.catAction,
                    systemImage: "doc.on.clipboard",
                    shortcutHint: "⇧⌘C"
                ),
                score: 0
            ) {
                Task { await appState.copySelectedTrackInfo() }
            })

            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-start-radio",
                    title: s.startRadioTitle,
                    subtitle: s.startRadioSub,
                    category: s.catListen,
                    systemImage: "dot.radiowaves.left.and.right",
                    shortcutHint: "⇧⌥⌘R"
                ),
                score: 0
            ) {
                appState.startRadio()
            })
        }

        if appState.hasBookletForCurrentSelection {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-open-booklet",
                    title: s.openBookletTitle,
                    subtitle: s.openBookletSub,
                    category: s.catInspect,
                    systemImage: "book",
                    shortcutHint: "⌥⌘B"
                ),
                score: 0
            ) {
                appState.openBooklet()
            })
        }

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-output-airplay",
                title: s.outputDevicesTitle,
                subtitle: s.outputDevicesSub,
                category: s.catPlayback,
                systemImage: "airplayaudio",
                shortcutHint: hint(.openAudioOutput)
            ),
            score: 0
        ) {
            appState.refreshAudioDevices()
            appState.showAudioOutputPopover = true
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-volume-up",
                title: s.volumeUpTitle,
                subtitle: s.volumeUpSub,
                category: s.catPlayback,
                systemImage: "speaker.plus",
                shortcutHint: hint(.volumeUp)
            ),
            score: 0
        ) {
            appState.changeVolume(by: 0.05)
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-volume-down",
                title: s.volumeDownTitle,
                subtitle: s.volumeDownSub,
                category: s.catPlayback,
                systemImage: "speaker.minus",
                shortcutHint: hint(.volumeDown)
            ),
            score: 0
        ) {
            appState.changeVolume(by: -0.05)
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-bigger-text",
                title: s.biggerTextTitle,
                subtitle: s.biggerTextSub,
                category: s.catAppearance,
                systemImage: "textformat.size.larger",
                shortcutHint: "⌘="
            ),
            score: 0
        ) {
            appState.increaseStudioTextSize()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-smaller-text",
                title: s.smallerTextTitle,
                subtitle: s.smallerTextSub,
                category: s.catAppearance,
                systemImage: "textformat.size.smaller",
                shortcutHint: "⌘-"
            ),
            score: 0
        ) {
            appState.decreaseStudioTextSize()
        })

        if hasCurrentTrack {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-restart-track",
                    title: s.restartTrackTitle,
                    subtitle: s.restartTrackSub,
                    category: s.catPlayback,
                    systemImage: "backward.end"
                ),
                score: 0
            ) {
                Task { await appState.restartCurrentTrack() }
            })
        }

        if let readyReport = appState.latestYearInReviewReport,
           YearInReviewGate.isUnlocked(report: readyReport) {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-export-yir-card",
                    title: s.exportYIRTitle,
                    subtitle: s.exportYIRSub,
                    category: s.catInsights,
                    systemImage: "square.and.arrow.up",
                    shortcutHint: "⌘E"
                ),
                score: 0
            ) {
                appState.navigate(to: .insights(.yearInReview))
                // The page may have been open last weeks ago.
                let state = appState, library = appState.activeLibraryGeneration
                Task {
                    let report = await YearInReviewView.reportNow(of: readyReport.year, in: state) ?? readyReport
                    guard state.activeLibraryGeneration == library, state.activeSheet == nil,
                          state.destination == .insights(.yearInReview), YearInReviewGate.isUnlocked(report: report) else { return }
                    state.activeSheet = .yearInReviewExport(report: report)
                }
            })
        }

        if hasLibraryTracks || hasCurrentTrack {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-playpause",
                    title: appState.playbackStatus == .playing ? s.pausePlaybackTitle : s.playResumeTitle,
                    subtitle: appState.currentTrack.map { "\($0.displayTitle) · \($0.artistDisplay)" } ?? s.playSelectedOrFirstSub,
                    category: s.catPlayback,
                    systemImage: appState.playbackStatus == .playing ? "pause.fill" : "play.fill",
                    shortcutHint: hint(.playPause)
                ),
                score: 0
            ) {
                appState.togglePlayPause()
            })
        }

        if hasCurrentTrack {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-next",
                    title: s.nextTrackTitle,
                    subtitle: s.nextTrackSub,
                    category: s.catPlayback,
                    systemImage: "forward.end.fill",
                    shortcutHint: hint(.nextTrack)
                ),
                score: 0
            ) {
                Task { await appState.nextTrack() }
            })

            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-prev",
                    title: s.prevTrackTitle,
                    subtitle: s.prevTrackSub,
                    category: s.catPlayback,
                    systemImage: "backward.end.fill",
                    shortcutHint: hint(.previousTrack)
                ),
                score: 0
            ) {
                Task { await appState.previousTrack() }
            })

            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-stop-after",
                    title: appState.stopAfterCurrent ? s.disableStopAfterTitle : s.stopAfterTitle,
                    subtitle: s.stopAfterSub,
                    category: s.catPlayback,
                    systemImage: "stop.circle",
                    shortcutHint: appState.stopAfterCurrent ? s.badgeOn : hint(.stopAfterCurrent)
                ),
                score: 0
            ) {
                appState.stopAfterCurrent.toggle()
                appState.showToast(appState.stopAfterCurrent ? String(localized: "Stop After Current Enabled") : String(localized: "Stop After Current Disabled"))
            })

            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-stop-after-album",
                    title: appState.stopAfterCurrentAlbum ? s.disableStopAfterAlbumTitle : s.stopAfterAlbumTitle,
                    subtitle: s.stopAfterAlbumSub,
                    category: s.catPlayback,
                    systemImage: "stop.circle.fill",
                    shortcutHint: appState.stopAfterCurrentAlbum ? s.badgeOn : nil
                ),
                score: 0
            ) {
                appState.stopAfterCurrentAlbum.toggle()
                appState.showToast(appState.stopAfterCurrentAlbum ? String(localized: "Stop After Current Album Enabled") : String(localized: "Stop After Current Album Disabled"))
            })
        }

        if appState.playbackStatus == .playing {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-fade-out-stop",
                    title: s.fadeOutStopTitle,
                    subtitle: s.fadeOutStopSub,
                    category: s.catPlayback,
                    systemImage: "speaker.wave.1"
                ),
                score: 0
            ) {
                appState.fadeOutAndStop(seconds: 3.0)
            })
        }

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-cursor-follows-playback",
                title: appState.cursorFollowsPlayback ? s.disableCursorFollowsTitle : s.cursorFollowsTitle,
                subtitle: s.cursorFollowsSub,
                category: s.catPlayback,
                systemImage: "arrow.down.to.line",
                shortcutHint: appState.cursorFollowsPlayback ? s.badgeOn : nil
            ),
            score: 0
        ) {
            appState.setCursorFollowsPlayback(!appState.cursorFollowsPlayback)
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-playback-follows-cursor",
                title: appState.playbackFollowsCursor ? s.disablePlaybackFollowsTitle : s.playbackFollowsTitle,
                subtitle: s.playbackFollowsSub,
                category: s.catPlayback,
                systemImage: "cursorarrow.click",
                shortcutHint: appState.playbackFollowsCursor ? s.badgeOn : nil
            ),
            score: 0
        ) {
            appState.setPlaybackFollowsCursor(!appState.playbackFollowsCursor)
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-auto-skip-low-rated",
                title: appState.autoSkipLowRatedInShuffle ? s.disableAutoSkipTitle : s.autoSkipTitle,
                subtitle: s.autoSkipSub,
                category: s.catPlayback,
                systemImage: "forward.end",
                shortcutHint: appState.autoSkipLowRatedInShuffle ? s.badgeOn : nil
            ),
            score: 0
        ) {
            appState.setAutoSkipLowRatedInShuffle(!appState.autoSkipLowRatedInShuffle)
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-shuffle-albums",
                title: appState.shuffleMode == .albums ? s.turnOffAlbumShuffleTitle : s.shuffleWholeAlbumsTitle,
                subtitle: s.shuffleWholeAlbumsSub,
                category: s.catPlayback,
                systemImage: "shuffle",
                shortcutHint: appState.shuffleMode == .albums ? s.badgeOn : nil
            ),
            score: 0
        ) {
            appState.shuffleMode = appState.shuffleMode == .albums ? .off : .albums
            appState.showToast(String(localized: "Shuffle Mode"), detail: appState.shuffleMode == .albums ? String(localized: "Albums") : String(localized: "Off"))
        })

        if hasLibraryTracks {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-autodj-never",
                    title: s.autoDJNeverTitle,
                    subtitle: s.autoDJNeverSub,
                    category: s.catAutoDJ,
                    systemImage: "waveform.path"
                ),
                score: 0
            ) {
                Task { await appState.startAutoDJ(seed: .neverPlayed) }
            })

            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-autodj-forgotten",
                    title: s.autoDJForgottenTitle,
                    subtitle: s.autoDJForgottenSub,
                    category: s.catAutoDJ,
                    systemImage: "heart"
                ),
                score: 0
            ) {
                Task { await appState.startAutoDJ(seed: .forgottenFavorites) }
            })

            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-autodj-hires",
                    title: s.autoDJHiResTitle,
                    subtitle: s.autoDJHiResSub,
                    category: s.catAutoDJ,
                    systemImage: "hifispeaker"
                ),
                score: 0
            ) {
                Task { await appState.startAutoDJ(seed: .hiResDiscovery) }
            })
        }

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-miniplayer",
                title: s.toggleMiniPlayerTitle,
                subtitle: s.toggleMiniPlayerSub,
                category: s.catPlayback,
                systemImage: "pip",
                shortcutHint: hint(.toggleMiniPlayer)
            ),
            score: 0
        ) {
            appState.toggleMiniPlayer()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "act-health",
                title: s.runHealthScanTitle,
                subtitle: s.runHealthScanSub,
                category: s.catAction,
                systemImage: "stethoscope"
            ),
            score: 0
        ) {
            appState.runHealthScan()
            appState.navigate(to: .libraryHealth)
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "act-backup",
                title: s.createBackupTitle,
                subtitle: s.createBackupSub,
                category: s.catAction,
                systemImage: "externaldrive.badge.checkmark"
            ),
            score: 0
        ) {
            Task { await appState.createDatabaseBackup() }
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "act-scan-sources",
                title: s.scanSourcesTitle,
                subtitle: s.scanSourcesSub,
                category: s.catAction,
                systemImage: "arrow.clockwise"
            ),
            score: 0
        ) {
            let sources = appState.sources
            Task {
                for src in sources {
                    await appState.scanSource(src)
                }
            }
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "act-new-smart",
                title: s.newSmartTitle,
                subtitle: s.newSmartSub,
                category: s.catAction,
                systemImage: "gearshape"
            ),
            score: 0
        ) {
            appState.activeSheet = .smartPlaylistEditor(nil)
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "act-new-manual",
                title: s.newManualTitle,
                subtitle: s.newManualSub,
                category: s.catAction,
                systemImage: "plus"
            ),
            score: 0
        ) {
            appState.activeSheet = .newManualPlaylist
        })

        // Not on pages without them: there they would open or close on the next page with songs.
        if appState.canToggleColumnBrowser {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "act-toggle-browser",
                    title: appState.studioFilters ? s.hideColumnBrowserTitle : s.showColumnBrowserTitle,
                    subtitle: s.toggleColumnBrowserSub,
                    category: s.catAction,
                    systemImage: "rectangle.split.3x1",
                    shortcutHint: hint(.toggleColumnBrowser)
                ),
                score: 0
            ) {
                appState.toggleStudioColumnBrowser()
            })
        }

        let inspectorActive = appState.studioWorkspace.hasInspectorTab
        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "act-toggle-inspector",
                title: inspectorActive ? s.hideInspectorTitle : s.showInspectorTitle,
                subtitle: s.toggleInspectorSub,
                category: s.catAction,
                systemImage: "sidebar.trailing",
                shortcutHint: hint(.toggleRightPanel)
            ),
            score: 0
        ) {
            appState.setStudioRightPanel(inspectorActive ? .none : .artworkInspector)
        })

        if appState.canToggleFilterBar {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "act-toggle-focus",
                    title: s.toggleFilterBarTitle,
                    subtitle: appState.isFilterBarShown ? s.hideFilterBarSub : s.showFilterBarSub,
                    category: s.catAction,
                    systemImage: "line.3.horizontal.decrease.circle",
                    shortcutHint: "⇧⌘F"
                ),
                score: 0
            ) {
                appState.showFocusBar.toggle()
            })
        }

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "act-new-tab",
                title: s.newTabTitle,
                subtitle: s.newTabSub,
                category: s.catAction,
                systemImage: "plus.square.on.square",
                shortcutHint: hint(.newWorkspaceTab)
            ),
            score: 0
        ) {
            appState.openNewTab()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "act-tag-action-groups",
                title: s.tagActionGroupsTitle,
                subtitle: s.tagActionGroupsSub,
                category: s.catAction,
                systemImage: "bolt.horizontal"
            ),
            score: 0
        ) {
            appState.workbenchTab = .actionGroups
            appState.navigate(to: .tagWorkbench)
        })

        if let currentTrack = appState.currentTrack {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "act-reveal-current",
                    title: s.revealCurrentTitle,
                    subtitle: "\(currentTrack.displayTitle) · \(currentTrack.artistDisplay)",
                    category: s.catPlayback,
                    systemImage: "scope",
                    shortcutHint: hint(.revealCurrentTrack)
                ),
                score: 0
            ) {
                appState.selectedTrackIDs = [currentTrack.id]
                NotificationCenter.default.post(
                    name: Notification.Name("audio.sonokeep.revealCurrentTrack"),
                    object: currentTrack.id,
                    userInfo: ["trackID": currentTrack.id, "stateID": ObjectIdentifier(appState)]
                )
            })

            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "act-loop-a",
                    title: s.loopATitle,
                    subtitle: s.loopASub,
                    category: s.catPlayback,
                    systemImage: "arrow.right.to.line",
                    shortcutHint: "["
                ),
                score: 0
            ) {
                appState.setLoopPointA()
            })

            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "act-loop-b",
                    title: s.loopBTitle,
                    subtitle: s.loopBSub,
                    category: s.catPlayback,
                    systemImage: "arrow.left.to.line",
                    shortcutHint: "]"
                ),
                score: 0
            ) {
                appState.setLoopPointB()
            })
        }

        if appState.abLoop.pointASeconds != nil || appState.abLoop.pointBSeconds != nil {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "act-loop-clear",
                    title: s.loopClearTitle,
                    subtitle: s.loopClearSub,
                    category: s.catPlayback,
                    systemImage: "xmark.circle",
                    shortcutHint: "\\"
                ),
                score: 0
            ) {
                appState.clearABLoop()
            })
        }

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "act-onboarding",
                title: s.onboardingTitle,
                subtitle: s.onboardingSub,
                category: s.catAction,
                systemImage: "slider.horizontal.3"
            ),
            score: 0
        ) {
            appState.activeSheet = .onboarding
        })

        for sp in appState.smartPlaylists {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "sp-\(sp.id.uuidString)",
                    title: sp.name,
                    subtitle: s.smartPlaylistSubtitle,
                    category: s.catPlaylist,
                    systemImage: "gearshape"
                ),
                score: 0
            ) {
                appState.navigate(to: .smartPlaylist(sp.id))
            })
        }

        for mp in appState.manualPlaylists {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "mp-\(mp.id.uuidString)",
                    title: mp.name,
                    subtitle: mp.trackIDs.count == 1 ? s.oneTrackSubtitle : String(localized: "\(mp.trackIDs.count) tracks"),
                    category: s.catPlaylist,
                    systemImage: "music.note.list"
                ),
                score: 0
            ) {
                appState.navigate(to: .manualPlaylist(mp.id))
            })
        }

        return list
    }

    // MARK: - Keyboard & Fuzzy Matching

    private func clampedIndex(in list: [ResolvedEntry]) -> Int {
        guard !list.isEmpty else { return 0 }
        return max(0, min(selectedIndex, list.count - 1))
    }

    private func moveSelection(delta: Int) {
        let count = entries.count
        guard count > 0 else { return }
        selectedIndex = (selectedIndex + delta + count) % count
    }

    private func executeSelected() {
        guard !entries.isEmpty else { return }
        execute(entries[clampedIndex(in: entries)])
    }

    private func execute(_ entry: ResolvedEntry) {
        dismissPalette()
        entry.action()
    }

    private func dismissPalette() {
        trackSearchTask?.cancel()
        appState.isCommandPalettePresented = false
    }

    private func fuzzyScore(query: String, target: String) -> Int {
        let q = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let t = target.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        guard !q.isEmpty && !t.isEmpty else { return 0 }

        if t == q { return 1200 }
        if t.hasPrefix(q) { return 950 - min(200, t.count - q.count) }
        if let range = t.range(of: q) {
            let offset = t.distance(from: t.startIndex, to: range.lowerBound)
            let isWordStart = offset == 0 || !t[t.index(before: range.lowerBound)].isLetter
            return (isWordStart ? 780 : 620) - min(150, offset * 2)
        }

        var qIdx = q.startIndex
        var tIdx = t.startIndex
        var score = 0
        var consecutive = 0
        var prevChar: Character = " "

        while qIdx < q.endIndex && tIdx < t.endIndex {
            let tc = t[tIdx]
            if tc == q[qIdx] {
                consecutive += 1
                score += 18 + consecutive * 8
                if !prevChar.isLetter && !prevChar.isNumber {
                    score += 24
                }
                qIdx = q.index(after: qIdx)
            } else {
                consecutive = 0
            }
            prevChar = tc
            tIdx = t.index(after: tIdx)
        }

        return qIdx == q.endIndex ? max(1, score) : 0
    }
}
