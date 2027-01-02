import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepIntegrations
import SonoKeepMetadata

/// Wave 7A Native Internet Radio & Curated Lossless Stream Tuner embedded inside the Radio workspace.
/// Zero network requests are ever made until the user explicitly clicks Play on a station.
public struct InternetRadioTunerView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    @State private var stations: [InternetRadioStation] = InternetRadioStation.curatedDefaults
    @State private var bookmarks: [RadioDiscoveryBookmark] = []
    @State private var filterMode: StationFilter = .all
    @State private var searchQuery: String = ""
    @State private var showAddSheet: Bool = false
    @State private var editingStationID: UUID? = nil
    @State private var newName: String = ""
    @State private var newURL: String = ""
    @State private var newGenre: String = "Eclectic"
    @State private var newLossless: Bool = false

    private var player: InternetRadioPlayer {
        appState.internetRadioPlayer
    }

    private enum StationFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case lossless = "Lossless FLAC"
        case favorites = "Favorites"
        var id: String { rawValue }
    }

    public init() {}

    private var filteredStations: [InternetRadioStation] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return stations.filter { s in
            switch filterMode {
            case .all: break
            case .lossless: if !s.isLossless { return false }
            case .favorites: if !s.isFavorite { return false }
            }
            guard !q.isEmpty else { return true }
            return s.name.lowercased().contains(q)
                || s.genre.lowercased().contains(q)
                || s.codecBadge.lowercased().contains(q)
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            liveNowPlayingBanner

            HStack(spacing: 10) {
                Picker("Filter", selection: $filterMode) {
                    ForEach(StationFilter.allCases.filter { $0 != .lossless || filterMode == .lossless || stations.contains(where: \.isLossless) }) { f in
                        Text(LocalizedStringKey(f.rawValue)).tag(f)
                    }
                }
                .segmentsOrMenu()
                .controlSize(.small)

                TextField("Filter stations…", text: $searchQuery)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(maxWidth: 220)

                Spacer()

                Button("Import .pls / .m3u…") {
                    importStationPlaylist()
                }
                .controlSize(.small)

                Button("Add Station…") {
                    editingStationID = nil
                    newName = ""
                    newURL = ""
                    newGenre = "Eclectic"
                    newLossless = false
                    showAddSheet = true
                }
                .controlSize(.small)
            }

            if let errorText = player.lastError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(palette.criticalTextColor)
                        .accessibilityHidden(true)
                    Text("Stream error: \(errorText)")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.criticalTextColor)
                    Spacer()
                    Button("Dismiss") {
                        player.clearError()
                    }
                    .controlSize(.mini)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.criticalTextColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            // One frame later: by then the stored stations are read, so the list is built once and not twice.
            LaterSection(turn: 1, fills: true) {
                stationsAndDiscoveries
            }
        }
        .padding(18)
        .background(palette.background)
        .onAppear {
            loadPersistedState()
        }
        .onReceive(NotificationCenter.default.publisher(for: Self.listsChanged)) { _ in
            stations = Self.stationsToShow(insteadOf: stations)
            bookmarks = Self.storedBookmarks(in: .standard)
        }
        .sheet(isPresented: $showAddSheet) {
            addStationSheet
        }
    }

    var stationsAndDiscoveries: some View {
        HStack(alignment: .top, spacing: 16) {
            List {
                ForEach(filteredStations) { station in
                    let isActive = player.activeStation?.id == station.id && (player.isPlaying || player.isBuffering)
                    HStack(spacing: 10) {
                        Button {
                            if isActive {
                                appState.stopInternetRadio()
                            } else {
                                appState.playInternetRadioStation(station)
                            }
                        } label: {
                            if isActive && player.isBuffering {
                                ProgressView()
                                    .controlSize(.small)
                                    .frame(width: 20, height: 20)
                            } else {
                                Image(systemName: isActive ? "stop.circle.fill" : "play.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(isActive ? palette.accent : palette.ink)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isActive ? "Stop \(station.name)" : "Play \(station.name)")

                        VStack(alignment: .leading, spacing: 2) {
                            Text(station.name)
                                .font(SKTokens.bodyFont(textSize, weight: isActive ? .semibold : .medium))
                                .foregroundStyle(isActive ? palette.accent : palette.ink)
                            Text(station.genre)
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                        }

                        Spacer()

                        if let quality = station.qualityLabel {
                            Text(quality)
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(station.isLossless ? palette.accent : palette.secondaryInk)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(palette.surface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }

                        Button {
                            toggleFavorite(station.id)
                        } label: {
                            Image(systemName: station.isFavorite ? "star.fill" : "star")
                                .foregroundStyle(station.isFavorite ? Color.yellow : palette.tertiaryInk)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(station.isFavorite ? "Remove \(station.name) from Favorites" : "Add \(station.name) to Favorites")
                    }
                    .padding(.vertical, 3)
                    .contextMenu {
                        Button(isActive ? "Stop Stream" : "Play Stream") {
                            if isActive {
                                appState.stopInternetRadio()
                            } else {
                                appState.playInternetRadioStation(station)
                            }
                        }
                        Button(station.isFavorite ? "Remove Favorite" : "Add to Favorites") {
                            toggleFavorite(station.id)
                        }
                        Divider()
                        Button("Edit Station…") {
                            editingStationID = station.id
                            newName = station.name
                            newURL = station.streamURL
                            newGenre = station.genre
                            newLossless = station.isLossless
                            showAddSheet = true
                        }
                        Button("Delete Station", role: .destructive) {
                            if player.activeStation?.id == station.id {
                                appState.stopInternetRadio()
                            }
                            delete(station)
                        }
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .background(palette.surface)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            discoveriesSidebar
                .frame(width: 240)
        }
    }

    // Not private, so that ZZZPagePartsTests can measure them one by one.
    var liveNowPlayingBanner: some View {
        let isStreamActive = player.activeStation != nil && (player.isPlaying || player.isBuffering)
        return HStack(spacing: 12) {
            if player.isBuffering {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 24, height: 24)
            } else {
                Image(systemName: isStreamActive ? "dot.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right")
                    .font(.title2)
                    .foregroundStyle(isStreamActive ? palette.accent : palette.tertiaryInk)
            }

            VStack(alignment: .leading, spacing: 2) {
                if let active = player.activeStation, isStreamActive {
                    HStack(spacing: 6) {
                        Text(player.liveTitle.isEmpty ? active.name : player.liveTitle)
                            .font(.headline)
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        Text(player.isBuffering ? "CONNECTING" : "LIVE")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(player.isBuffering ? palette.secondaryInk : palette.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(palette.background, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    Text("\(player.liveArtist.isEmpty ? active.name : "\(player.liveArtist) · \(active.name)") · System Audio Output (bypasses local EQ/HAL)")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                } else {
                    Text("Live Internet Radio Tuner (Zero Background Network)")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("Select a station below to stream via macOS system audio (keeps playing while you browse; local EQ & HAL apply to local files).")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
            }

            Spacer()

            if isStreamActive, let active = player.activeStation {
                HStack(spacing: 8) {
                    Slider(
                        value: Binding(
                            get: { player.volume },
                            set: { player.volume = $0 }
                        ),
                        in: 0...1
                    )
                    .frame(width: 88)
                    .controlSize(.small)
                    .accessibilityLabel("Internet radio stream volume")

                    Button("Bookmark Song") {
                        let bm = RadioDiscoveryBookmark(
                            artist: player.liveArtist,
                            title: player.liveTitle.isEmpty ? active.name : player.liveTitle,
                            stationName: active.name
                        )
                        changeBookmarks { $0.insert(bm, at: 0) }
                        appState.showToast(String(localized: "Bookmarked Radio Track"), detail: bm.title)
                    }
                    .controlSize(.small)

                    Button("Stop") {
                        appState.stopInternetRadio()
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .background(palette.surface.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    var discoveriesSidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("HEARD ON RADIO")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
                if !bookmarks.isEmpty {
                    Button("Clear") {
                        changeBookmarks { $0.removeAll() }
                    }
                    .buttonStyle(.textLink)
                    .font(.caption2)
                }
            }

            if bookmarks.isEmpty {
                Text("Bookmark songs you discover on live streams to remember them for your local collection.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
                    .padding(.top, 4)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(bookmarks) { bm in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(bm.title)
                                    .font(SKTokens.captionFont(textSize, weight: .semibold))
                                    .foregroundStyle(palette.ink)
                                    .lineLimit(1)
                                if !bm.artist.isEmpty {
                                    Text(bm.artist)
                                        .font(.caption2)
                                        .foregroundStyle(palette.secondaryInk)
                                        .lineLimit(1)
                                }
                                Text(bm.stationName)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(palette.tertiaryInk)
                                    .lineLimit(1)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                }
            }
            Spacer()
        }
        .padding(10)
        .background(palette.surface.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    private var addStationSheet: some View {
        let isEditing = editingStationID != nil
        let enteredURL = newURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let isBlockedURL = InternetRadioParser.isBlockedStreamURL(enteredURL)
        return VStack(alignment: .leading, spacing: 12) {
            Text(isEditing ? "Edit Internet Radio Station" : "Add Internet Radio Station")
                .font(.headline)
            TextField("Station Name", text: $newName)
            TextField("Stream URL (https://…)", text: $newURL)
            if isBlockedURL {
                Text(InternetRadioParser.blockedStreamMessage)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.criticalTextColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField("Genre", text: $newGenre)
            AccentToggle("Lossless FLAC Stream", isOn: $newLossless)
            HStack {
                Spacer()
                Button("Cancel") {
                    editingStationID = nil
                    showAddSheet = false
                }
                .keyboardShortcut(.cancelAction)
                Button(isEditing ? "Save" : "Add") {
                    let trimmedURL = newURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard InternetRadioParser.isValidStreamURL(trimmedURL) else { return }
                    let resolvedName = newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? trimmedURL : newName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let editID = editingStationID, stations.contains(where: { $0.id == editID }) {
                        changeStations { list in
                            guard let idx = list.firstIndex(where: { $0.id == editID }) else { return }
                            list[idx].name = resolvedName
                            list[idx].streamURL = trimmedURL
                            list[idx].genre = newGenre
                            list[idx].isLossless = newLossless
                            list[idx].codecBadge = newLossless ? "FLAC" : (list[idx].isBuiltIn ? list[idx].codecBadge : "STREAM")
                        }
                    } else {
                        let s = InternetRadioStation(
                            name: resolvedName,
                            streamURL: trimmedURL,
                            genre: newGenre,
                            codecBadge: newLossless ? "FLAC" : "STREAM",
                            bitrateKbps: newLossless ? 900 : 128,
                            isLossless: newLossless
                        )
                        changeStations { $0.append(s) }
                    }
                    editingStationID = nil
                    newName = ""; newURL = ""; newLossless = false
                    showAddSheet = false
                }
                .keyboardShortcut(.defaultAction)
                .prominentButton()
                .disabled(!InternetRadioParser.isValidStreamURL(enteredURL) || isBlockedURL)
            }
        }
        .padding(18)
        .frame(width: 420)
    }

    private func toggleFavorite(_ id: UUID) {
        // What the click means is what the star shows, also when another window has just changed it.
        guard let isFavorite = stations.first(where: { $0.id == id })?.isFavorite else { return }
        changeStations { list in
            if let idx = list.firstIndex(where: { $0.id == id }) { list[idx].isFavorite = !isFavorite }
        }
    }

    /// `.pls` and `.m3u8` files have types of their own, which are no plain text and would be grey in the panel.
    static let stationListTypes: [UTType] = [.plainText, .m3uPlaylist]
        + ["pls", "m3u", "m3u8"].compactMap { UTType(filenameExtension: $0) }

    private func importStationPlaylist() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import Radio Station Playlist (.pls / .m3u)")
        panel.allowedContentTypes = Self.stationListTypes
        guard panel.runModal() == .OK, let url = panel.url,
              let text = try? TextEncodingDetector.text(of: url) else { return }
        let parsed = InternetRadioParser.parseStationPlaylist(text)
        let imported = parsed.filter { !InternetRadioParser.isBlockedStreamURL($0.streamURL) }
        let blockedCount = parsed.count - imported.count
        guard !imported.isEmpty else {
            let detail = blockedCount > 0
                ? InternetRadioParser.blockedStreamMessage
                : String(localized: "\(url.lastPathComponent) has no station addresses.")
            appState.showToast(String(localized: "No Stations Added"), detail: detail, isError: true)
            return
        }
        changeStations { $0.append(contentsOf: imported) }
        appState.showToast(String(localized: "Imported Radio Stations"), detail: String(localized: "Added \(countText(imported.count, "stream"))")
            + (blockedCount > 0 ? String(localized: ". Skipped \(blockedCount) that use http://, which macOS blocks.") : ""))
    }

    private static let stationsKey = "audio.sonokeep.internetRadioStations.v1"
    private static let bookmarksKey = "audio.sonokeep.internetRadioBookmarks.v1"

    /// Sent after every change, so that the page in another window shows the same lists.
    private static let listsChanged = Notification.Name("audio.sonokeep.radioListsChanged")

    /// Nil while nothing is stored. An empty list means that all stations were deleted.
    private static func storedStations(in defaults: UserDefaults) -> [InternetRadioStation]? {
        guard let data = defaults.data(forKey: stationsKey),
              let decoded = try? JSONDecoder().decode([InternetRadioStation].self, from: data) else { return nil }
        return InternetRadioStation.replacingUnplayableBuiltIns(in: decoded)
    }

    private static func storedBookmarks(in defaults: UserDefaults) -> [RadioDiscoveryBookmark] {
        guard let data = defaults.data(forKey: bookmarksKey) else { return [] }
        return (try? JSONDecoder().decode([RadioDiscoveryBookmark].self, from: data)) ?? []
    }

    /// Changes the stored list and not the one a page shows, which another window may have added to since. `shown` counts
    /// while nothing is stored yet.
    @discardableResult
    static func changeStations(
        shown: [InternetRadioStation], in defaults: UserDefaults = .standard, _ change: (inout [InternetRadioStation]) -> Void
    ) -> [InternetRadioStation] {
        var list = storedStations(in: defaults) ?? shown
        change(&list)
        if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: stationsKey) }
        NotificationCenter.default.post(name: listsChanged, object: nil)
        return list
    }

    /// Works on what is stored, because the page may be closed or changed by the time of an undo.
    static func putBack(_ station: InternetRadioStation, at place: Int, in defaults: UserDefaults = .standard) -> [InternetRadioStation] {
        // Nothing stored means the built-in stations; an empty list means that all were deleted.
        changeStations(shown: defaults.data(forKey: stationsKey) == nil ? InternetRadioStation.curatedDefaults : [], in: defaults) { list in
            if !list.contains(where: { $0.id == station.id }) { list.insert(station, at: min(place, list.count)) }
        }
    }

    /// Nothing is stored as long as nobody starred, added or deleted a station. The built-in ones stay on the page then.
    static func stationsToShow(insteadOf shown: [InternetRadioStation], in defaults: UserDefaults = .standard) -> [InternetRadioStation] {
        storedStations(in: defaults) ?? shown
    }

    private func loadPersistedState() {
        stations = Self.stationsToShow(insteadOf: stations)
        bookmarks = Self.storedBookmarks(in: .standard)
    }

    private func delete(_ station: InternetRadioStation) {
        guard let place = stations.firstIndex(where: { $0.id == station.id }) else { return }
        changeStations { $0.removeAll { $0.id == station.id } }
        appState.registerCustomisationUndo(actionName: String(localized: "Delete Station")) { _ in
            _ = Self.putBack(station, at: place)
        }
    }

    private func changeStations(_ change: (inout [InternetRadioStation]) -> Void) {
        stations = Self.changeStations(shown: stations, change)
    }

    private func changeBookmarks(_ change: (inout [RadioDiscoveryBookmark]) -> Void) {
        var list = Self.storedBookmarks(in: .standard)
        change(&list)
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: Self.bookmarksKey) }
        bookmarks = list
        NotificationCenter.default.post(name: Self.listsChanged, object: nil)
    }
}
