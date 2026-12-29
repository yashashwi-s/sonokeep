import SwiftUI
import SonoKeepCore

enum IPadPaletteCommand: Hashable {
    case navigate(IPadSidebarDestination)
    case togglePlayback, next, previous, love, shuffle, repeatMode
    case inspector, audioLab, signalPath, nowPlaying, newWindow, playerWindow
    case session(UUID), song(UUID), album(String)
    case music(MusicSurface)
}

/// Keep the keyboard in the search field while the selected result follows arrow keys.
struct IPadCommandPaletteSheet: View {
    let state: IPadNowPlayingState
    let onChoose: (IPadPaletteCommand) -> Void

    @Environment(\.nowPlayingLibrary) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.supportsMultipleWindows) private var supportsWindows
    @Environment(\.dynamicTypeSize) private var type
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var matches: FuzzyLibrarySearchResults?
    @Environment(\.musicWorkspace) private var music
    @State private var selected: Choice?
    private enum Choice: Hashable {
        case command(IPadPaletteCommand)
    }

    private func choose(_ choice: Choice) {
        switch choice {
        case .command(let command):
            onChoose(command)
        }
    }

    private struct Result: Identifiable {
        let id: Choice
        let title: String
        let icon: String
        let detail: String
        let keywords: String

        init(surface: MusicSurface) {
            id = .command(.music(surface))
            title = surface.mobileTitle
            icon = "book.pages"
            detail = ""
            keywords = surface.displayName
        }

        init(_ id: IPadPaletteCommand, _ title: String, _ icon: String, detail: String = "", keywords: String = "") {
            self.id = .command(id)
            self.title = title
            self.icon = icon
            self.detail = detail
            self.keywords = keywords
        }
    }

    private struct Grouping: Identifiable {
        let id: String
        let rows: [Result]
    }

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func filtered(_ rows: [Result]) -> [Result] {
        let words = term.split(whereSeparator: \.isWhitespace)
        return rows.filter { row in
            let text = "\(row.title) \(row.keywords)"
            return words.allSatisfy { text.localizedStandardContains(String($0)) }
        }
    }

    private var groups: [Grouping] {
        var destinations: [IPadSidebarDestination] = [.home]
        destinations += MobileLibraryCategory.allCases.map { .library($0) }
        destinations += MobileCollectionDestination.allCases.map { .collection($0) }
        destinations += [.search, .openSubsonic, .radio, .listeningJournal, .studioLink, .macSync, .importMusic, .settings]
        let navigation = destinations.map { item in
            Result(.navigate(item), item.title, item.systemImage,
                   keywords: item == .openSubsonic ? "OpenSubsonic Navidrome"
                       : item == .studioLink ? "Studio Link Mac Console Remote VU LUFS TLS-PSK"
                       : item == .importMusic ? "Import" : "")
        }
        let waveNInstruments = MobileWaveNInstrument.allCases.map { instrument in
            Result(.navigate(.waveN(instrument)), instrument.title, instrument.systemImage,
                   detail: instrument.subtitle, keywords: instrument.searchKeywords)
        }
        let hasTrack = state.currentTrack != nil
        let loved = state.currentTrack?.isLoved == true
        var commands: [Result] = [
            Result(.togglePlayback, state.isPlaying ? String(localized: "Pause") : String(localized: "Play"), state.isPlaying ? "pause.fill" : "play.fill", keywords: "Play Pause")
        ]
        if music != nil { commands += MusicSurface.allCases.map(Result.init(surface:)) }
        if hasTrack {
            commands.append(Result(.next, String(localized: "Next Song"), "forward.fill", keywords: "track"))
            commands.append(Result(.previous, String(localized: "Previous Song"), "backward.fill", keywords: "track"))
            commands.append(Result(.love, loved ? String(localized: "Remove from Loved") : String(localized: "Love Current Song"), loved ? "heart.fill" : "heart", keywords: "love current song"))
        }
        commands.append(contentsOf: [
            Result(.shuffle, String(localized: "Toggle Shuffle"), "shuffle"),
            Result(.repeatMode, String(localized: "Cycle Repeat"), "repeat"),
            Result(.inspector, String(localized: "Toggle Listening Inspector"), "sidebar.right"),
            Result(.audioLab, String(localized: "Open Sound & EQ"), "slider.horizontal.3", keywords: "Audio Lab Equalizer"),
            Result(.signalPath, String(localized: "Open Signal Path"), "waveform.path"),
            Result(.nowPlaying, String(localized: "Open Full Now Playing"), "play.rectangle")
        ])
        if supportsWindows {
            commands.append(Result(.newWindow, String(localized: "New Window"), "macwindow.badge.plus"))
            commands.append(Result(.playerWindow, String(localized: "New Player Window"), "rectangle.split.2x1"))
        }
        let sessions = state.savedQueues.map { queue in
            Result(.session(queue.id), queue.name, queue.id == state.activeSavedQueueID ? "checkmark.circle" : "list.bullet",
                   detail: MobileLibraryFormatting.songCountLabel(queue.trackIDs.count), keywords: String(localized: "Saved Queue"))
        }
        var sections = [
            Grouping(id: "Navigate", rows: filtered(navigation)),
            Grouping(id: "Studio Instruments", rows: filtered(waveNInstruments)),
            Grouping(id: "Playback & Workspace", rows: filtered(commands)),
            Grouping(id: "Saved Queues", rows: filtered(sessions))
        ]
        if !term.isEmpty, let matches, matches.query == term {
            sections.append(Grouping(id: "Songs", rows: matches.songs.map {
                Result(.song($0.trackID), $0.title, "play.circle", detail: $0.artist)
            }))
            sections.append(Grouping(id: "Albums", rows: matches.albums.map {
                Result(.album($0.albumKey), $0.album, "square.stack", detail: $0.albumArtist)
            }))
            sections.append(Grouping(id: "Playlists", rows: matches.playlists.map {
                let destination: IPadSidebarDestination = $0.isSmart ? .smartPlaylist($0.playlistID) : .playlist($0.playlistID)
                return Result(.navigate(destination), $0.name, destination.systemImage)
            }))
        }
        return sections.filter { !$0.rows.isEmpty }
    }

    var body: some View {
        let sections = groups
        let ids = sections.flatMap { $0.rows.map(\.id) }
        let current = selected.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search commands and music", text: $query)
                        .focused($focused)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.go)
                        .onSubmit { if let current { choose(current) } }
                        .onKeyPress(.upArrow) { move(-1, in: ids, current: current) }
                        .onKeyPress(.downArrow) { move(1, in: ids, current: current) }
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal).frame(minHeight: 52)
                Divider()
                ScrollViewReader { proxy in
                    List {
                        ForEach(sections) { section in
                            Section(LocalizedStringKey(section.id)) {
                                ForEach(section.rows) { row in
                                    resultRow(row, highlighted: row.id == current)
                                        .id(row.id)
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .overlay {
                        // Not while the library is still being searched.
                        if ids.isEmpty, library == nil || matches?.query == term {
                            ContentUnavailableView.search(text: term)
                        }
                    }
                    .onChange(of: current) { _, next in
                        if let next { proxy.scrollTo(next) }
                    }
                }
            }
            .navigationTitle("Command Palette")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .mobilePresentationSizingPage()
        .mobileSheetTheme()
        .onAppear { focused = true }
        .onChange(of: query) { _, _ in selected = nil }
        .task(id: term) {
            guard !term.isEmpty, let library else {
                matches = nil
                return
            }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let result = await library.search(query: term, limitPerCategory: 5)
            guard !Task.isCancelled else { return }
            matches = result
        }
    }

    private func move(_ step: Int, in ids: [Choice], current: Choice?) -> KeyPress.Result {
        guard let current, let index = ids.firstIndex(of: current) else { return .ignored }
        selected = ids[(index + step + ids.count) % ids.count]
        return .handled
    }

    private func resultRow(_ row: Result, highlighted: Bool) -> some View {
        Button { choose(row.id) } label: {
            HStack {
                Image(systemName: row.icon).mobileIconColumn(28).foregroundStyle(palette.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                    if !row.detail.isEmpty { Text(row.detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if highlighted && !type.isAccessibilitySize {
                    Image(systemName: "return").foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mobilePointerHover(.highlight)
        .listRowBackground(highlighted ? palette.accentSoftFill : Color.clear)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }
}
