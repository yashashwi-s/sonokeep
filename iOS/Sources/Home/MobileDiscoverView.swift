import SonoKeepCore
import SwiftUI

public struct MobileDiscoverView: View {
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.mobilePlaybackController) private var playback
    @Environment(\.openMobileImportHub) private var openImportHub
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize

    private enum Tab { case mood, journey, mixes }
    @State private var tab = Tab.mood
    @State private var energy = 0.35
    @State private var warmth = 0.65
    @State private var startID: UUID?
    @State private var endID: UUID?
    @State private var length = 6
    @State private var artistID: UUID?
    @State private var songID: UUID?
    @State private var mix = Mix.deepCuts
    @State private var picker: SeedPicker?
    @State private var profiles: LocalProfiles?
    @State private var worker = DiscoveryWorker()
    @State private var preview: DiscoveryPreview?
    @State private var playlistName = ""
    @State private var namingPlaylist = false
    @State private var tracksPendingPlaylistSave: [Track] = []
    @State private var status: String?
    @State private var presence = PagePresence()

    public init(store: MobileLibraryStore) {
        self.store = store
    }

    private var currentProfiles: LocalProfiles? {
        profiles?.revision == store.searchIndexVersion ? profiles : nil
    }

    private var seedID: UUID? { mix == .artist ? artistID : songID }

    private var request: DiscoveryRequest? {
        let revision = store.searchIndexVersion
        switch tab {
        case .mood:
            return .mood(revision, energy, warmth)
        case .journey:
            guard currentProfiles != nil, let startID, let endID, startID != endID,
                  store.track(by: startID) != nil, store.track(by: endID) != nil else { return nil }
            return .journey(revision, startID, endID, length)
        case .mixes:
            if mix == .deepCuts { return .deepCuts(revision) }
            guard currentProfiles != nil, let seedID, store.track(by: seedID) != nil else { return nil }
            return .radio(revision, seedID, mix)
        }
    }

    public var body: some View {
        MobileList {
            Section {
                Picker("Discovery", selection: $tab) {
                    Text("Mood Map").tag(Tab.mood)
                    Text("Journey").tag(Tab.journey)
                    Text("Mixes").tag(Tab.mixes)
                }
                .mobileSegments()
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }

            if store.isEmpty {
                ContentUnavailableView {
                    Label("No Music Yet", systemImage: "music.note")
                } description: {
                    Text("Import songs or sync from your Mac to explore your library.")
                } actions: {
                    if let openImportHub {
                        Button("Add Music") { openImportHub() }
                            .buttonStyle(.borderedProminent)
                            .mobileProminentButtonTint()
                            .mobilePointerHover(.highlight)
                    }
                }
            } else {
                Section {
                    MusicEntry(surface: .map, rowIcon: "circle.grid.cross")
                    MusicEntry(surface: .lines, rowIcon: "list.bullet.indent")
                }
                Section {
                    coverage
                    switch tab {
                    case .mood: moodControls
                    case .journey: journeyControls
                    case .mixes: mixControls
                    }
                }
                if let request {
                    if let preview, preview.request == request {
                        results(preview)
                    } else {
                        ProgressView("Finding tracks…")
                    }
                }
            }
        }
        .mobileGroupedListSurface()
        .mobileReadableFormMargins()
        .navigationTitle("Sonic Discover")
        .navigationBarTitleDisplayMode(.inline)
        .iPadNowPlayingToolbarItem()
        .sheet(item: $picker) { selection in
            DiscoverySeedPicker(store: store, selection: selection) { id in
                switch selection {
                case .start: startID = id
                case .end: endID = id
                case .track: songID = id
                case .artist: artistID = id
                }
            }
            .mobileSheetTheme()
        }
        .keepsTrack(in: presence)
        .alert("Save as Playlist", isPresented: $namingPlaylist) {
            TextField("Playlist name", text: $playlistName)
            Button("Save") {
                let name = playlistName
                let trackIDs = tracksPendingPlaylistSave.map(\.id)
                guard !trackIDs.isEmpty else { return }
                Task {
                    do {
                        let saved = try await store.createManualPlaylist(name: name, trackIDs: trackIDs)
                        status = String(localized: "Saved “\(saved.name)”")
                    } catch {
                        let problem = String(localized: "Couldn’t save the playlist. \(error.plainText)")
                        presence.say(problem, title: String(localized: "Save as Playlist")) { status = $0 }
                    }
                }
            }
            .disabled(playlistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .task(id: store.searchIndexVersion) {
            let loaded = await LocalProfiles.load(
                store.tracks, database: store.database, revision: store.searchIndexVersion
            )
            if !Task.isCancelled { profiles = loaded }
        }
        .task(id: status) {
            guard status != nil else { return }
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { status = nil }
        }
        .task(id: request) {
            guard let request, !store.isEmpty, preview?.request != request else { return }
            if case .mood = request {
                try? await Task.sleep(for: .milliseconds(220))
            }
            guard !Task.isCancelled else { return }
            let result = await worker.preview(request, library: store.tracks, vectors: currentProfiles?.vectors ?? [:])
            if !Task.isCancelled { preview = result }
        }
    }

    private var coverage: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let profiles = currentProfiles {
                if profiles.failed {
                    Label("Acoustic profiles unavailable", systemImage: "exclamationmark.triangle")
                } else {
                    Label("\(profiles.vectors.count) of \(store.tracks.count) tracks acoustically analyzed",
                          systemImage: "waveform")
                        .mobileButtonLabel()
                }
                if profiles.vectors.isEmpty {
                    Text("Chosen by the genre, tempo, era and mood in your tags. If your Mac has analyzed your music, sync with it to choose by sound too.")
                        .foregroundStyle(.secondary)
                } else if tab == .journey {
                    Text("Songs next to each other sound alike when both were analyzed. Otherwise SonoKeep goes by their tags, such as genre and tempo.")
                        .foregroundStyle(.secondary)
                }
            } else {
                ProgressView("Checking local acoustic profiles…")
            }
        }
        .font(.footnote)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var moodControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Energy × Warmth").font(.headline)
            Text("Move up for more energy and right for a warmer sound. Matches use tempo, genres, moods and styles.")
                .font(.subheadline).foregroundStyle(.secondary)
            MoodPad(energy: $energy, warmth: $warmth)
                .frame(height: sizeClass == .regular ? 250 : 178)
                .accessibilityHidden(true)
            moodSlider("Energy", value: $energy)
            moodSlider("Warmth", value: $warmth)
        }
        .padding(.vertical, 6)

        LazyVGrid(columns: columns, spacing: 8) {
            preset("Late Night", 0.15, 0.8)
            preset("Focused Calm", 0.28, 0.25)
            preset("Warm Groove", 0.68, 0.8)
            preset("High Energy", 0.9, 0.2)
        }
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible()), count: typeSize.isAccessibilitySize ? 1 : 2)
    }

    private func moodSlider(_ title: LocalizedStringKey, value: Binding<Double>) -> some View {
        VStack(spacing: 0) {
            LabeledContent(title, value: value.wrappedValue.formatted(.percent.precision(.fractionLength(0))))
                .font(.subheadline.monospacedDigit())
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
            // Whole percents without `step`: with one, iOS 26 draws a hundred tick marks under the slider.
            Slider(value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = ($0 * 100).rounded() / 100 }),
                   in: 0...1)
                .frame(minHeight: 44)
                .accessibilityLabel(Text(title))
        }
    }

    private func preset(_ title: LocalizedStringKey, _ e: Double, _ w: Double) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                energy = e
                warmth = w
            }
        } label: {
            Text(title).font(.subheadline).frame(maxWidth: .infinity, minHeight: 44)
                .background(palette.accentSoftFill, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var journeyControls: some View {
        Text("Sonic Journey").font(.headline)
        seedButton(.start, id: startID)
        seedButton(.end, id: endID)
        Stepper("\(length) tracks", value: $length, in: 4...12)
        if startID != nil && startID == endID {
            Text("Choose a different destination.").foregroundStyle(palette.cautionColor)
        }
    }

    @ViewBuilder private var mixControls: some View {
        Picker("Mix", selection: $mix) {
            ForEach(Mix.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        if mix == .deepCuts {
            Text("Find songs played less often than the rest of their album, based on local play counts.")
                .font(.subheadline).foregroundStyle(.secondary)
        } else {
            seedButton(mix == .artist ? .artist : .track, id: seedID)
        }
    }

    private func seedButton(_ selection: SeedPicker, id: UUID?) -> some View {
        Button { picker = selection } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(LocalizedStringKey(selection.rawValue)).font(.subheadline).foregroundStyle(.secondary)
                    if let id, let track = store.track(by: id) {
                        Text(selection == .artist ? track.primaryArtist : track.displayTitle)
                            .font(.headline)
                        if selection != .artist { Text(track.artistDisplay).font(.subheadline) }
                    } else {
                        Text(selection == .artist ? "Choose an artist" : "Choose a song")
                    }
                }
                Spacer()
                Image(systemName: "magnifyingglass").foregroundStyle(palette.accentColor)
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func results(_ result: DiscoveryPreview) -> some View {
        Section {
            if let note = result.note { Text(note).font(.footnote).foregroundStyle(.secondary) }
            if !result.items.isEmpty {
                actions(result)
                if let status { Text(status).font(.callout) }
                let allTracks = result.items.map(\.track)
                ForEach(Array(result.items.enumerated()), id: \.element.id) { index, item in
                    Button {
                        play(allTracks, at: index, from: result)
                    } label: {
                        HStack(spacing: 10) {
                            Text("\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            MobileArtworkImage(artworkHash: item.track.artworkHash, trackFilePath: item.track.artworkFallbackFilePath,
                                               size: 44, cache: store.artworkCache)
                                .frame(width: 44, height: 44)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.track.displayTitle)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(item.track.artistDisplay)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                if !item.reason.isEmpty {
                                    Text(item.reason)
                                        .font(.caption)
                                        .foregroundStyle(palette.secondaryInk)
                                }
                            }
                            Spacer(minLength: 4)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .mobilePointerHover(.highlight)
                    .contextMenu {
                        Button("Play", systemImage: "play.fill") {
                            play(allTracks, at: index, from: result)
                        }
                        Button("Play Next", systemImage: "text.insert") {
                            store.playNext(asTheyAreNow([item.track]))
                            status = String(localized: "Playing next · \(item.track.displayTitle)")
                        }
                        Button("Add to Queue", systemImage: "text.append") {
                            store.addToQueue(asTheyAreNow([item.track]))
                            status = String(localized: "Added \(item.track.displayTitle) to the queue")
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            } else {
                Text(tab == .mixes && mix == .deepCuts
                     ? "Listen to more songs from the same album to uncover deep cuts."
                     : "No matching songs are available on this device.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Preview · \(countText(result.items.count, "track"))")
        }
    }

    /// The list keeps its songs while hearts, plays and places change. The player gets them as they are now: with an old copy
    /// a loved song had an empty heart in Now Playing, and the next tap loved it once more.
    private func play(_ tracks: [Track], at index: Int, from result: DiscoveryPreview) {
        guard let playback else { return store.play(tracks: tracks, startingAt: index) }
        Task { await playback.play(tracks: asTheyAreNow(tracks), startingAt: index, sourceLabel: result.name) }
    }

    private func asTheyAreNow(_ tracks: [Track]) -> [Track] { tracks.map { store.track(by: $0.id) ?? $0 } }

    @ViewBuilder private func queueButtons(_ tracks: [Track]) -> some View {
        Button {
            store.playNext(asTheyAreNow(tracks))
            status = String(localized: "Playing next · \(countText(tracks.count, "track"))")
        } label: {
            Label("Play Next", systemImage: "text.insert").mobileButtonLabel().frame(minHeight: 44)
        }
        Button {
            store.addToQueue(asTheyAreNow(tracks))
            status = String(localized: "Added \(countText(tracks.count, "track")) to the queue")
        } label: {
            Label("Add to Queue", systemImage: "text.append").mobileButtonLabel().frame(minHeight: 44)
        }
    }

    private func actions(_ result: DiscoveryPreview) -> some View {
        let tracks = result.items.map(\.track)
        return VStack(spacing: 6) {
            Button {
                play(tracks, at: 0, from: result)
            } label: {
                Label(tab == .journey ? "Play Journey" : "Play", systemImage: "play.fill")
                    .mobileButtonLabel()
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            .mobileProminentButtonTint()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 32) { queueButtons(tracks) }.fixedSize(horizontal: true, vertical: false)
                VStack(spacing: 6) { queueButtons(tracks) }
            }
            Button {
                playlistName = result.name
                tracksPendingPlaylistSave = tracks
                namingPlaylist = true
            } label: {
                Label("Save as Playlist", systemImage: "music.note.list").mobileButtonLabel().frame(minHeight: 44)
            }
        }
        .font(.subheadline.weight(.medium))
        .buttonStyle(.borderless)
    }
}

private struct MoodPad: View {
    @Binding var energy: Double
    @Binding var warmth: Double
    @Environment(\.mobileThemePalette) private var palette

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - 44)
            let height = max(1, proxy.size.height - 44)
            let point = CGPoint(x: 22 + width * warmth, y: 22 + height * (1 - energy))
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    for i in 0...8 {
                        for j in 0...4 {
                            let dot = CGRect(x: 20 + width * CGFloat(i) / 8, y: 20 + height * CGFloat(j) / 4,
                                             width: 4, height: 4)
                            context.fill(Path(ellipseIn: dot), with: .color(palette.secondaryInk.opacity(0.45)))
                        }
                    }
                    var axes = Path()
                    axes.move(to: CGPoint(x: 0, y: size.height / 2))
                    axes.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                    axes.move(to: CGPoint(x: size.width / 2, y: 0))
                    axes.addLine(to: CGPoint(x: size.width / 2, y: size.height))
                    context.stroke(axes, with: .color(palette.separator), lineWidth: 1)
                }
                .background(palette.accentSoftFill, in: RoundedRectangle(cornerRadius: 14))
                Image(systemName: "plus")
                    .font(.headline.bold())
                    .foregroundStyle(palette.onFill)
                    .frame(width: 44, height: 44)
                    .background(palette.accentButtonFill, in: Circle())
                    .position(point)
            }
            .contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { drag in
                warmth = min(1, max(0, (drag.location.x - 22) / width))
                energy = 1 - min(1, max(0, (drag.location.y - 22) / height))
            })
        }
    }
}

