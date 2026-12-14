import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepIntegrations

/// Wave 7A Native Internet Radio & Curated Lossless Stream Tuner embedded inside the Radio workspace.
/// Zero network requests are ever made until the user explicitly clicks Play on a station.
public struct InternetRadioTunerView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    @StateObject private var player = InternetRadioPlayer()
    @State private var stations: [InternetRadioStation] = InternetRadioStation.curatedDefaults
    @State private var bookmarks: [RadioDiscoveryBookmark] = []
    @State private var filterMode: StationFilter = .all
    @State private var searchQuery: String = ""
    @State private var showAddSheet: Bool = false
    @State private var newName: String = ""
    @State private var newURL: String = ""
    @State private var newGenre: String = "Eclectic"
    @State private var newLossless: Bool = false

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
                    ForEach(StationFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 260)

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
                    showAddSheet = true
                }
                .controlSize(.small)
            }

            HStack(alignment: .top, spacing: 16) {
                List {
                    ForEach(filteredStations) { station in
                        let isActive = player.activeStation?.id == station.id && player.isPlaying
                        HStack(spacing: 10) {
                            Button {
                                if isActive {
                                    player.stop()
                                } else {
                                    // Pause local file playback cleanly so streams don't overlap
                                    if appState.playbackStatus == .playing {
                                        appState.togglePlayPause()
                                    }
                                    player.play(station: station)
                                }
                            } label: {
                                Image(systemName: isActive ? "stop.circle.fill" : "play.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(isActive ? palette.accent : palette.ink)
                            }
                            .buttonStyle(.plain)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(station.name)
                                    .font(SKTokens.bodyFont(textSize, weight: isActive ? .semibold : .medium))
                                    .foregroundStyle(isActive ? palette.accent : palette.ink)
                                Text(station.genre)
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                            }

                            Spacer()

                            Text(station.isLossless ? "FLAC LOSSLESS" : "\(station.codecBadge) \(station.bitrateKbps)k")
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(station.isLossless ? palette.accent : palette.secondaryInk)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(palette.surface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))

                            Button {
                                toggleFavorite(station.id)
                            } label: {
                                Image(systemName: station.isFavorite ? "star.fill" : "star")
                                    .foregroundStyle(station.isFavorite ? Color.yellow : palette.tertiaryInk)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 3)
                    }
                }
                .listStyle(.inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                discoveriesSidebar
                    .frame(width: 240)
            }
        }
        .padding(18)
        .background(palette.background)
        .onAppear {
            loadPersistedState()
        }
        .onDisappear {
            player.stop()
        }
        .sheet(isPresented: $showAddSheet) {
            addStationSheet
        }
    }

    private var liveNowPlayingBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: player.isPlaying ? "dot.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right")
                .font(.title2)
                .foregroundStyle(player.isPlaying ? palette.accent : palette.tertiaryInk)

            VStack(alignment: .leading, spacing: 2) {
                if let active = player.activeStation, player.isPlaying {
                    Text(player.liveTitle.isEmpty ? active.name : player.liveTitle)
                        .font(.headline)
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Text(player.liveArtist.isEmpty ? active.name : "\(player.liveArtist) · \(active.name)")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                } else {
                    Text("Live Internet Radio Tuner (Zero Background Network)")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("Select any lossless FLAC or independent stream below to begin listening.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
            }

            Spacer()

            if player.isPlaying, let active = player.activeStation {
                HStack(spacing: 8) {
                    Slider(value: $player.volume, in: 0...1)
                        .frame(width: 88)
                        .controlSize(.small)

                    Button("Bookmark Song") {
                        let bm = RadioDiscoveryBookmark(
                            artist: player.liveArtist,
                            title: player.liveTitle.isEmpty ? active.name : player.liveTitle,
                            stationName: active.name
                        )
                        bookmarks.insert(bm, at: 0)
                        persistBookmarks()
                        appState.showToast("Bookmarked Radio Track", detail: bm.title)
                    }
                    .controlSize(.small)

                    Button("Stop") {
                        player.stop()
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

    private var discoveriesSidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("HEARD ON RADIO")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
                if !bookmarks.isEmpty {
                    Button("Clear") {
                        bookmarks.removeAll()
                        persistBookmarks()
                    }
                    .buttonStyle(.link)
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
                    VStack(alignment: .leading, spacing: 6) {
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
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Internet Radio Station")
                .font(.headline)
            TextField("Station Name", text: $newName)
            TextField("Stream URL (https://…)", text: $newURL)
            TextField("Genre", text: $newGenre)
            Toggle("Lossless FLAC Stream", isOn: $newLossless)
            HStack {
                Spacer()
                Button("Cancel") { showAddSheet = false }
                Button("Add") {
                    let trimmedURL = newURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard InternetRadioParser.isValidStreamURL(trimmedURL) else { return }
                    let s = InternetRadioStation(
                        name: newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? trimmedURL : newName,
                        streamURL: trimmedURL,
                        genre: newGenre,
                        codecBadge: newLossless ? "FLAC" : "STREAM",
                        bitrateKbps: newLossless ? 900 : 128,
                        isLossless: newLossless
                    )
                    stations.append(s)
                    persistStations()
                    newName = ""; newURL = ""; newLossless = false
                    showAddSheet = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(!InternetRadioParser.isValidStreamURL(newURL.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        }
        .padding(18)
        .frame(width: 420)
    }

    private func toggleFavorite(_ id: UUID) {
        guard let idx = stations.firstIndex(where: { $0.id == id }) else { return }
        stations[idx].isFavorite.toggle()
        persistStations()
    }

    private func importStationPlaylist() {
        let panel = NSOpenPanel()
        panel.title = "Import Radio Station Playlist (.pls / .m3u)"
        panel.allowedContentTypes = [.plainText, .m3uPlaylist]
        guard panel.runModal() == .OK, let url = panel.url,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let imported = InternetRadioParser.parseStationPlaylist(text)
        guard !imported.isEmpty else {
            appState.showToast("No Stations Found", detail: "Could not parse valid HTTP/HTTPS streams from \(url.lastPathComponent).", isError: true)
            return
        }
        stations.append(contentsOf: imported)
        persistStations()
        appState.showToast("Imported Radio Stations", detail: "Added \(imported.count) stream\(imported.count == 1 ? "" : "s")")
    }

    private static let stationsKey = "audio.sonokeep.internetRadioStations.v1"
    private static let bookmarksKey = "audio.sonokeep.internetRadioBookmarks.v1"

    private func loadPersistedState() {
        if let data = UserDefaults.standard.data(forKey: Self.stationsKey),
           let decoded = try? JSONDecoder().decode([InternetRadioStation].self, from: data),
           !decoded.isEmpty {
            stations = decoded
        }
        if let data = UserDefaults.standard.data(forKey: Self.bookmarksKey),
           let decoded = try? JSONDecoder().decode([RadioDiscoveryBookmark].self, from: data) {
            bookmarks = decoded
        }
    }

    private func persistStations() {
        if let data = try? JSONEncoder().encode(stations) {
            UserDefaults.standard.set(data, forKey: Self.stationsKey)
        }
    }

    private func persistBookmarks() {
        if let data = try? JSONEncoder().encode(bookmarks) {
            UserDefaults.standard.set(data, forKey: Self.bookmarksKey)
        }
    }
}
