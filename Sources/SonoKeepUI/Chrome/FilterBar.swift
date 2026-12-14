import SwiftUI
import SonoKeepCore

/// Unified 28pt Finder-style filter bar consolidating Focus facet chips, active search/column filter
/// match counts, Clear, and Save as Smart Playlist. Shown only when searching, filtering, or toggled via ⇧⌘F.
public struct FilterBar: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    let availableDecades: [Int]
    let availableGenres: [String]

    @State private var showSaveSmartPopover: Bool = false
    @State private var smartPlaylistName: String = ""
    @FocusState private var isSmartPlaylistFieldFocused: Bool

    public init(availableDecades: [Int], availableGenres: [String]) {
        self.availableDecades = availableDecades
        self.availableGenres = availableGenres
    }

    private var hasQuery: Bool {
        !appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasActiveColumnFilters: Bool {
        appState.columnBrowserSelections.values.contains { !$0.isEmpty } || appState.extraFacetSelections.values.contains { !$0.isEmpty }
    }

    private var hasAnyActiveFilter: Bool {
        hasQuery || appState.focusFilter.isActive || hasActiveColumnFilters || !appState.metadataPivotFilters.isEmpty
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(appState.metadataPivotFilters) { pivot in
                            HStack(spacing: 4) {
                                Text(pivot.chipLabel)
                                    .font(SKTokens.captionFont(textSize, weight: .medium))
                                    .foregroundStyle(palette.accentText)
                                    .lineLimit(1)
                                Button {
                                    appState.removeMetadataPivotFilter(id: pivot.id)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(palette.accentText)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove filter \(pivot.chipLabel)")
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(palette.accentSoftFill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(palette.accent.opacity(0.45), lineWidth: 1)
                            )
                            .focusable(true)
                            .onKeyPressIfAvailable(.escape) {
                                appState.clearLatestMetadataPivotFilter() ? .handled : .ignored
                            }
                        }

                        formatMenu
                        hiResToggle
                        losslessToggle
                        dr10Toggle
                        decadeMenu
                        genreMenu
                        ratingMenu
                        unplayedToggle
                        missingArtToggle
                        hideSuspectToggle
                    }
                }

                if hasAnyActiveFilter {
                    Divider()
                        .frame(height: 14)

                    Text("\(appState.effectiveDisplayedTrackCount.formatted()) of \(appState.currentDestinationUnfilteredCount.formatted())")
                        .font(SKTokens.monoCaption(textSize))
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                        .fixedSize()

                    Button("Clear") {
                        clearAllFilters()
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .foregroundStyle(palette.secondaryInk)
                    .help("Clear Search and Filters (Esc)")

                    if hasQuery || appState.focusFilter.isActive {
                        Button("Save as Smart Playlist…") {
                            smartPlaylistName = suggestedSmartPlaylistName()
                            showSaveSmartPopover = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                        .popover(isPresented: $showSaveSmartPopover, arrowEdge: .bottom) {
                            saveSmartPlaylistPopover
                                .skThemedPresentation(appState: appState)
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(palette.background)

            Rectangle()
                .fill(palette.hairline)
                .frame(height: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
        }
    }

    // MARK: - Native Controls

    private var formatMenu: some View {
        Menu {
            Button("Any Format") {
                appState.focusFilter.formats.removeAll()
            }
            Divider()
            ForEach(AudioFormat.allCases.filter { $0 != .unknown }, id: \.self) { fmt in
                Toggle(
                    fmt.displayName,
                    isOn: Binding(
                        get: { appState.focusFilter.formats.contains(fmt) },
                        set: { isOn in
                            if isOn {
                                appState.focusFilter.formats.insert(fmt)
                            } else {
                                appState.focusFilter.formats.remove(fmt)
                            }
                        }
                    )
                )
            }
        } label: {
            Text(appState.focusFilter.formats.isEmpty ? "Format" : "Format (\(appState.focusFilter.formats.count))")
        }
        .menuStyle(.button)
        .controlSize(.small)
    }

    private var hiResToggle: some View {
        Toggle("Hi-Res", isOn: $appState.focusFilter.onlyHiRes)
            .toggleStyle(.button)
            .controlSize(.small)
    }

    private var losslessToggle: some View {
        Toggle("Lossless", isOn: $appState.focusFilter.onlyLossless)
            .toggleStyle(.button)
            .controlSize(.small)
    }

    private var dr10Toggle: some View {
        Toggle("DR10+", isOn: Binding(
            get: { appState.focusFilter.minDR >= 10 },
            set: { appState.focusFilter.minDR = $0 ? 10 : 0 }
        ))
        .toggleStyle(.button)
        .controlSize(.small)
    }

    private var decadeMenu: some View {
        Menu {
            Button("Any Decade") {
                appState.focusFilter.decades.removeAll()
            }
            Divider()
            if availableDecades.isEmpty {
                Text("No decades indexed")
            } else {
                ForEach(availableDecades, id: \.self) { decade in
                    Toggle(
                        "\(decade)s",
                        isOn: Binding(
                            get: { appState.focusFilter.decades.contains(decade) },
                            set: { isOn in
                                if isOn {
                                    appState.focusFilter.decades.insert(decade)
                                } else {
                                    appState.focusFilter.decades.remove(decade)
                                }
                            }
                        )
                    )
                }
            }
        } label: {
            Text(
                appState.focusFilter.decades.isEmpty
                    ? "Decade"
                    : appState.focusFilter.decades.sorted().map { "\($0)s" }.joined(separator: ", ")
            )
        }
        .menuStyle(.button)
        .controlSize(.small)
    }

    private var genreMenu: some View {
        let activeCount = appState.focusFilter.genres.count + appState.focusFilter.excludedGenres.count
        return Menu {
            Button("Any Genre") {
                appState.focusFilter.genres.removeAll()
                appState.focusFilter.excludedGenres.removeAll()
            }
            Divider()
            if availableGenres.isEmpty {
                Text("No genres indexed")
            } else {
                ForEach(availableGenres, id: \.self) { genre in
                    Toggle(
                        genre,
                        isOn: Binding(
                            get: { appState.focusFilter.genres.contains(genre) },
                            set: { isOn in
                                if isOn {
                                    appState.focusFilter.genres.insert(genre)
                                    appState.focusFilter.excludedGenres.remove(genre)
                                } else {
                                    appState.focusFilter.genres.remove(genre)
                                }
                            }
                        )
                    )
                }
                Divider()
                Menu("Exclude Genre") {
                    ForEach(availableGenres, id: \.self) { genre in
                        Toggle(
                            genre,
                            isOn: Binding(
                                get: { appState.focusFilter.excludedGenres.contains(genre) },
                                set: { isOn in
                                    if isOn {
                                        appState.focusFilter.excludedGenres.insert(genre)
                                        appState.focusFilter.genres.remove(genre)
                                    } else {
                                        appState.focusFilter.excludedGenres.remove(genre)
                                    }
                                }
                            )
                        )
                    }
                }
            }
        } label: {
            Text(activeCount == 0 ? "Genre" : "Genre (\(activeCount))")
        }
        .menuStyle(.button)
        .controlSize(.small)
    }

    private var ratingMenu: some View {
        Menu {
            Picker("Rating", selection: $appState.focusFilter.minRatingStars) {
                Text("Any Rating").tag(0)
                ForEach(1...5, id: \.self) { stars in
                    Text("≥ \(stars)★").tag(stars)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(appState.focusFilter.minRatingStars > 0 ? "≥ \(appState.focusFilter.minRatingStars)★" : "Rating")
        }
        .menuStyle(.button)
        .controlSize(.small)
    }

    private var unplayedToggle: some View {
        Toggle("Unplayed", isOn: $appState.focusFilter.onlyUnplayed)
            .toggleStyle(.button)
            .controlSize(.small)
    }

    private var missingArtToggle: some View {
        Toggle("Missing Art", isOn: $appState.focusFilter.missingArtworkOnly)
            .toggleStyle(.button)
            .controlSize(.small)
    }

    private var hideSuspectToggle: some View {
        Toggle("Hide Suspect Files", isOn: $appState.focusFilter.hideSuspectFiles)
            .toggleStyle(.button)
            .controlSize(.small)
            .help("Hide tracks flagged as upsampled, fake hi-res, or lossy origin")
    }

    // MARK: - Save Smart Playlist Popover

    private var saveSmartPlaylistPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save as Smart Playlist")
                .font(.headline)
                .foregroundStyle(palette.ink)
            if hasQuery {
                Text(appState.searchQuery)
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(2)
            }
            if appState.focusFilter.isActive {
                Text(
                    hasQuery
                        ? "Plus active Focus filters."
                        : "Combines active Focus filters into a live Smart Playlist."
                )
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
            }
            TextField("Smart Playlist Name", text: $smartPlaylistName)
                .textFieldStyle(.roundedBorder)
                .focused($isSmartPlaylistFieldFocused)
                .onSubmit { commitSaveSmartPlaylist() }
            HStack {
                Spacer()
                Button("Cancel") { showSaveSmartPopover = false }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { commitSaveSmartPlaylist() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(smartPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 290)
        .background(palette.background)
        .onAppear {
            isSmartPlaylistFieldFocused = true
        }
    }

    // MARK: - Actions

    private func clearAllFilters() {
        if hasQuery { appState.searchQuery = "" }
        if appState.focusFilter.isActive { appState.clearFocusFilter() }
        if hasActiveColumnFilters { appState.clearColumnBrowserSelections() }
        if !appState.metadataPivotFilters.isEmpty { appState.clearAllMetadataPivotFilters() }
    }

    private func suggestedSmartPlaylistName() -> String {
        if hasQuery {
            let cleaned = appState.searchQuery
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\"", with: "")
            return cleaned.count <= 32 ? cleaned : String(cleaned.prefix(32)) + "…"
        }
        var parts: [String] = []
        if appState.focusFilter.onlyHiRes { parts.append("Hi-Res") }
        else if appState.focusFilter.onlyLossless { parts.append("Lossless") }
        if appState.focusFilter.minDR > 0 { parts.append("DR\(appState.focusFilter.minDR)+") }
        if !appState.focusFilter.genres.isEmpty { parts.append(appState.focusFilter.genres.sorted().prefix(2).joined(separator: ", ")) }
        if !appState.focusFilter.decades.isEmpty { parts.append(appState.focusFilter.decades.sorted().map { "\($0)s" }.joined(separator: ", ")) }
        if appState.focusFilter.onlyUnplayed { parts.append("Unplayed") }
        if appState.focusFilter.hideSuspectFiles { parts.append("Hiding suspect") }
        return parts.isEmpty ? "Focused Mix" : parts.joined(separator: " ")
    }

    private func commitSaveSmartPlaylist() {
        let name = smartPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        showSaveSmartPopover = false
        Task {
            if appState.focusFilter.isActive {
                await appState.saveFocusAsSmartPlaylist(name: name)
            } else {
                await appState.saveSearchAsSmartPlaylist(name: name)
            }
        }
    }
}
