import CoreTransferable
import SonoKeepCore
import SonoKeepIntegrations
import SwiftUI
import UIKit
import UniformTypeIdentifiers

public struct MobileInternetRadioView: View {
    @Environment(\.mobileRadioStore) private var radioStore
    @Environment(\.mobilePlaybackController) private var playback

    public init() {}

    public var body: some View {
        Group {
            if let radioStore {
                RadioBrowser(radio: radioStore, playback: playback)
            } else {
                ContentUnavailableView("Radio Unavailable", systemImage: "antenna.radiowaves.left.and.right")
            }
        }
        .navigationTitle("Internet Radio")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct RadioBrowser: View {
    enum Filter: String, CaseIterable {
        case all = "All"
        case lossless = "Lossless FLAC"
        case favorites = "Favorites"
    }

    @ObservedObject var radio: MobileRadioStore
    let playback: MobilePlaybackController?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var filter: Filter = .all
    @State private var adding = false
    @State private var settingSleepTimer = false
    @State private var heardExpanded = false

    private var stations: [InternetRadioStation] {
        switch filter {
        case .all: return radio.stations
        case .lossless: return radio.losslessStations
        case .favorites: return radio.favoriteStations
        }
    }

    var body: some View {
        MobileList {
            if let station = radio.activeStation {
                Section("Now Playing") { liveStation(station) }
            }
            if let message = radio.lastError {
                Section {
                    Text(message)
                    Button("Dismiss") { radio.clearError() }
                }
            }
            if !radio.discoveryBookmarks.isEmpty {
                heardSection
            }
            Section {
                MobileFilterChips(options: Filter.allCases.filter { $0 != .lossless || filter == .lossless || !radio.losslessStations.isEmpty }, selection: $filter)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                let visible = stations
                if visible.isEmpty {
                    Text(filter == .favorites ? "Tap the heart beside a station to save it here." : "No matching stations.")
                        .foregroundStyle(.secondary)
                }
                ForEach(visible) { station in
                    stationRow(station)
                        .swipeActions(allowsFullSwipe: false) {
                            if !station.isBuiltIn {
                                Button("Delete", role: .destructive) { radio.deleteStation(station.id) }
                            }
                        }
                        .modifier(DeleteMenu(delete: station.isBuiltIn ? nil : { radio.deleteStation(station.id) }))
                }
            } footer: {
                Text("Streaming starts when you play a station. Lossless streams can use more mobile data.")
            }
        }
        .mobileGroupedListSurface()
        .mobileReadableFormMargins()
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if playback != nil, radio.isPlaying || radio.isBuffering {
                    Button { settingSleepTimer = true } label: { Label("Sleep Timer", systemImage: "moon.zzz") }
                }
                Button { adding = true } label: { Label("Add Station", systemImage: "plus") }
            }
        }
        .sheet(isPresented: $settingSleepTimer) {
            if let playback {
                SleepTimerSheet(controller: playback)
                    .mobileSheetTheme()
            }
        }
        .sheet(isPresented: $adding) {
            AddRadioStationSheet(radio: radio) { filter = .all }
                .mobileSheetTheme()
        }
    }

