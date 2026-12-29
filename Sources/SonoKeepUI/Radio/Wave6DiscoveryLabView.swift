import SwiftUI
import SonoKeepCore

/// Wave 6 Offline Discovery Studio embedded inside the Radio workspace (`RadioWorkspaceMode.discover`):
/// 1. Plexamp-style Sonic Journey (Track A -> Track B musical bridge pathfinder)
/// 2. 2D Mood / Energy × Warmth Quadrant Pad
/// 3. Time-Travel Radio, Deterministic Album of the Day, and Deep Cuts
/// 4. Roon-style Local Credits Graph & Album Editions / Versions Comparator
public struct Wave6DiscoveryLabView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    @State private var startTrackID: UUID? = nil
    @State private var endTrackID: UUID? = nil
    @State private var showStartPicker: Bool = false
    @State private var showEndPicker: Bool = false
    @State private var startPickerQuery: String = ""
    @State private var endPickerQuery: String = ""
    @State private var journeySteps: [SonicJourneyStep] = []

    @State private var padEnergy: Double = 0.55
    @State private var padWarmth: Double = 0.35
    @State private var padMatches: [Track] = []

    @State private var timeTravelAscending: Bool = true
    @State private var dailySpotlight: AlbumOfTheDaySpotlight? = nil
    @State private var spotlightDay = Date()
    @State private var creditsReport: CreditsConnectionReport? = nil

    @State private var worker = DiscoveryWorker()
    @State private var spotlightTask: Task<Void, Never>? = nil
    @State private var moodTask: Task<Void, Never>? = nil
    @State private var creditsTask: Task<Void, Never>? = nil
    @State private var journeyTask: Task<Void, Never>? = nil

    public init() {}

    private var startTrack: Track? {
        guard let id = startTrackID else { return nil }
        return appState.tracksByID[id]
    }

    private var endTrack: Track? {
        guard let id = endTrackID else { return nil }
        return appState.tracksByID[id]
    }

    private var focalTrack: Track? {
        appState.currentTrack ?? appState.selectedTracks.first ?? appState.allTracks.first
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    Button(MusicSurface.map.musicTitle) { appState.openMusic(.map) }
                    Button(MusicSurface.lines.musicTitle) { appState.openMusic(.lines) }
                }
                EvenColumns(spacing: 18) {
                    dailySpotlightAndMixesCard
                        .frame(maxWidth: .infinity, alignment: .leading)
                    moodQuadrantCard
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                LaterSection(turn: 1) {
                    VStack(alignment: .leading, spacing: 20) {
                        sonicJourneyCard

                        creditsAndEditionsCard
                    }
                }
            }
            .padding(18)
        }
        .background(palette.background)
        .onAppear {
            bootstrapIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            refreshSpotlight()
        }
        .onChange(of: appState.currentTrack?.id) { _, _ in
            refreshCredits()
        }
        // The way found before leads between other songs, but Play Journey still offered it.
        .onChange(of: [startTrackID, endTrackID]) { _, _ in
            journeyTask?.cancel()
            journeySteps = []
        }
        .onChange(of: appState.allTracks.count) { _, _ in
            bootstrapIfNeeded()
        }
    }

    // MARK: - 1. Album of the Day, Time-Travel & Deep Cuts

    // The cards are not private, so that ZZZPagePartsTests can measure them one by one.
    var dailySpotlightAndMixesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Daily Spotlight & Smart Mixes", systemImage: "square.stack")
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)

            if let spot = dailySpotlight {
                VStack(alignment: .leading, spacing: 6) {
                    Text("ALBUM OF THE DAY · \(spotlightDay.formatted(.dateTime.day().month(.wide)))")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.accent)
                    Text(GroupedNames.shown(spot.albumTitle))
                        .font(.headline)
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Text(verbatim: "\(GroupedNames.shown(spot.albumArtist))\(spot.year.map { " · \($0)" } ?? "")")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                    Text(spot.reason)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.tertiaryInk)

                    Button("Play Album of the Day") {
                        let tracks = spot.trackIDs.compactMap { appState.tracksByID[$0] }
                        guard !tracks.isEmpty else { return }
                        Task { await appState.playTracks(tracks) }
                    }
                    .prominentButton()
                    .controlSize(.small)
                    .padding(.top, 2)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            Divider()

            HStack(spacing: 8) {
                Button {
                    playTimeTravelMix()
                } label: {
                    Label("Time-Travel Mix", systemImage: "clock.arrow.circlepath")
                }
                .controlSize(.small)

                Picker("Direction", selection: $timeTravelAscending) {
                    Text("Old → New").tag(true)
                    Text("New → Old").tag(false)
                }
                .labelsHidden()
                .segmentsOrMenu()
                .controlSize(.small)
            }

            Button {
                playDeepCuts()
            } label: {
                Label("Play Deep Cuts (Hidden Album Gems)", systemImage: "diamond")
            }
            .controlSize(.small)
        }
        .padding(14)
        .background(palette.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    // MARK: - 2. 2D Mood / Energy × Warmth Pad

    var moodQuadrantCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Mood & Energy Quadrant", systemImage: "circle.grid.cross")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Spacer()
                Button("Play \(padMatches.count) Matches") {
                    guard !padMatches.isEmpty else { return }
                    Task { await appState.playTracks(padMatches) }
                }
                .controlSize(.small)
                .disabled(padMatches.isEmpty)
            }

            GeometryReader { geo in
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.background)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(palette.hairline, lineWidth: 1)
                        )

                    // Crosshair guides
                    Path { p in
                        p.move(to: CGPoint(x: geo.size.width * 0.5, y: 0))
                        p.addLine(to: CGPoint(x: geo.size.width * 0.5, y: geo.size.height))
                        p.move(to: CGPoint(x: 0, y: geo.size.height * 0.5))
                        p.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height * 0.5))
                    }
                    .stroke(palette.hairline, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

                    VStack {
                        Text("ENERGETIC")
                            .font(SKTokens.monoCaption(textSize, weight: .semibold))
                            .foregroundStyle(palette.tertiaryInk)
                        Spacer()
                        HStack {
                            Text("WARM / ACOUSTIC")
                                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                                .foregroundStyle(palette.tertiaryInk)
                            Spacer()
                            Text("BRIGHT / ELECTRONIC")
                                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                                .foregroundStyle(palette.tertiaryInk)
                        }
                        Spacer()
                        Text("CALM")
                            .font(SKTokens.monoCaption(textSize, weight: .semibold))
                            .foregroundStyle(palette.tertiaryInk)
                    }
                    .padding(6)

                    // Draggable cursor dot
                    Circle()
                        .fill(palette.accent)
                        .frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
                        .position(
                            x: CGFloat(padWarmth) * geo.size.width,
                            y: CGFloat(1.0 - padEnergy) * geo.size.height
                        )
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            padWarmth = min(1, max(0, Double(value.location.x / max(1, geo.size.width))))
                            padEnergy = min(1, max(0, 1.0 - Double(value.location.y / max(1, geo.size.height))))
                            refreshMoodMatches()
                        }
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Mood and Energy Quadrant Pad")
                .accessibilityValue("Energy \(Int((padEnergy * 100).rounded())) percent, Tone \(Int((padWarmth * 100).rounded())) percent, \(padMatches.count) matching tracks")
                .accessibilityHint("Drag or use the Energy and Tone sliders below")
            }
            .frame(height: 138)

            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    Text("Energy")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                    Slider(
                        value: Binding(
                            get: { padEnergy },
                            set: { v in padEnergy = v; refreshMoodMatches() }
                        ),
                        in: 0...1
                    )
                    .controlSize(.mini)
                    .accessibilityLabel("Mood Energy")
                    .accessibilityValue("\(Int((padEnergy * 100).rounded())) percent")
                }
                HStack(spacing: 4) {
                    Text("Tone")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                    Slider(
                        value: Binding(
                            get: { padWarmth },
                            set: { v in padWarmth = v; refreshMoodMatches() }
                        ),
                        in: 0...1
                    )
                    .controlSize(.mini)
                    .accessibilityLabel("Mood Warmth to Brightness")
                    .accessibilityValue("\(Int((padWarmth * 100).rounded())) percent")
                }
            }

            if !padMatches.isEmpty {
                Text("Top matches: \(padMatches.prefix(3).map(\.displayTitle).joined(separator: " · "))")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
            }
        }
        .padding(14)
        .background(palette.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    // MARK: - 3. Sonic Journey (A -> B Bridge)

    var sonicJourneyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Sonic Journey (A → B Musical Bridge)", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Spacer()
                if !journeySteps.isEmpty {
                    Button("Play Journey (\(countText(journeySteps.count, "track")))") {
                        Task { await appState.playTracks(journeySteps.map(\.track)) }
                    }
                    .prominentButton()
                    .controlSize(.small)
                }
            }

            HStack(spacing: 10) {
                Button {
                    showStartPicker = true
                } label: {
                    HStack {
                        Text(startTrack.map { "\($0.displayTitle) · \($0.artistDisplay)" } ?? String(localized: "Start Track…"))
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(startTrack == nil ? palette.tertiaryInk : palette.ink)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "magnifyingglass")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(palette.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Choose Sonic Journey Start Track")
                .accessibilityValue(startTrack?.displayTitle ?? String(localized: "None selected"))
                .popover(isPresented: $showStartPicker, arrowEdge: .bottom) {
                    journeyTrackPickerPopover(
                        title: String(localized: "Start Track"),
                        query: $startPickerQuery,
                        selectedID: $startTrackID,
                        isPresented: $showStartPicker
                    )
                }

                Image(systemName: "arrow.right")
                    .foregroundStyle(palette.secondaryInk)
                    .accessibilityHidden(true)

                Button {
                    showEndPicker = true
                } label: {
                    HStack {
                        Text(endTrack.map { "\($0.displayTitle) · \($0.artistDisplay)" } ?? String(localized: "Destination Track…"))
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(endTrack == nil ? palette.tertiaryInk : palette.ink)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "magnifyingglass")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(palette.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Choose Sonic Journey Destination Track")
                .accessibilityValue(endTrack?.displayTitle ?? String(localized: "None selected"))
                .popover(isPresented: $showEndPicker, arrowEdge: .bottom) {
                    journeyTrackPickerPopover(
                        title: String(localized: "Destination Track"),
                        query: $endPickerQuery,
                        selectedID: $endTrackID,
                        isPresented: $showEndPicker
                    )
                }

                Button("Build Bridge") {
                    buildJourney()
                }
                .controlSize(.small)
                .disabled(startTrackID == nil || endTrackID == nil || startTrackID == endTrackID)
            }

            if !journeySteps.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(journeySteps) { step in
                        HStack(spacing: 10) {
                            Text("\(step.stepIndex + 1)")
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.accent)
                                .frame(width: 20, alignment: .trailing)
                            Text(step.track.displayTitle)
                                .font(SKTokens.captionFont(textSize, weight: .semibold))
                                .foregroundStyle(palette.ink)
                                .lineLimit(1)
                            Text(step.track.artistDisplay)
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                            Spacer()
                            Text(step.bridgeReason)
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                        }
                        .padding(.vertical, 2)
                    }
                }
                .padding(10)
                .background(palette.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(14)
        .background(palette.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    // MARK: - 4. Local Credits Graph & Album Editions Comparator

    var creditsAndEditionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Local Credits & Editions Explorer", systemImage: "network")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Spacer()
                if let focal = focalTrack {
                    Text("Focused on: \(focal.displayTitle) · \(focal.album)")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }
            }

            if let report = creditsReport {
                if !report.albumEditions.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("ALBUM EDITIONS & PRESSINGS (\(report.albumEditions.count))")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.secondaryInk)
                        ForEach(report.albumEditions) { edition in
                            HStack(spacing: 10) {
                                Text(edition.rawAlbumTitle)
                                    .font(SKTokens.captionFont(textSize, weight: .semibold))
                                    .foregroundStyle(palette.ink)
                                    .lineLimit(1)
                                Spacer()
                                Text(edition.qualitySummary)
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(edition.isHiRes ? palette.accent : palette.secondaryInk)
                                Text(countText(edition.trackCount, "track"))
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(palette.tertiaryInk)
                                Button("Play") {
                                    let tracks = edition.trackIDs.compactMap { appState.tracksByID[$0] }
                                    Task { await appState.playTracks(tracks) }
                                }
                                .controlSize(.mini)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(palette.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                }

                connectionRow(title: String(localized: "APPEARS ON / COLLABORATORS"), items: report.appearsOn)
                connectionRow(title: String(localized: "SAME RECORD LABEL"), items: report.sameLabel)
                connectionRow(title: String(localized: "SAME COMPOSER"), items: report.sameComposer)
                connectionRow(title: String(localized: "SAME YEAR & ERA COHORT"), items: report.sameYearCohort)
            } else {
                Text("Play or select any track to explore album pressings, collaborators, record labels, and era links across your local library.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
            }
        }
        .padding(14)
        .background(palette.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func connectionRow(title: String, items: [CreditConnectionItem]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text("\(title) (\(items.count))")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.secondaryInk)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(items) { item in
                            Button {
                                Task { await appState.playTrack(item.track) }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.track.album.isEmpty ? item.track.displayTitle : item.track.album)
                                        .font(SKTokens.captionFont(textSize, weight: .semibold))
                                        .foregroundStyle(palette.ink)
                                        .lineLimit(1)
                                    Text(item.track.artistDisplay)
                                        .font(.caption2)
                                        .foregroundStyle(palette.secondaryInk)
                                        .lineLimit(1)
                                    Text(item.sharedEntity)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(palette.accent)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .frame(width: 170, alignment: .leading)
                                .background(palette.background, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(palette.hairline, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func journeyTrackPickerPopover(
        title: String,
        query: Binding<String>,
        selectedID: Binding<UUID?>,
        isPresented: Binding<Bool>
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)
            TextField("Search all \(appState.allTracks.count) tracks…", text: query)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .accessibilityLabel("\(title) search")
            FoundSongs(query: query.wrappedValue, limit: 120) { found in
                let matches = found ?? []
                if found == nil {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, minHeight: 150)
                } else if matches.isEmpty {
                    Text("No matching tracks.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .frame(maxWidth: .infinity, minHeight: 150)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(matches) { track in
                                let isChosen = selectedID.wrappedValue == track.id
                                Button {
                                    selectedID.wrappedValue = track.id
                                    isPresented.wrappedValue = false
                                } label: {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(track.displayTitle)
                                            .font(SKTokens.captionFont(textSize, weight: isChosen ? .semibold : .medium))
                                            .foregroundStyle(isChosen ? palette.accent : palette.ink)
                                            .lineLimit(1)
                                        Text("\(track.artistDisplay) · \(track.album)")
                                            .font(.caption2)
                                            .foregroundStyle(palette.secondaryInk)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(isChosen ? palette.selectionBackground : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(height: 220)
                }
                if found != nil && query.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && appState.allTracks.count > matches.count {
                    Text("Showing the first \(matches.count) of \(appState.allTracks.count.formatted()) tracks. Search to find others.")
                        .font(.caption2)
                        .foregroundStyle(palette.tertiaryInk)
                }
            }
        }
        .padding(12)
        .frame(width: 360)
    }

    private func bootstrapIfNeeded() {
        if startTrackID == nil {
            startTrackID = focalTrack?.id
        }
        if endTrackID == nil {
            endTrackID = appState.allTracks.last(where: { $0.id != startTrackID })?.id
        }
        refreshSpotlight()
        refreshMoodMatches()
        refreshCredits()
    }

    // Everything below reads the whole library, so it runs on `worker` and only the newest request of a kind is shown.

    private func refreshSpotlight() {
        let library = appState.allTracks
        spotlightTask?.cancel()
        spotlightTask = Task {
            let day = Date()
            let pick = await worker.albumOfTheDay(in: library, date: day)
            guard !Task.isCancelled else { return }
            dailySpotlight = pick
            spotlightDay = day
        }
    }

    private func refreshMoodMatches() {
        let library = appState.allTracks
        let (energy, warmth) = (padEnergy, padWarmth)
        moodTask?.cancel()
        moodTask = Task {
            guard let matches = await worker.moodMatches(in: library, energy: energy, warmth: warmth), !Task.isCancelled else { return }
            padMatches = matches
        }
    }

    private func refreshCredits() {
        creditsTask?.cancel()
        guard let focal = focalTrack else {
            creditsReport = nil
            return
        }
        let library = appState.allTracks
        creditsTask = Task {
            guard let report = await worker.credits(for: focal, in: library), !Task.isCancelled else { return }
            creditsReport = report
        }
    }

    private func buildJourney() {
        guard let start = startTrack, let end = endTrack else { return }
        let library = appState.allTracks
        let database = appState.database
        journeyTask?.cancel()
        journeyTask = Task {
            guard let steps = await worker.journey(from: start, to: end, in: library, database: database), !Task.isCancelled else { return }
            journeySteps = steps
        }
    }

    private func playTimeTravelMix() {
        let library = appState.allTracks
        let ascending = timeTravelAscending
        Task {
            let mix = await worker.timeTravelMix(in: library, ascending: ascending)
            guard !mix.isEmpty else {
                appState.showToast(String(localized: "Time-Travel Radio"), detail: String(localized: "Add release years to tracks to unlock chronological mixes."))
                return
            }
            appState.showToast(String(localized: "Time-Travel Mix Started"), detail: ascending ? String(localized: "\(countText(mix.count, "track")), oldest to newest") : String(localized: "\(countText(mix.count, "track")), newest to oldest"))
            await appState.playTracks(mix)
        }
    }

    private func playDeepCuts() {
        let library = appState.allTracks
        Task {
            let cuts = await worker.deepCuts(in: library)
            guard !cuts.isEmpty else {
                appState.showToast(String(localized: "Deep Cuts"), detail: String(localized: "Play a few albums first so SonoKeep can find your underplayed album gems."))
                return
            }
            appState.showToast(String(localized: "Deep Cuts Mix Started"), detail: String(localized: "\(cuts.count) hidden album gems queued"))
            await appState.playTracks(cuts)
        }
    }
}

/// Does the discovery work away from the main thread, one request at a time. A request that was replaced while it
/// waited returns nil at once, so dragging the mood pad never piles up work.
private actor DiscoveryWorker {
    private func playable(_ library: [Track]) -> [Track] {
        library.filter { !$0.isOffline && !$0.isCorrupt }
    }

    func albumOfTheDay(in library: [Track], date: Date) -> AlbumOfTheDaySpotlight? {
        SonicJourneyEngine.albumOfTheDay(in: playable(library), date: date)
    }

    func moodMatches(in library: [Track], energy: Double, warmth: Double) -> [Track]? {
        guard !Task.isCancelled else { return nil }
        return SonicJourneyEngine.moodQuadrantTracks(in: playable(library), targetEnergy: energy, targetWarmth: warmth, limit: 25)
    }

    func credits(for track: Track, in library: [Track]) -> CreditsConnectionReport? {
        guard !Task.isCancelled else { return nil }
        return CreditsGraphEngine.explore(for: track, in: library)
    }

    func journey(from start: Track, to end: Track, in library: [Track], database: LibraryDatabase) async -> [SonicJourneyStep]? {
        let analyzed = (try? await database.fetchAllSonicFeatures()) ?? [:]
        guard !Task.isCancelled else { return nil }
        return SonicJourneyEngine.buildSonicJourney(
            from: start,
            to: end,
            in: playable(library),
            vectorsByTrackID: analyzed.compactMapValues { SonicFeatureVector(bytes: $0.vector)?.values }
        )
    }

    func timeTravelMix(in library: [Track], ascending: Bool) -> [Track] {
        SonicJourneyEngine.buildTimeTravelMix(in: playable(library), ascending: ascending, limit: 40)
    }

    func deepCuts(in library: [Track]) -> [Track] {
        SonicJourneyEngine.deepCuts(in: playable(library), limit: 30)
    }
}
