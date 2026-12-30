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
        let action: @MainActor () -> Void
        var id: String { item.id }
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
            baseCandidates = buildCandidates()
            selectedIndex = 0
            takeTheKeyboard()
            refreshResults(for: query)
            hasLoadedEntries = true
        }
        .onDisappear {
            trackSearchTask?.cancel()
            trackSearchTask = nil
        }
        .onChange(of: query) { _, newValue in
            selectedIndex = 0
            refreshResults(for: newValue)
        }
        .onKeyPressIfAvailable(.upArrow) {
            moveSelection(delta: -1)
            return .handled
        }
        .onKeyPressIfAvailable(.downArrow) {
            moveSelection(delta: 1)
            return .handled
        }
        .onKeyPressIfAvailable(.escape) {
            dismissPalette()
            return .handled
        }
        .onKeyPressIfAvailable(.return) {
            executeSelected()
            return .handled
        }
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
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                                paletteRow(entry: entry, isSelected: idx == clampedIndex(in: entries))
                                    .id(entry.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        selectedIndex = idx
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
        let primaryText = isSelected ? palette.ink : palette.ink
        let secondaryText = isSelected ? palette.secondaryInk : palette.tertiaryInk
        let iconTint = isSelected ? palette.accentText : palette.secondaryInk
        let isKeyShortcut = entry.item.shortcutHint.map { hint in
            hint.contains("⌘") || hint.contains("⇧") || hint.contains("⌥") || hint.contains("⌃") || hint == "[" || hint == "]" || hint == "\\"
        } ?? false

        return HStack(spacing: 9) {
            Image(systemName: entry.item.systemImage)
                .font(SKTokens.bodyFont(textSize))
                .foregroundStyle(iconTint)
                .frame(width: 18, alignment: .center)

            VStack(alignment: .leading, spacing: 1) {
                Text(entry.item.title)
                    .font(SKTokens.bodyFont(textSize, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(primaryText)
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
        .background(
            isSelected ? palette.selectionBackground : Color.clear,
            in: RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .strokeBorder(
                    isSelected ? palette.selectionBorder : Color.clear,
                    lineWidth: isSelected ? SKTokens.hairlineWidth(increaseContrast: colorSchemeContrast == .increased) : 0
                )
        )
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
                category: String(localized: "Track"),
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
        query.allSatisfy(\.isASCII) ? [.caseInsensitive] : [.caseInsensitive, .diacriticInsensitive]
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

    private func dynamicShortcutHint(_ command: SonoKeepCommandID) -> String? {
        let assignment = appState.shortcutAssignment(for: command)
        return assignment.combo?.displayString
    }

    // MARK: - Candidate Builder

    private func buildCandidates() -> [ResolvedEntry] {
        var list: [ResolvedEntry] = []
        let hasCurrentTrack = (appState.currentTrack != nil)
        let hasSelectionOrTrack = (!appState.selectedTracks.isEmpty || hasCurrentTrack)
        let hasLibraryTracks = !appState.shouldShowEmptyLibrary

        let destinations: [(SidebarDestination, String, String, String, String?)] = [
            (.home, String(localized: "Home / Listen Now"), String(localized: "Customizable local listening hub, instant mixes & forgotten gems"), "house", nil),
            (.allTracks, String(localized: "All Tracks"), String(localized: "Main track library"), "music.note.list", dynamicShortcutHint(.goToAllTracks)),
            (.recentlyAdded, String(localized: "Recently Added"), String(localized: "Newest tracks in library"), "clock", "⌥⌘2"),
            (.albums, String(localized: "Albums"), String(localized: "Album grid and multi-disc tracklists"), "square.stack", dynamicShortcutHint(.goToAlbums)),
            (.artists, String(localized: "Artists"), String(localized: "Artist browser"), "music.mic", dynamicShortcutHint(.goToArtists)),
            (.genres, String(localized: "Genres"), String(localized: "Browse by genre"), "guitars", "⌥⌘5"),
            (.classical, String(localized: "Classical"), String(localized: "Composers, works, conductors, and movements"), "music.quarternote.3", "⌥⌘6"),
            (.inbox, String(localized: "Go to Inbox"), String(localized: "Review and file staged albums into library"), "tray", dynamicShortcutHint(.goToInbox)),
            (.radio, String(localized: "Go to Radio"), String(localized: "Sonic Radio and metadata stations"), "dot.radiowaves.left.and.right", "⌥⌘8"),
            (.insights(.overview), String(localized: "Go to Insights"), String(localized: "Collection Insights and Year in Review"), "chart.bar.xaxis", "⌥⌘9"),
            (.insights(.yearInReview), String(localized: "Year in Review"), String(localized: "Local listening report and export card"), "calendar.badge.clock", nil),
            (.folders, String(localized: "Folders"), String(localized: "Filesystem folder hierarchy"), "folder", dynamicShortcutHint(.goToFolders)),
            (.yearsAndDecades, String(localized: "Years & Decades"), String(localized: "Timeline and decade filter"), "calendar", nil),
            (.hiResAndFormats, String(localized: "Formats & Hi-Res"), String(localized: "Filter by codec, sample rate, and bit depth"), "hifispeaker", nil),
            (.tagWorkbench, String(localized: "Tag Workbench"), String(localized: "Find & Replace, Case, Auto-Tag, ReplayGain"), "tag", dynamicShortcutHint(.openTagWorkbench)),
            (.libraryHealth, String(localized: "Library Health"), String(localized: "Audit covers, missing tags, and rip verification"), "checkmark.seal", dynamicShortcutHint(.openLibraryHealth)),
            (.duplicateFinder, String(localized: "Duplicates"), String(localized: "Quality matrix duplicate review"), "doc.on.doc", nil),
            (.genreCleanup, String(localized: "Genre Cleanup"), String(localized: "Normalize and merge genre names"), "text.badge.checkmark", nil),
            (.virtualTags, String(localized: "Virtual Tags"), String(localized: "Computed expression tags for columns and search"), "function", nil),
            (.cueAndConverter, String(localized: "CUE & Convert"), String(localized: "Split CUE sheets and convert formats"), "arrow.triangle.2.circlepath", nil),
            (.importExport, String(localized: "Import & Export"), String(localized: "Import wizard, incremental re-import, CSV/JSON, and M3U8"), "arrow.left.arrow.right.square", nil),
            (.eqAndDSP, String(localized: "Equalizer & Effects"), String(localized: "Parametric EQ, AutoEQ headphones, crossfeed"), "slider.vertical.3", dynamicShortcutHint(.openEqualizer)),
            (.playQueue, String(localized: "Queue & History"), String(localized: "Reorder queue and view play history"), "list.bullet.indent", dynamicShortcutHint(.showQueue))
        ]

        for (dest, title, sub, icon, hint) in destinations {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(id: "view-\(title)", title: title, subtitle: sub, category: String(localized: "View"), systemImage: icon, shortcutHint: hint),
                score: 0
            ) {
                appState.navigate(to: dest)
            })
        }

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "view-devices",
                title: String(localized: "Go to Devices"),
                subtitle: String(localized: "Portable players, SD cards, USB, car drives, and Rockbox sync"),
                category: String(localized: "View"),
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
                title: surface.musicTitle, subtitle: "", category: String(localized: "View"), systemImage: "waveform", shortcutHint: nil),
                score: 0) { appState.openMusic(surface) })
        }
        list.append(ResolvedEntry(item: CommandPaletteItem(id: "music-gatefold",
            title: musicText("deck.gatefold", "Gatefold"), subtitle: MusicSurface.rehearsal.musicTitle,
            category: String(localized: "View"), systemImage: "book", shortcutHint: nil),score: 0) {
                appState.openMusic(.rehearsal,gatefold: true)
        })
        list.append(ResolvedEntry(item: CommandPaletteItem(id: "music-flight",
            title: musicText("flight.title", "Listening Room"), subtitle: musicText("flight.count", "3 sample albums · 7 tracks · Offline"),
            category: String(localized: "View"), systemImage: "headphones", shortcutHint: nil),score: 0) {
                appState.showsListeningFlight = true
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-open-dsp-lab",
                title: String(localized: "Audiophile DSP Lab"),
                subtitle: String(localized: "Interactive EQ curve, Convolution IR, Stereo Matrix, Sweet Fades & Silence Trimmer"),
                category: String(localized: "Audio"),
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
                title: String(localized: "Night Contour & Clipping Meter"),
                subtitle: String(localized: "ISO 226:2023 loudness contour, NIOSH/WHO hearing dose, clipping LED & DAC fine trim"),
                category: String(localized: "Audio"),
                systemImage: "moon.stars"
            ),
            score: 0
        ) {
            appState.openNightContourAndClipping()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-waven-tone-console",
                title: String(localized: "Tone Console & Ear-Match Bench"),
                subtitle: String(localized: "6-band Tone Console, EqualizerAPO text import and export, ear resonance sweep"),
                category: String(localized: "Audio"),
                systemImage: "tuningfork"
            ),
            score: 0
        ) {
            appState.openToneConsoleAndEarMatch()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-waven-import-apo",
                title: String(localized: "Import EqualizerAPO (.txt)…"),
                subtitle: String(localized: "Parse EqualizerAPO / AutoEQ parametric text filters directly into SonoKeep EQ"),
                category: String(localized: "Audio"),
                systemImage: "square.and.arrow.down"
            ),
            score: 0
        ) {
            appState.presentImportEqualizerAPOPanel()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-waven-pressing-forensics",
                title: String(localized: "Pressing Forensics & Bit Comparator"),
                subtitle: String(localized: "Compare two files sample by sample, check files for damage, and compare editions of an album"),
                category: String(localized: "Inspect"),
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
                    title: String(localized: "Annotated Folio (Track Marginalia)"),
                    subtitle: String(localized: "Time-coded listening notes, PDF booklet page anchors & Markdown/JSON export"),
                    category: String(localized: "Inspect"),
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
                title: String(localized: "Analytical Meters (Spectrum & Stereo dBFS)"),
                subtitle: String(localized: "Open live 48-band spectrum, stereo RMS & peak-hold meters in the Right Panel"),
                category: String(localized: "Audio"),
                systemImage: "chart.bar.xaxis"
            ),
            score: 0
        ) {
            appState.openAnalyticalMeters()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-open-abx-comparator",
                title: String(localized: "Double-Blind ABX Comparator"),
                subtitle: String(localized: "Compare two versions at the same loudness without knowing which one plays"),
                category: String(localized: "Audio"),
                systemImage: "ear.and.waveform"
            ),
            score: 0
        ) {
            appState.openABXComparator()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-open-live-radio",
                title: String(localized: "Live Internet Radio Tuner"),
                subtitle: String(localized: "Stream lossless FLAC and curated independent stations on demand"),
                category: String(localized: "Listen"),
                systemImage: "antenna.radiowaves.left.and.right"
            ),
            score: 0
        ) {
            appState.openLiveInternetRadio()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-open-discovery-lab",
                title: String(localized: "Discovery Lab (Sonic Journeys & Credits)"),
                subtitle: String(localized: "A → B musical bridges, Mood & Energy Quadrant, Album of the Day, and local credits graph"),
                category: String(localized: "Listen"),
                systemImage: "waveform.path"
            ),
            score: 0
        ) {
            appState.openDiscoveryLab()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-open-integrity-verifier",
                title: String(localized: "Batch Audio Integrity Verifier"),
                subtitle: String(localized: "Stream-decode lossless files read-only to detect truncated or corrupt tracks"),
                category: String(localized: "Tools"),
                systemImage: "checkmark.shield"
            ),
            score: 0
        ) {
            appState.openAudioIntegrityVerifier()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-open-listening-journal",
                title: String(localized: "Listening Journal & Streaks"),
                subtitle: String(localized: "Browse full play history, listening streaks, and export or import CSV/JSON"),
                category: String(localized: "Insights"),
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
                    title: String(localized: "Synchronized Lyrics Studio (.lrc)"),
                    subtitle: String(localized: "Tap-to-sync timestamps and save a sidecar .lrc file for the active track"),
                    category: String(localized: "Inspect"),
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
                title: String(localized: "Scan Library Spectral Integrity"),
                subtitle: String(localized: "Check lossless files for fake hi-res, upsampling, and lossy transcodes"),
                category: String(localized: "Tools"),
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
                    title: String(localized: "File into Library"),
                    subtitle: String(localized: "Move selected Inbox albums into your library"),
                    category: String(localized: "Inbox"),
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
                    title: String(localized: "Keep Copy"),
                    subtitle: String(localized: "Mark focused duplicate copy as Recommended Keep"),
                    category: String(localized: "Duplicates"),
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
                    title: String(localized: "Trash Other Copies"),
                    subtitle: String(localized: "Move non-kept duplicate copies to Trash"),
                    category: String(localized: "Duplicates"),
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
                    title: String(localized: "Not This"),
                    subtitle: String(localized: "Skip and down-weight selected Radio track"),
                    category: String(localized: "Radio"),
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
                shortcutHint = dynamicShortcutHint(cmd)
            } else {
                shortcutHint = isActive ? String(localized: "Active") : nil
            }
            let subtitle = isActive
                ? String(localized: "Active · \(layout.summaryDescription)")
                : layout.summaryDescription
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "layout-\(layout.id.uuidString)",
                    title: String(localized: "Layout: \(layout.displayName)"),
                    subtitle: subtitle,
                    category: String(localized: "Layout"),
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
                title: String(localized: "Save Current Layout…"),
                subtitle: String(localized: "Save columns, browser panes, right panel, and sort order"),
                category: String(localized: "Layout"),
                systemImage: "square.and.arrow.down"
            ),
            score: 0
        ) {
            appState.activeSheet = .saveLayout
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-manage-layouts",
                title: String(localized: "Manage Layouts…"),
                subtitle: String(localized: "Rename, duplicate, reset, or delete saved layouts"),
                category: String(localized: "Layout"),
                systemImage: "slider.horizontal.3"
            ),
            score: 0
        ) {
            appState.isManageLayoutsSheetPresented = true
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-configure-columns",
                title: String(localized: "Configure Table Columns…"),
                subtitle: String(localized: "Toggle, reorder, and set column widths for \(appState.activeLayout.displayName)"),
                category: String(localized: "Appearance"),
                systemImage: "tablecells"
            ),
            score: 0
        ) {
            appState.isColumnConfigSheetPresented = true
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-customize-sidebar",
                title: String(localized: "Customize Sidebar…"),
                subtitle: String(localized: "Show, hide, or reorder sidebar sections and destinations"),
                category: String(localized: "Appearance"),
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
                    title: mode == .none ? String(localized: "Right Panel: Hide") : String(localized: "Right Panel: \(mode.displayName)"),
                    subtitle: String(localized: "Switch trailing side panel"),
                    category: String(localized: "View"),
                    systemImage: mode.systemImage,
                    shortcutHint: isCurrent ? String(localized: "Active") : nil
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
                    subtitle: String(localized: "Adjust vertical row spacing across tables, sidebar, and queue"),
                    category: String(localized: "Appearance"),
                    systemImage: "line.3.horizontal",
                    shortcutHint: isCurrent ? String(localized: "Active") : nil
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
                    title: String(localized: "Show Spectrogram"),
                    subtitle: String(localized: "Inspect spectral cutoff and integrity verdict"),
                    category: String(localized: "Inspect"),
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
                    title: String(localized: "Play Random Album"),
                    subtitle: String(localized: "Start an album session from a random album in the current view"),
                    category: String(localized: "Playback"),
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
                    title: String(localized: "Play Random Unheard Album"),
                    subtitle: String(localized: "Pick an unplayed album from the current view and play it front-to-back"),
                    category: String(localized: "Playback"),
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
                    title: appState.isNeedleDropActive ? String(localized: "Stop Needle Drop Audition") : String(localized: "Needle Drop Audition (15s)"),
                    subtitle: String(localized: "Quick-audition queue tracks at 25% for 15 seconds each"),
                    category: String(localized: "Playback"),
                    systemImage: "record.circle",
                    shortcutHint: appState.isNeedleDropActive ? String(localized: "On") : nil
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
                    title: String(localized: "Copy Track Info"),
                    subtitle: String(localized: "Copy formatted Artist – Title [Format · DR] for selected or playing track"),
                    category: String(localized: "Action"),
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
                    title: String(localized: "Start Radio from Selection"),
                    subtitle: String(localized: "Seed Sonic or Metadata Radio from selected or playing track"),
                    category: String(localized: "Listen"),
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
                    title: String(localized: "Open Digital Booklet"),
                    subtitle: String(localized: "Open PDF booklet and folder scans in dedicated window"),
                    category: String(localized: "Inspect"),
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
                title: String(localized: "Output Devices & AirPlay"),
                subtitle: String(localized: "Switch CoreAudio DAC or AirPlay output"),
                category: String(localized: "Playback"),
                systemImage: "airplayaudio",
                shortcutHint: dynamicShortcutHint(.openAudioOutput)
            ),
            score: 0
        ) {
            appState.refreshAudioDevices()
            appState.showAudioOutputPopover = true
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-volume-up",
                title: String(localized: "Volume Up"),
                subtitle: String(localized: "Increase in-app playback volume"),
                category: String(localized: "Playback"),
                systemImage: "speaker.plus",
                shortcutHint: dynamicShortcutHint(.volumeUp)
            ),
            score: 0
        ) {
            appState.isMuted = false
            appState.setVolume(appState.volume + 0.05)
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-volume-down",
                title: String(localized: "Volume Down"),
                subtitle: String(localized: "Decrease in-app playback volume"),
                category: String(localized: "Playback"),
                systemImage: "speaker.minus",
                shortcutHint: dynamicShortcutHint(.volumeDown)
            ),
            score: 0
        ) {
            appState.isMuted = false
            appState.setVolume(appState.volume - 0.05)
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-bigger-text",
                title: String(localized: "Bigger Text"),
                subtitle: String(localized: "Increase UI and table text size"),
                category: String(localized: "Appearance"),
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
                title: String(localized: "Smaller Text"),
                subtitle: String(localized: "Decrease UI and table text size"),
                category: String(localized: "Appearance"),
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
                    title: String(localized: "Restart Track"),
                    subtitle: String(localized: "Clear saved resume position and start from 0:00"),
                    category: String(localized: "Playback"),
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
                    title: String(localized: "Export Year in Review Card"),
                    subtitle: String(localized: "Render local Story, Square, or Wide PNG summary"),
                    category: String(localized: "Insights"),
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
                    title: appState.playbackStatus == .playing ? String(localized: "Pause Playback") : String(localized: "Play / Resume Playback"),
                    subtitle: appState.currentTrack.map { "\($0.displayTitle) · \($0.artistDisplay)" } ?? String(localized: "Play selected or first track"),
                    category: String(localized: "Playback"),
                    systemImage: appState.playbackStatus == .playing ? "pause.fill" : "play.fill",
                    shortcutHint: dynamicShortcutHint(.playPause)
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
                    title: String(localized: "Next Track"),
                    subtitle: String(localized: "Advance queue"),
                    category: String(localized: "Playback"),
                    systemImage: "forward.end.fill",
                    shortcutHint: dynamicShortcutHint(.nextTrack)
                ),
                score: 0
            ) {
                Task { await appState.nextTrack() }
            })

            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-prev",
                    title: String(localized: "Previous Track"),
                    subtitle: String(localized: "Restart or previous track"),
                    category: String(localized: "Playback"),
                    systemImage: "backward.end.fill",
                    shortcutHint: dynamicShortcutHint(.previousTrack)
                ),
                score: 0
            ) {
                Task { await appState.previousTrack() }
            })

            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-stop-after",
                    title: appState.stopAfterCurrent ? String(localized: "Disable Stop After Current Track") : String(localized: "Stop After Current Track"),
                    subtitle: String(localized: "Stop playback when the current track ends"),
                    category: String(localized: "Playback"),
                    systemImage: "stop.circle",
                    shortcutHint: appState.stopAfterCurrent ? String(localized: "On") : dynamicShortcutHint(.stopAfterCurrent)
                ),
                score: 0
            ) {
                appState.stopAfterCurrent.toggle()
                appState.showToast(appState.stopAfterCurrent ? String(localized: "Stop After Current Enabled") : String(localized: "Stop After Current Disabled"))
            })

            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-stop-after-album",
                    title: appState.stopAfterCurrentAlbum ? String(localized: "Disable Stop After Current Album") : String(localized: "Stop After Current Album"),
                    subtitle: String(localized: "Stop playback after the last track of the current album"),
                    category: String(localized: "Playback"),
                    systemImage: "stop.circle.fill",
                    shortcutHint: appState.stopAfterCurrentAlbum ? String(localized: "On") : nil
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
                    title: String(localized: "Fade Out & Stop (3s)"),
                    subtitle: String(localized: "Smoothly ramp down volume over 3 seconds and stop playback"),
                    category: String(localized: "Playback"),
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
                title: appState.cursorFollowsPlayback ? String(localized: "Disable Cursor Follows Playback") : String(localized: "Cursor Follows Playback"),
                subtitle: String(localized: "Keep track selection synced to the active playing track"),
                category: String(localized: "Playback"),
                systemImage: "arrow.down.to.line",
                shortcutHint: appState.cursorFollowsPlayback ? String(localized: "On") : nil
            ),
            score: 0
        ) {
            appState.setCursorFollowsPlayback(!appState.cursorFollowsPlayback)
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-playback-follows-cursor",
                title: appState.playbackFollowsCursor ? String(localized: "Disable Playback Follows Cursor") : String(localized: "Playback Follows Cursor"),
                subtitle: String(localized: "Play the currently highlighted track when the active track ends"),
                category: String(localized: "Playback"),
                systemImage: "cursorarrow.click",
                shortcutHint: appState.playbackFollowsCursor ? String(localized: "On") : nil
            ),
            score: 0
        ) {
            appState.setPlaybackFollowsCursor(!appState.playbackFollowsCursor)
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-auto-skip-low-rated",
                title: appState.autoSkipLowRatedInShuffle ? String(localized: "Disable Auto-Skip ≤ 1★ in Shuffle") : String(localized: "Auto-Skip ≤ 1★ in Shuffle"),
                subtitle: String(localized: "Skip tracks rated 1 star or lower during shuffle playback"),
                category: String(localized: "Playback"),
                systemImage: "forward.end",
                shortcutHint: appState.autoSkipLowRatedInShuffle ? String(localized: "On") : nil
            ),
            score: 0
        ) {
            appState.setAutoSkipLowRatedInShuffle(!appState.autoSkipLowRatedInShuffle)
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "cmd-shuffle-albums",
                title: appState.shuffleMode == .albums ? String(localized: "Turn Off Album Shuffle") : String(localized: "Shuffle Whole Albums"),
                subtitle: String(localized: "Keep tracks within each album ordered"),
                category: String(localized: "Playback"),
                systemImage: "shuffle",
                shortcutHint: appState.shuffleMode == .albums ? String(localized: "On") : nil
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
                    title: String(localized: "Auto-DJ: Never Played Mix"),
                    subtitle: String(localized: "Queue unplayed tracks"),
                    category: String(localized: "Auto-DJ"),
                    systemImage: "waveform.path"
                ),
                score: 0
            ) {
                Task { await appState.startAutoDJ(seed: .neverPlayed) }
            })

            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-autodj-forgotten",
                    title: String(localized: "Auto-DJ: Forgotten Favorites Mix"),
                    subtitle: String(localized: "Queue highly rated tracks not heard recently"),
                    category: String(localized: "Auto-DJ"),
                    systemImage: "heart"
                ),
                score: 0
            ) {
                Task { await appState.startAutoDJ(seed: .forgottenFavorites) }
            })

            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "cmd-autodj-hires",
                    title: String(localized: "Auto-DJ: Hi-Res Discovery Mix"),
                    subtitle: String(localized: "Queue Hi-Res PCM, DSD, and lossless tracks"),
                    category: String(localized: "Auto-DJ"),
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
                title: String(localized: "Toggle Mini Player"),
                subtitle: String(localized: "Show or hide compact player window"),
                category: String(localized: "Playback"),
                systemImage: "pip",
                shortcutHint: dynamicShortcutHint(.toggleMiniPlayer)
            ),
            score: 0
        ) {
            appState.toggleMiniPlayer()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "act-health",
                title: String(localized: "Run Library Health Scan"),
                subtitle: String(localized: "Audit artwork, missing tags, and file integrity"),
                category: String(localized: "Action"),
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
                title: String(localized: "Create Database Backup"),
                subtitle: String(localized: "Save a dated copy of the library"),
                category: String(localized: "Action"),
                systemImage: "externaldrive.badge.checkmark"
            ),
            score: 0
        ) {
            Task { await appState.createDatabaseBackup() }
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "act-scan-sources",
                title: String(localized: "Scan All Library Sources"),
                subtitle: String(localized: "Re-index online monitored folders"),
                category: String(localized: "Action"),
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
                title: String(localized: "New Smart Playlist…"),
                subtitle: String(localized: "Create a rule-based playlist"),
                category: String(localized: "Action"),
                systemImage: "gearshape"
            ),
            score: 0
        ) {
            appState.activeSheet = .smartPlaylistEditor(nil)
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "act-new-manual",
                title: String(localized: "New Manual Playlist…"),
                subtitle: String(localized: "Create an empty playlist"),
                category: String(localized: "Action"),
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
                    title: appState.studioFilters ? String(localized: "Hide Column Browser") : String(localized: "Show Column Browser"),
                    subtitle: String(localized: "Toggle cascading column browser panes"),
                    category: String(localized: "Action"),
                    systemImage: "rectangle.split.3x1",
                    shortcutHint: dynamicShortcutHint(.toggleColumnBrowser)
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
                title: inspectorActive ? String(localized: "Hide Inspector") : String(localized: "Show Inspector"),
                subtitle: String(localized: "Toggle right-hand inspector drawer"),
                category: String(localized: "Action"),
                systemImage: "sidebar.trailing",
                shortcutHint: dynamicShortcutHint(.toggleRightPanel)
            ),
            score: 0
        ) {
            appState.setStudioRightPanel(inspectorActive ? .none : .artworkInspector)
        })

        if appState.canToggleFilterBar {
            list.append(ResolvedEntry(
                item: CommandPaletteItem(
                    id: "act-toggle-focus",
                    title: String(localized: "Toggle Filter Bar"),
                    subtitle: appState.isFilterBarShown ? String(localized: "Hide filter bar") : String(localized: "Show filter bar"),
                    category: String(localized: "Action"),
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
                title: String(localized: "New Workspace Tab"),
                subtitle: String(localized: "Open an independent library browsing tab"),
                category: String(localized: "Action"),
                systemImage: "plus.square.on.square",
                shortcutHint: dynamicShortcutHint(.newWorkspaceTab)
            ),
            score: 0
        ) {
            appState.openNewTab()
        })

        list.append(ResolvedEntry(
            item: CommandPaletteItem(
                id: "act-tag-action-groups",
                title: String(localized: "Tag Action Groups"),
                subtitle: String(localized: "Run multi-step tag transformation pipelines"),
                category: String(localized: "Action"),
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
                    title: String(localized: "Go to Current Track"),
                    subtitle: "\(currentTrack.displayTitle) · \(currentTrack.artistDisplay)",
                    category: String(localized: "Playback"),
                    systemImage: "scope",
                    shortcutHint: dynamicShortcutHint(.revealCurrentTrack)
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
                    title: String(localized: "Set Loop Point A"),
                    subtitle: String(localized: "Mark A-B loop start at current playhead"),
                    category: String(localized: "Playback"),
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
                    title: String(localized: "Set Loop Point B"),
                    subtitle: String(localized: "Mark A-B loop end at current playhead"),
                    category: String(localized: "Playback"),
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
                    title: String(localized: "Clear A-B Loop"),
                    subtitle: String(localized: "Remove active A-B loop points"),
                    category: String(localized: "Playback"),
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
                title: String(localized: "Open Library Setup…"),
                subtitle: String(localized: "Add folders, file safety policy, and XML import"),
                category: String(localized: "Action"),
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
                    subtitle: String(localized: "Smart Playlist"),
                    category: String(localized: "Playlist"),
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
                    subtitle: mp.trackIDs.count == 1 ? String(localized: "1 track") : String(localized: "\(mp.trackIDs.count) tracks"),
                    category: String(localized: "Playlist"),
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