private enum SeedPicker: String, Identifiable {
    case start = "Start song", end = "Destination song", track = "Seed song", artist = "Seed artist"
    var id: String { rawValue }
}

private struct DiscoverySeedPicker: View {
    @ObservedObject var store: MobileLibraryStore
    let selection: SeedPicker
    let select: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    private struct Query: Equatable {
        let text: String
        let revision: Int
    }
    @State private var matches: [UUID]?

    var body: some View {
        NavigationStack {
            MobileList {
                if let matches {
                    if matches.isEmpty { ContentUnavailableView.search(text: query) }
                    ForEach(matches, id: \.self) { id in
                        Button {
                            select(id)
                            dismiss()
                        } label: {
                            if let track = store.track(by: id) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(selection == .artist ? track.primaryArtist : track.displayTitle)
                                    if selection != .artist {
                                        Text([track.artistDisplay, track.album].filter { !$0.isEmpty }.joined(separator: " · "))
                                            .font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    ProgressView("Searching library…")
                }
            }
            .mobileGroupedListSurface()
            .navigationTitle(LocalizedStringKey(selection.rawValue))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .searchable(text: $query, prompt: selection == .artist ? String(localized: "Artist") : String(localized: "Song, artist or album"))
            .task(id: Query(text: query, revision: store.searchIndexVersion)) {
                if !query.isEmpty { try? await Task.sleep(for: .milliseconds(160)) }
                guard !Task.isCancelled else { return }
                let rows = await Self.search(store.tracks, query: query, artists: selection == .artist)
                if !Task.isCancelled { matches = rows }
            }
        }
    }

    // Keep every match reachable, including identical titles on different releases.
    private nonisolated static func search(_ tracks: [Track], query: String, artists: Bool) async -> [UUID] {
        let tokens = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var names = Set<String>()
        var result = [UUID]()
        for track in tracks where !track.isOffline && !track.isCorrupt {
            if Task.isCancelled { return [] }
            let artist = track.primaryArtist
            if artists && (artist.isEmpty || !names.insert(artist.lowercased()).inserted) { continue }
            if !tokens.isEmpty {
                let text = artists ? artist : "\(track.displayTitle) \(track.artistDisplay) \(track.albumArtistDisplay) \(track.album)"
                guard tokens.allSatisfy({ text.localizedStandardContains($0) }) else { continue }
            }
            result.append(track.id)
        }
        return result
    }
}

private struct LocalProfiles: Sendable {
    let revision: Int
    var vectors: [UUID: SonicFeatureVector] = [:]
    var failed = false

    static func load(_ tracks: [Track], database: LibraryDatabase, revision: Int) async -> Self {
        var result = Self(revision: revision)
        do {
            let allRecords = try await database.fetchAllSonicFeatures()
            let trackIDs = Set(tracks.lazy.map(\.id))
            result.vectors.reserveCapacity(min(allRecords.count, trackIDs.count))
            for (trackID, record) in allRecords where trackIDs.contains(trackID) {
                if Task.isCancelled { break }
                if let vector = SonicFeatureVector(bytes: record.vector), vector.isNonZero {
                    result.vectors[trackID] = vector
                }
            }
        } catch {
            return Self(revision: revision, failed: true)
        }
        return result
    }
}

private enum Mix: String, CaseIterable, Sendable {
    case deepCuts = "Deep Cuts", track = "Song Radio", artist = "Artist Radio"

    var title: String {
        switch self {
        case .deepCuts: String(localized: "Deep Cuts")
        case .track: String(localized: "Song Radio")
        case .artist: String(localized: "Artist Radio")
        }
    }
}

private enum DiscoveryRequest: Equatable, Sendable {
    case mood(Int, Double, Double)
    case journey(Int, UUID, UUID, Int)
    case radio(Int, UUID, Mix)
    case deepCuts(Int)
}

private struct DiscoveryPreview: Sendable {
    struct Item: Identifiable, Sendable {
        var id: UUID { track.id }
        let track: Track
        let reason: String
    }

    let request: DiscoveryRequest
    let name: String
    var items: [Item]
    var note: String?
}

// Serial execution keeps successive drags and stepper changes from competing for CPU.
private actor DiscoveryWorker {
    func preview(_ request: DiscoveryRequest, library: [Track],
                 vectors: [UUID: SonicFeatureVector]) -> DiscoveryPreview? {
        guard !Task.isCancelled else { return nil }
        let available = library.filter { !$0.isCorrupt && !$0.isOffline }
        switch request {
        case let .mood(_, energy, warmth):
            // Core's warmth coordinate runs from organic (0) to electronic (1).
            let tracks = SonicJourneyEngine.moodQuadrantTracks(
                in: available, targetEnergy: energy, targetWarmth: 1 - warmth
            )
            return DiscoveryPreview(request: request, name: String(localized: "Mood Map"),
                                    items: tracks.map { .init(track: $0, reason: $0.genreDisplay) })
        case .deepCuts:
            let tracks = SonicJourneyEngine.deepCuts(in: available)
            return DiscoveryPreview(request: request, name: String(localized: "Deep Cuts"),
                                    items: tracks.map { .init(track: $0, reason: $0.album) })
        case let .radio(_, id, mix):
            guard let seed = available.first(where: { $0.id == id }) else {
                return DiscoveryPreview(request: request, name: mix.title, items: [])
            }
            let eligible = available.filter { !$0.isSkippedInAutomation }
            let eligibleIDs = Set(eligible.lazy.map(\.id))
            let radio = SonicRadioService().generateQueue(
                preset: mix == .artist ? .similarArtists : .sonicMix,
                seedTrack: seed, library: eligible,
                vectorsByTrackID: vectors.filter { eligibleIDs.contains($0.key) }
            )
            let title = mix == .artist ? seed.primaryArtist : seed.displayTitle
            let minimum = SonicRadioService.sonicLibraryThreshold.formatted()
            let detail: String
            switch radio.mode {
            case .sonic:
                detail = String(localized: "Matching acoustic profiles on this device.")
            case .metadata(.libraryUnderThreshold, _, _):
                detail = String(localized: "Chosen by genre, era and artist. To choose by sound, SonoKeep needs at least \(minimum) songs in your library.")
            case .metadata:
                detail = String(localized: "Chosen by genre, era and artist. To choose by sound, SonoKeep needs this song and \(minimum) songs in your library to be analyzed.")
            }
            return DiscoveryPreview(request: request, name: String(localized: "\(title) Radio"),
                                    items: radio.items.map { .init(track: $0.track, reason: $0.reason) },
                                    note: detail)
        case let .journey(_, startID, endID, length):
            guard let start = available.first(where: { $0.id == startID }),
                  let end = available.first(where: { $0.id == endID }) else {
                return DiscoveryPreview(request: request, name: String(localized: "Sonic Journey"), items: [])
            }
            let path = journey(start, end, length: length, tracks: available, vectors: vectors.mapValues(\.values))
            return DiscoveryPreview(request: request, name: "\(start.displayTitle) → \(end.displayTitle)",
                                    items: path.map { .init(track: $0.track, reason: $0.bridgeReason) },
                                    note: path.count < length ? String(localized: "Only \(path.count) eligible songs are available.") : nil)
        }
    }

    private func journey(_ start: Track, _ end: Track, length: Int, tracks: [Track],
                         vectors: [UUID: [Float]]) -> [SonicJourneyStep] {
        var path = SonicJourneyEngine.buildSonicJourney(
            from: start, to: end, in: tracks, vectorsByTrackID: vectors, maxIntermediateHops: length - 2
        )
        guard path.count >= 2, path.count < length, !Task.isCancelled else { return path }

        // Core optimizes for smoothness and can return fewer steps than requested.
        // Split the roughest transition with one extra hop, using a bounded pool
        // near the route so a 12-song preview never repeats a full-library solve.
        let used = Set(path.map(\.id))
        let candidates = tracks.filter { !$0.isSkippedInAutomation && !used.contains($0.id) }
        let origin = SonicJourneyEngine.moodCoordinates(for: start)
        let target = SonicJourneyEngine.moodCoordinates(for: end)
        var bridges = SonicJourneyEngine.moodQuadrantTracks(
            in: candidates, targetEnergy: (origin.energy + target.energy) / 2,
            targetWarmth: (origin.warmth + target.warmth) / 2, limit: 32
        )
        while path.count < length, !bridges.isEmpty, !Task.isCancelled {
            guard let index = path.indices.dropFirst().min(by: {
                path[$0].smoothnessFromPrevious < path[$1].smoothnessFromPrevious
            }) else { break }
            let split = SonicJourneyEngine.buildSonicJourney(
                from: path[index - 1].track, to: path[index].track, in: bridges,
                vectorsByTrackID: vectors, maxIntermediateHops: 1
            )
            guard split.count == 3 else { break }
            bridges.removeAll { $0.id == split[1].id }
            // Keep the engine's updated transition caption without marking a mid-route song as the destination.
            let next = split[2]
            let reason = index == path.count - 1 ? next.bridgeReason :
                next.bridgeReason.replacingOccurrences(of: String(localized: "Destination · \("")"), with: "")
            path[index] = SonicJourneyStep(track: next.track, stepIndex: index + 1,
                                          smoothnessFromPrevious: next.smoothnessFromPrevious, bridgeReason: reason)
            path.insert(split[1], at: index)
        }
        return path
    }
}