    private func liveStation(_ station: InternetRadioStation) -> some View {
        let hasTitle = radio.player.announcedSong != nil
        let metadata = [radio.liveArtist, radio.liveTitle].filter { !$0.isEmpty }.joined(separator: " — ")
        let saved = radio.isAnnouncedSongSaved
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading))
            : AnyLayout(HStackLayout(spacing: 12))
        return VStack(alignment: .leading, spacing: 8) {
            Label(station.name, systemImage: "waveform").font(.headline)
            if radio.isBuffering {
                ProgressView("Buffering")
            } else if hasTitle {
                Text(metadata).font(.subheadline)
            }
            layout {
                // The system can silence a station, for example when headphones are unplugged.
                if radio.isPlaying || radio.isBuffering {
                    Button { radio.stop() } label: {
                        Label("Stop", systemImage: "stop.fill").mobileButtonLabel().frame(minHeight: 44)
                    }
                } else {
                    Button { radio.play(station: station, pausingLocalPlayback: playback) } label: {
                        Label("Play", systemImage: "play.fill").mobileButtonLabel().frame(minHeight: 44)
                    }
                }
                Button {
                    if radio.bookmarkCurrentTrack() != nil {
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    }
                } label: {
                    Label(saved ? "Saved to Heard List" : "Save to Heard List",
                          systemImage: saved ? "bookmark.fill" : "bookmark")
                        .mobileButtonLabel()
                        .frame(minHeight: 44)
                }
                .disabled(saved || !hasTitle)
            }
            .font(.subheadline.weight(.medium))
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 6)
    }

    private func stationRow(_ station: InternetRadioStation) -> some View {
        let active = radio.activeStation?.id == station.id && (radio.isPlaying || radio.isBuffering)
        return HStack(spacing: 10) {
            Button {
                if active {
                    radio.stop()
                } else {
                    radio.play(station: station, pausingLocalPlayback: playback)
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: active ? "stop.circle.fill" : "play.circle")
                        .font(.title2).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(station.name).font(.body.weight(.medium))
                        Text(station.genre).font(.caption).foregroundStyle(.secondary)
                        if let quality = station.qualityLabel {
                            Text(quality)
                                .font(.caption.weight(.medium).monospacedDigit())
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(active ? "Stops this station" : "Starts streaming this station")
            Button {
                radio.toggleFavorite(station.id)
                MobileHaptics.loveToggled(isLoved: !station.isFavorite, reduceMotion: reduceMotion)
            } label: {
                Image(systemName: station.isFavorite ? "heart.fill" : "heart")
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(station.isFavorite ? "Remove \(station.name) from favorites" : "Favorite \(station.name)")
        }
    }

    private func heardText(_ item: RadioDiscoveryBookmark) -> String {
        [item.artist, item.title].filter { !$0.isEmpty }.joined(separator: " — ")
    }

    private var heardSection: some View {
        Section {
            DisclosureGroup(isExpanded: $heardExpanded) {
                ForEach(radio.discoveryBookmarks) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(heardText(item))
                        Text("\(item.stationName) · \(item.heardAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .swipeActions(allowsFullSwipe: false) {
                        Button("Delete", role: .destructive) { radio.deleteBookmark(item.id) }
                    }
                    .modifier(DeleteMenu(copies: heardText(item)) { radio.deleteBookmark(item.id) })
                }
            } label: {
                Label("Heard on Radio (\(radio.discoveryBookmarks.count))", systemImage: "bookmark")
                    .frame(minHeight: 44)
            }
        }
    }
}

/// Delete with a long press or a right click. A mouse cannot swipe a row.
private struct DeleteMenu: ViewModifier {
    var copies: String?
    let delete: (() -> Void)?

    func body(content: Content) -> some View {
        content.contextMenu {
            if let copies {
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = copies }
            }
            if let delete {
                Button("Delete", systemImage: "trash", role: .destructive, action: delete)
            }
        }
    }
}

private struct AddRadioStationSheet: View {
    @ObservedObject var radio: MobileRadioStore
    let onAdded: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var importPlaylist = false
    @State private var name = ""
    @State private var streamURL = ""
    @State private var genre = ""
    @State private var playlist = ""
    @State private var message: String?

