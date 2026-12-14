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
    @State private var journeySteps: [SonicJourneyStep] = []

    @State private var padEnergy: Double = 0.55
    @State private var padWarmth: Double = 0.35
    @State private var padMatches: [Track] = []

    @State private var timeTravelAscending: Bool = true
    @State private var dailySpotlight: AlbumOfTheDaySpotlight? = nil
    @State private var creditsReport: CreditsConnectionReport? = nil

    public init() {}

    private var candidateTracks: [Track] {
        Array(appState.allTracks.prefix(350))
    }

    private var focalTrack: Track? {
        appState.currentTrack ?? appState.selectedTracks.first ?? appState.allTracks.first
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 18) {
                    dailySpotlightAndMixesCard
                        .frame(maxWidth: .infinity, alignment: .leading)
                    moodQuadrantCard
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                sonicJourneyCard

                creditsAndEditionsCard
            }
            .padding(18)
        }
        .background(palette.background)
        .onAppear {
            bootstrapIfNeeded()
        }
        .onChange(of: appState.currentTrack?.id) { _, _ in
            refreshCredits()
        }
        .onChange(of: appState.allTracks.count) { _, _ in
            bootstrapIfNeeded()
        }
    }

    // MARK: - 1. Album of the Day, Time-Travel & Deep Cuts

    private var dailySpotlightAndMixesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Daily Spotlight & Smart Mixes", systemImage: "sparkles.rectangle.stack")
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)

            if let spot = dailySpotlight {
                VStack(alignment: .leading, spacing: 6) {
                    Text("ALBUM OF THE DAY · \(spot.dateKey)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.accent)
                    Text(spot.albumTitle)
                        .font(.headline)
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Text("\(spot.albumArtist)\(spot.year.map { " · \($0)" } ?? "")")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                    Text(spot.reason)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.tertiaryInk)

                    Button("Play Album of the Day") {
                        let tracks = spot.trackIDs.compactMap { id in appState.allTracks.first(where: { $0.id == id }) }
                        guard !tracks.isEmpty else { return }
                        Task { await appState.playTracks(tracks) }
                    }
                    .buttonStyle(.borderedProminent)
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
                    let mix = SonicJourneyEngine.buildTimeTravelMix(in: appState.allTracks, ascending: timeTravelAscending, limit: 40)
                    guard !mix.isEmpty else {
                        appState.showToast("Time-Travel Radio", detail: "Add release years to tracks to unlock chronological mixes.")
                        return
                    }
                    Task { await appState.playTracks(mix) }
                    appState.showToast("Time-Travel Mix Started", detail: "\(mix.count) tracks (\(timeTravelAscending ? "Oldest → Newest" : "Newest → Oldest"))")
                } label: {
                    Label("Time-Travel Mix", systemImage: "clock.arrow.circlepath")
                }
                .controlSize(.small)

                Picker("Direction", selection: $timeTravelAscending) {
                    Text("Old → New").tag(true)
                    Text("New → Old").tag(false)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 140)
            }

            Button {
                let cuts = SonicJourneyEngine.deepCuts(in: appState.allTracks, limit: 30)
                guard !cuts.isEmpty else {
                    appState.showToast("Deep Cuts", detail: "Play a few albums first so SonoKeep can find your underplayed album gems.")
                    return
                }
                Task { await appState.playTracks(cuts) }
                appState.showToast("Deep Cuts Mix Started", detail: "\(cuts.count) hidden album gems queued")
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

    private var moodQuadrantCard: some View {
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
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.tertiaryInk)
                        Spacer()
                        HStack {
                            Text("WARM / ACOUSTIC")
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                .foregroundStyle(palette.tertiaryInk)
                            Spacer()
                            Text("BRIGHT / ELECTRONIC")
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                .foregroundStyle(palette.tertiaryInk)
                        }
                        Spacer()
                        Text("CALM")
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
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
            }
            .frame(height: 138)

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

    private var sonicJourneyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Sonic Journey (A → B Musical Bridge)", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Spacer()
                if !journeySteps.isEmpty {
                    Button("Play Journey (\(journeySteps.count) tracks)") {
                        Task { await appState.playTracks(journeySteps.map(\.track)) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            HStack(spacing: 10) {
                Picker("Start", selection: $startTrackID) {
                    Text("Start Track…").tag(UUID?.none)
                    ForEach(candidateTracks) { t in
                        Text("\(t.displayTitle) — \(t.artistDisplay)").tag(UUID?.some(t.id))
                    }
                }
                .frame(maxWidth: .infinity)

                Image(systemName: "arrow.right")
                    .foregroundStyle(palette.secondaryInk)

                Picker("Destination", selection: $endTrackID) {
                    Text("Destination Track…").tag(UUID?.none)
                    ForEach(candidateTracks) { t in
                        Text("\(t.displayTitle) — \(t.artistDisplay)").tag(UUID?.some(t.id))
                    }
                }
                .frame(maxWidth: .infinity)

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

    private var creditsAndEditionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Local Credits & Editions Explorer", systemImage: "network")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Spacer()
                if let focal = focalTrack {
                    Text("Focused on: \(focal.displayTitle) — \(focal.album)")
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
                                Text("\(edition.trackCount) tracks")
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(palette.tertiaryInk)
                                Button("Play") {
                                    let tracks = edition.trackIDs.compactMap { id in appState.allTracks.first(where: { $0.id == id }) }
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

                connectionRow(title: "APPEARS ON / COLLABORATORS", items: report.appearsOn)
                connectionRow(title: "SAME RECORD LABEL", items: report.sameLabel)
                connectionRow(title: "SAME COMPOSER", items: report.sameComposer)
                connectionRow(title: "SAME YEAR & ERA COHORT", items: report.sameYearCohort)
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

    private func bootstrapIfNeeded() {
        if startTrackID == nil {
            startTrackID = focalTrack?.id
        }
        if endTrackID == nil {
            endTrackID = candidateTracks.last(where: { $0.id != startTrackID })?.id
        }
        dailySpotlight = SonicJourneyEngine.albumOfTheDay(in: appState.allTracks)
        refreshMoodMatches()
        refreshCredits()
    }

    private func refreshMoodMatches() {
        padMatches = SonicJourneyEngine.moodQuadrantTracks(
            in: appState.allTracks,
            targetEnergy: padEnergy,
            targetWarmth: padWarmth,
            limit: 25
        )
    }

    private func refreshCredits() {
        guard let focal = focalTrack else {
            creditsReport = nil
            return
        }
        creditsReport = CreditsGraphEngine.explore(for: focal, in: appState.allTracks)
    }

    private func buildJourney() {
        guard let sID = startTrackID, let eID = endTrackID,
              let start = appState.allTracks.first(where: { $0.id == sID }),
              let end = appState.allTracks.first(where: { $0.id == eID }) else { return }
        journeySteps = SonicJourneyEngine.buildSonicJourney(from: start, to: end, in: appState.allTracks)
    }
}