    private var hasEdits: Bool {
        [name, streamURL, genre, playlist].contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var containsCleartextHTTP: Bool {
        if importPlaylist {
            return playlist.range(of: "http://", options: [.caseInsensitive]) != nil
        }
        return streamURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http://")
    }

    var body: some View {
        NavigationStack {
            MobileForm {
                Picker("Source", selection: $importPlaylist) {
                    Text("Stream URL").tag(false)
                    Text("Playlist").tag(true)
                }
                .mobileSegments()
                .onChange(of: importPlaylist) { _, _ in message = nil }

                if importPlaylist {
                    Section {
                        TextEditor(text: $playlist)
                            .frame(minHeight: 180)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityLabel("Playlist text")
                    } header: {
                        Text("Paste .pls or .m3u text")
                    } footer: {
                        if containsCleartextHTTP {
                            Label("Unencrypted http:// streams may be blocked by iOS off your local network. Prefer https:// streams when available.", systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(.cautionInk)
                        }
                    }
                } else {
                    Section {
                        TextField("Name", text: $name)
                        TextField("Stream URL", text: $streamURL)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        TextField("Genre", text: $genre)
                    } header: {
                        Text("Station")
                    } footer: {
                        if containsCleartextHTTP {
                            Label("Unencrypted http:// streams may be blocked by iOS off your local network. Prefer https:// streams when available.", systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(.cautionInk)
                        }
                    }
                }
                if let message { Text(message).font(.callout) }
            }
            .mobileGroupedListSurface()
            .navigationTitle("Add Station")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(importPlaylist ? "Import" : "Add") {
                        let success = importPlaylist
                            ? radio.importPlaylistText(playlist) > 0
                            : radio.addCustomStation(name: name, streamURL: streamURL, genre: genre)
                        if success {
                            onAdded()
                            dismiss()
                        } else {
                            message = radio.lastError ?? String(localized: "These stations are already in your list.")
                            radio.clearError()
                        }
                    }
                    .disabled((importPlaylist ? playlist : streamURL).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        // Pulling the form to scroll it closes it easily, and everything typed would be gone.
        .interactiveDismissDisabled(hasEdits)
    }
}

// MARK: - Local listening history

private struct JournalArchive: Transferable {
    let entries: [PlayHistoryEntry]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { (archive: JournalArchive) in
            Data(ListeningJournalService.exportCSV(archive.entries).utf8)
        }
        .suggestedFileName("SonoKeep Listening Journal.csv")
    }
}

public struct MobileListeningJournalView: View {
    @ObservedObject public var store: MobileLibraryStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.mobileThemePalette) private var palette
    @State private var entries: [PlayHistoryEntry] = []
    @State private var days: [ListeningJournalDaySection] = []
    @State private var summary: ListeningJournalSummary?

    public init(store: MobileLibraryStore) {
        self.store = store
    }

    public var body: some View {
        MobileList {
            if let summary {
                if entries.isEmpty {
                    ContentUnavailableView("No Listening History", systemImage: "chart.line.uptrend.xyaxis",
                                           description: Text("Play music from your library to start a journal."))
                } else {
                    Section {
                        stats(summary)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets())
                        ShareLink(item: JournalArchive(entries: entries),
                                  preview: SharePreview("SonoKeep Listening Journal.csv")) {
                            Label("Export Local Archive (CSV)", systemImage: "square.and.arrow.up")
                                .frame(minHeight: 44)
                        }
                    } footer: {
                        Text("Statistics and export include your complete local listening history on this device.")
                    }
                    ForEach(days) { day in
                        Section {
                            ForEach(day.entries) { entry in
                                if let track = store.track(by: entry.trackID) {
                                    Button { store.play(tracks: [track]) } label: {
                                        journalRow(entry, available: true)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityHint("Plays this song")
                                } else {
                                    journalRow(entry, available: false)
                                }
                            }
                        } header: {
                            Text("\(day.displayTitle) · \(duration(day.totalDurationSeconds))")
                        }
                    }
                }
            } else {
                ProgressView("Loading journal")
            }
        }
        .mobileGroupedListSurface()
        .mobileReadableFormMargins()
        .navigationTitle("Listening Journal")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadHistory() }
        .refreshable { await loadHistory() }
    }

    private func loadHistory() async {
        let history = await store.fetchAllPlayHistory()
        guard !Task.isCancelled else { return }
        let computed = await Task.detached(priority: .userInitiated) {
            (ListeningJournalService.groupByDay(history), ListeningJournalService.summarize(history))
        }.value
        guard !Task.isCancelled else { return }
        entries = history
        days = computed.0
        summary = computed.1
    }

    private func stats(_ summary: ListeningJournalSummary) -> some View {
        let columns = dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible())]
            : [GridItem(.adaptive(minimum: 132), spacing: 10)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
            stat("Completed Plays", value: summary.completedPlays.formatted())
            if summary.skippedPlays > 0 {
                stat("journal.skippedCount", value: summary.skippedPlays.formatted())
            }
            stat("Listening Time", value: duration(summary.totalListeningSeconds))
            stat("Current Streak", value: dayCount(summary.currentStreakDays))
            stat("Longest Streak", value: dayCount(summary.longestStreakDays))
            stat("Top Artist", value: summary.topArtist ?? "—")
            stat("Top Album", value: summary.topAlbum ?? "—")
        }
        .padding(.bottom, 10)
    }

    private func stat(_ title: LocalizedStringKey, value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .topLeading)
        .padding(12)
        .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }

    private func journalRow(_ entry: PlayHistoryEntry, available: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(entry.trackTitle.isEmpty ? String(localized: "Untitled") : entry.trackTitle).font(.body.weight(.medium))
                if !entry.completed {
                    Text("Skipped")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
            }
            if !entry.artistDisplay.isEmpty { Text(entry.artistDisplay).font(.subheadline) }
            Text("\(entry.playedAt.formatted(date: .omitted, time: .shortened)) · \(duration(entry.durationPlayedSeconds))")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            if !available { Text("No longer in library").font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func duration(_ seconds: Double) -> String {
        shortTimeText(seconds, in: seconds < 60 ? [.seconds] : seconds < 3600 ? [.minutes, .seconds] : [.hours, .minutes])
    }

    private func dayCount(_ count: Int) -> String {
        countText(count, "day")
    }
}
