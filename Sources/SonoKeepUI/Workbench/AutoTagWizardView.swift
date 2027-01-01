import AppKit
import Foundation
import SwiftUI
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepIntegrations

public struct AutoTagWizardView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.dismiss) private var dismiss

    private let explicitTrackIDs: [UUID]?

    /// One song after the other, or whole albums. Nil until the listener chooses: then several songs are taken as albums.
    private enum Mode: Hashable { case songs, albums }
    @State private var chosenMode: Mode?

    // Target track navigation
    @State private var activeTrackID: UUID?

    // Lookup sources & persisted AcoustID API key
    @State private var useMusicBrainz: Bool = true
    @State private var useDiscogs: Bool = true
    #if MAC_APP_STORE
    @State private var useAcoustID: Bool = false
    #else
    @State private var useAcoustID: Bool = true
    #endif
    @State private var acoustIDAPIKey: String = ""
    @State private var savedAcoustIDAPIKey: String = ""
    @State private var useManualQuery: Bool = false
    @State private var queryTitle: String = ""
    @State private var queryArtist: String = ""
    @State private var queryAlbum: String = ""
    @State private var queryISRC: String = ""

    // Results & Diff Plan state
    @State private var isLookingUp: Bool = false
    @State private var lookupTask: Task<Void, Never>?
    @State private var lookupError: String?
    @State private var acoustIDNote: String?
    @State private var candidates: [ScoredAutoTagCandidate] = []
    @State private var selectedCandidateID: UUID?
    @State private var diffPlan: AutoTagDiffPlan?

    // Cover Art Archive preview
    @State private var isFetchingCoverArt: Bool = false
    @State private var fetchedCoverArt: EmbeddedArtwork?
    @State private var coverArtMessage: String?
    @State private var includeCoverArt: Bool = true

    // Apply state
    @State private var isApplying: Bool = false

    /// The songs read from the database: a large library does not keep them in memory.
    @State private var loadedTracks: [UUID: Track] = [:]
    @State private var isLoadingTracks = true

    public init(trackIDs: [UUID]? = nil) {
        self.explicitTrackIDs = trackIDs
    }

    private var fpcalcAvailable: Bool {
        #if MAC_APP_STORE
        return false
        #else
        return ExternalToolLocator.fpcalcURL != nil
        #endif
    }

    private var isLibraryOnly: Bool {
        appState.preferences.tagWritePolicy == .neverModifyFiles
    }

    private var targetTracks: [Track] {
        if let ids = explicitTrackIDs, !ids.isEmpty {
            return ids.compactMap { appState.tracksByID[$0] ?? appState.resolvedTrackCache[$0] ?? loadedTracks[$0] }
        }
        let selected = appState.selectedTracks
        if !selected.isEmpty {
            return selected
        }
        let pool = appState.displayedTracks.isEmpty ? appState.allTracks : appState.displayedTracks
        return Array(pool.prefix(25))
    }

    private var activeTrack: Track? { chosenTrack(in: targetTracks) }

    private func chosenTrack(in songs: [Track]) -> Track? {
        if let id = activeTrackID, let t = songs.first(where: { $0.id == id }) {
            return t
        }
        return songs.first
    }

    public var body: some View {
        // Asked for once: with a whole library each time copies every song, for every letter typed in the search.
        let songs = targetTracks
        VStack(spacing: 0) {
            headerBar(songCount: songs.count)
            Divider()

            if songs.count > 1, mode(songCount: songs.count) == .albums {
                AlbumTagView(songs: songs, musicBrainzClient: appState.musicBrainzClient, coverClient: appState.coverArtClient)
            } else if let track = chosenTrack(in: songs) {
                HSplitView {
                    VStack(spacing: 10) {
                        if songs.count > 1 {
                            trackSwitcherStrip(songs: songs, active: track)
                        }
                        lookupControlsCard(for: track)
                        candidateListPanel
                    }
                    .padding(12)
                    .frame(minWidth: 230, idealWidth: 360, maxHeight: .infinity, alignment: .top)

                    VStack(spacing: 10) {
                        diffPlanPanel(for: track)
                    }
                    .padding(12)
                    .frame(minWidth: 240, idealWidth: 440, maxHeight: .infinity, alignment: .top)
                }
            } else if isLoadingTracks, explicitTrackIDs?.isEmpty == false {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 6) {
                    Text("No Tracks Selected")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk)
                    #if MAC_APP_STORE
                    Text("Select one or more tracks to search MusicBrainz or Discogs.")
                        .font(.caption)
                        .foregroundStyle(palette.tertiaryInk)
                    #else
                    Text("Select one or more tracks to search MusicBrainz, Discogs, or AcoustID.")
                        .font(.caption)
                        .foregroundStyle(palette.tertiaryInk)
                    #endif
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 480, minHeight: 360)
        .background(palette.background)
        .task {
            let tracks = await appState.resolveFullTracks(ids: explicitTrackIDs ?? [])
            loadedTracks = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            isLoadingTracks = false
            if activeTrackID == nil { activeTrackID = targetTracks.first?.id }
        }
        .onAppear {
            loadAcoustIDKey()
            if activeTrackID == nil {
                activeTrackID = targetTracks.first?.id
            }
            syncQueryFieldsFromActiveTrack()
        }
        .onDisappear {
            lookupTask?.cancel()
            lookupTask = nil
            saveAcoustIDKeyIfChanged()
        }
        .onChange(of: activeTrackID) { _ in
            lookupTask?.cancel()
            lookupTask = nil
            isLookingUp = false
            syncQueryFieldsFromActiveTrack()
            candidates = []
            selectedCandidateID = nil
            diffPlan = nil
            fetchedCoverArt = nil
            coverArtMessage = nil
            lookupError = nil
            acoustIDNote = nil
        }
    }

    // MARK: - Header

    private func mode(songCount: Int) -> Mode { chosenMode ?? (songCount > 1 ? .albums : .songs) }

    private func headerBar(songCount: Int) -> some View {
        HStack(spacing: 10) {
            Text("Auto-Tag")
                .font(.subheadline.weight(.semibold))
            if songCount > 1 {
                Picker("Scope", selection: Binding(get: { mode(songCount: songCount) }, set: { chosenMode = $0 })) {
                    Text("Albums").tag(Mode.albums)
                    Text("Songs").tag(Mode.songs)
                }
                .segmentsOrMenu()
                .controlSize(.small)
            }
            Spacer()
            TagWritePolicyBadge()
            if explicitTrackIDs != nil && appState.activeSheet != nil {
                Button("Done") { dismiss() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Track Switcher

    /// The songs of the menu. Each one is a menu item, and a whole library of them would stop the window for a long time.
    static func nearby(_ songs: [Track], around chosen: UUID?) -> ArraySlice<Track> {
        let reach = 100
        guard songs.count > 2 * reach + 1 else { return songs[...] }
        let place = songs.firstIndex { $0.id == chosen } ?? 0
        let start = min(max(0, place - reach), songs.count - 2 * reach - 1)
        return songs[start...(start + 2 * reach)]
    }

    private func trackSwitcherStrip(songs: [Track], active: Track) -> some View {
        HStack(spacing: 6) {
            Text("Track:")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("Track", selection: Binding(
                get: { active.id },
                set: { activeTrackID = $0 }
            )) {
                ForEach(Self.nearby(songs, around: active.id)) { track in
                    Text("\(track.displayTitle) · \(track.artistDisplay.isEmpty ? String(localized: "Unknown Artist") : track.artistDisplay)")
                        .tag(track.id)
                }
            }
            .labelsHidden()
            .accessibilityLabel("Select track to auto-tag")
            .controlSize(.small)

            if let idx = songs.firstIndex(where: { $0.id == active.id }) {
                Text("\(idx + 1)/\(songs.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)

                Button {
                    if idx > 0 { activeTrackID = songs[idx - 1].id }
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(idx <= 0)
                .accessibilityLabel("Previous track")

                Button {
                    if idx + 1 < songs.count { activeTrackID = songs[idx + 1].id }
                } label: {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(idx + 1 >= songs.count)
                .accessibilityLabel("Next track")
            }
        }
    }

    // MARK: - Lookup Controls

    /// Discogs refuses every search without one.
    private var hasDiscogsToken: Bool { !appState.preferences.discogsPersonalToken.isEmpty }

    private func lookupControlsCard(for track: Track) -> some View {
        WorkbenchCard(
            title: track.displayTitle,
            subtitle: "\(track.artistDisplay.isEmpty ? String(localized: "Unknown Artist") : track.artistDisplay) · \(track.album.isEmpty ? String(localized: "No Album") : track.album) · \(WorkbenchFormatters.duration(track.effectiveDurationSeconds))"
        ) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Toggle("MusicBrainz", isOn: $useMusicBrainz)
                    Toggle("Discogs", isOn: Binding(get: { useDiscogs && hasDiscogsToken }, set: { useDiscogs = $0 }))
                        .disabled(!hasDiscogsToken)
                    #if !MAC_APP_STORE
                    Toggle("AcoustID", isOn: $useAcoustID)
                    #endif
                }
                .toggleStyle(.checkbox)
                .font(.caption)

                if !hasDiscogsToken {
                    Text("Discogs needs a free personal token. You can add it in Settings ▸ Integrations.")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk)
                }

                #if !MAC_APP_STORE
                if useAcoustID {
                    if fpcalcAvailable {
                        HStack(spacing: 6) {
                            Text("AcoustID Key:")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            SecureField("API key (saved in your Keychain)", text: $acoustIDAPIKey)
                                .onSubmit { saveAcoustIDKeyIfChanged() }
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                            Text("Fingerprint ready")
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryInk)
                        }
                    } else {
                        Text("Acoustic fingerprinting requires the Chromaprint helper. MusicBrainz and Discogs search work without it.")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryInk)
                    }
                }
                #endif

                DisclosureGroup("Manual Query", isExpanded: $useManualQuery) {
                    VStack(spacing: 5) {
                        HStack(spacing: 6) {
                            TextField("Title", text: $queryTitle)
                            TextField("Artist", text: $queryArtist)
                        }
                        HStack(spacing: 6) {
                            TextField("Album", text: $queryAlbum)
                            TextField("ISRC", text: $queryISRC)
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .padding(.top, 4)
                }
                .font(.caption)

                HStack(spacing: 8) {
                    Button {
                        startLookup(for: track)
                    } label: {
                        if isLookingUp {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.small)
                                Text("Searching…")
                            }
                        } else {
                            Text("Search")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .disabled(isLookingUp || (!useMusicBrainz && !(useDiscogs && hasDiscogsToken) && (AppDistribution.isMacAppStore || !useAcoustID)))

                    if !candidates.isEmpty {
                        Text(countText(candidates.count, "match", plural: "matches"))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }
                    Spacer()
                }

                if let acoustIDNote {
                    Text(acoustIDNote)
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk)
                }

                if let lookupError {
                    Text(lookupError)
                        .font(.caption)
                        .foregroundStyle(palette.criticalTextColor)
                }
            }
        }
    }

    // MARK: - Candidate List

    private var candidateListPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("CANDIDATES")
                .font(SKTokens.captionFont(textSize, weight: .semibold))
                .foregroundStyle(palette.secondaryInk)

            if isLookingUp {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Querying metadata providers…")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if candidates.isEmpty {
                Text("Run a search to rank candidates.")
                    .font(.caption)
                    .foregroundStyle(palette.tertiaryInk)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.background)
                    .overlay(
                        RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                    )
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(candidates) { scored in
                            candidateRow(scored)
                            Divider()
                        }
                    }
                }
                .background(palette.background)
                .overlay(
                    RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                )
                .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func candidateRow(_ scored: ScoredAutoTagCandidate) -> some View {
        let isSelected = selectedCandidateID == scored.id
        let cand = scored.candidate
        let bd = scored.breakdown

        return Button {
            selectCandidate(scored)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(cand.title ?? String(localized: "(Album Match)"))
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Spacer()
                    Text(cand.sourceName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Text(cand.artists.isEmpty ? String(localized: "Unknown Artist") : cand.artists.joined(separator: "; "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    if let alb = cand.album, !alb.isEmpty {
                        Text(alb).lineLimit(1)
                    }
                    if let y = cand.year {
                        Text("· \(String(y))").monospacedDigit()
                    }
                    if let tn = cand.trackNumber {
                        Text("· #\(tn)").monospacedDigit()
                    }
                    if let dur = cand.durationSeconds, dur > 0 {
                        Text("· \(WorkbenchFormatters.duration(dur))").monospacedDigit()
                    }
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)

                ConfidenceScoreBar(score: bd.finalScore)

                Text("Title \(Int(clamped: (bd.titleSimilarity * 100).rounded()))% · Artist \(Int(clamped: (bd.artistSimilarity * 100).rounded()))% · Album \(Int(clamped: (bd.albumSimilarity * 100).rounded()))%\(bd.durationPenalty > 0.005 ? " · Dur -\(Int(clamped: (bd.durationPenalty * 100).rounded()))%" : "")\(bd.trackNumberBonus > 0.005 ? " · # +\(Int(clamped: (bd.trackNumberBonus * 100).rounded()))%" : "")")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? palette.accentSoftFill : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Interactive Field Diff & Cover Art Panel

    private func diffPlanPanel(for track: Track) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let plan = diffPlan {
                WorkbenchCard(
                    title: String(localized: "Field Diff (\(plan.selectedItems.count)/\(plan.items.count) selected)"),
                    subtitle: String(localized: "Source: \(plan.candidate.sourceName)")
                ) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Button("Select All") { diffPlan?.setAllSelected(true) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            Button("None") { diffPlan?.setAllSelected(false) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            Spacer()
                            if plan.candidate.confidence < 0.65 {
                                Text("Low confidence · review fields")
                                    .font(.caption2)
                                    .foregroundStyle(palette.criticalTextColor)
                            }
                        }

                        if plan.items.isEmpty {
                            Text("All fields already match this candidate.")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                                .padding(.vertical, 12)
                                .frame(maxWidth: .infinity)
                        } else {
                            HStack(spacing: 6) {
                                Text("").frame(width: 18)
                                Text("Field").frame(width: 96, alignment: .leading)
                                Text("Current").frame(maxWidth: .infinity, alignment: .leading)
                                Text("New Value").frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.secondaryInk)
                            .padding(.horizontal, 6)

                            ScrollView {
                                LazyVStack(spacing: 0) {
                                    ForEach(plan.items.indices, id: \.self) { idx in
                                        let item = plan.items[idx]
                                        let fieldName = item.entry.field == .custom ? (item.entry.customKey ?? String(localized: "Custom")) : item.entry.field.displayLabel
                                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                                            Toggle("Apply \(fieldName) change", isOn: Binding(
                                                get: { Self.isChosen(idx, in: diffPlan?.items) },
                                                set: { if diffPlan?.items.indices.contains(idx) == true { diffPlan?.items[idx].isSelected = $0 } }
                                            ))
                                            .toggleStyle(.checkbox)
                                            .labelsHidden()
                                            .frame(width: 18)

                                            Text(fieldName)
                                                .font(.caption)
                                                .foregroundStyle(palette.secondaryInk)
                                                .frame(width: 96, alignment: .leading)
                                                .lineLimit(1)

                                            Text(item.entry.oldValue.isEmpty ? String(localized: "(empty)") : item.entry.oldValue)
                                                .font(.system(.caption, design: .monospaced))
                                                .foregroundStyle(item.entry.oldValue.isEmpty ? palette.tertiaryInk : palette.secondaryInk)
                                                .strikethrough(item.isSelected && !item.entry.oldValue.isEmpty)
                                                .lineLimit(2)
                                                .frame(maxWidth: .infinity, alignment: .leading)

                                            Text(item.entry.newValue)
                                                .font(.system(.caption, design: .monospaced))
                                                .foregroundStyle(item.isSelected ? palette.ink : palette.tertiaryInk)
                                                .lineLimit(2)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 4)
                                        Divider()
                                    }
                                }
                            }
                            .background(palette.background)
                            .overlay(
                                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                    .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                            )
                            .frame(minHeight: 150, maxHeight: 280)
                        }
                    }
                }

                // Cover Art Preview
                WorkbenchCard(
                    title: String(localized: "Cover Art"),
                    subtitle: plan.candidate.musicBrainzReleaseID != nil ? String(localized: "Cover Art Archive") : nil
                ) {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                                .fill(palette.background)
                                .frame(width: 80, height: 80)

                            if let art = fetchedCoverArt {
                                CoverDataImage(data: art.data, id: art.id, maxPixels: 240)
                                    .frame(width: 80, height: 80)
                                    .clipShape(RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous))
                            } else if isFetchingCoverArt {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "photo")
                                    .foregroundStyle(palette.tertiaryInk)
                            }
                        }
                        .overlay(
                            RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                                .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                        )

                        VStack(alignment: .leading, spacing: 6) {
                            if let art = fetchedCoverArt {
                                Text("\(art.width) × \(art.height) px · \(WorkbenchFormatters.byteCount(Int64(art.data.count)))")
                                    .font(.caption.monospacedDigit())
                                Toggle(
                                    "Embed cover art into files",
                                    isOn: isLibraryOnly ? .constant(false) : $includeCoverArt
                                )
                                .toggleStyle(.checkbox)
                                .font(.caption)
                                .disabled(isLibraryOnly)
                                .help(isLibraryOnly ? "Turn on Safe Tag Writing in Settings ▸ General" : "Embed cover art into files on apply")
                                if isLibraryOnly {
                                    Text("Library Only mode: tags save to library only; cover embedding requires Safe Tag Writing.")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            } else if let msg = coverArtMessage {
                                Text(msg)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("No cover art fetched.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            HStack(spacing: 6) {
                                Button("Fetch Cover") {
                                    Task { await fetchCoverArt(for: plan.candidate) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(isFetchingCoverArt || (plan.candidate.musicBrainzReleaseID == nil && plan.candidate.coverArtURL == nil))

                                if fetchedCoverArt != nil {
                                    Button("Clear") { fetchedCoverArt = nil }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                }
                            }
                        }
                        Spacer()
                    }
                }

                HStack {
                    Spacer()
                    Button {
                        Task { await applySelectedPlan(to: track) }
                    } label: {
                        if isApplying {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Apply Selected")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .disabled(isApplying || (plan.selectedItems.isEmpty && !(!isLibraryOnly && includeCoverArt && fetchedCoverArt != nil)))
                }
            } else {
                Text("Select a candidate on the left to review field changes.")
                    .font(.caption)
                    .foregroundStyle(palette.tertiaryInk)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.background)
                    .overlay(
                        RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                    )
            }
        }
    }

    // MARK: - Actions

    /// The key lives in the Keychain. Earlier versions kept it in preferences, so move it once and remove that copy.
    private func loadAcoustIDKey() {
        guard acoustIDAPIKey.isEmpty else { return }
        let defaults = UserDefaults.standard
        let legacyNames = ["sonokeep.acoustIDAPIKey", "MusicBee.AcoustIDAPIKey"]
        let legacyKey = legacyNames.compactMap { defaults.string(forKey: $0) }.first { !$0.isEmpty }
        savedAcoustIDAPIKey = appState.credentialStore.load(AppState.CredentialKey.acoustIDAPIKey) ?? ""
        acoustIDAPIKey = savedAcoustIDAPIKey.isEmpty ? (legacyKey ?? "") : savedAcoustIDAPIKey
        saveAcoustIDKeyIfChanged()
        // If the Keychain refused the key, leave the old copy so it is not lost.
        guard acoustIDAPIKey == savedAcoustIDAPIKey else { return }
        for name in legacyNames { defaults.removeObject(forKey: name) }
    }

    private func saveAcoustIDKeyIfChanged() {
        let key = acoustIDAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key != savedAcoustIDAPIKey else { return }
        if key.isEmpty {
            appState.credentialStore.delete(AppState.CredentialKey.acoustIDAPIKey)
        } else {
            do {
                try appState.credentialStore.save(AppState.CredentialKey.acoustIDAPIKey, key)
            } catch {
                acoustIDNote = String(localized: "The AcoustID key could not be saved. \(error.plainText)")
                return
            }
        }
        savedAcoustIDAPIKey = key
        acoustIDAPIKey = key
    }

    private func syncQueryFieldsFromActiveTrack() {
        guard let track = activeTrack else { return }
        queryTitle = track.displayTitle
        queryArtist = track.primaryArtist
        queryAlbum = track.album
        queryISRC = track.isrc ?? ""
    }

    private func startLookup(for track: Track) {
        lookupTask?.cancel()
        lookupTask = Task {
            await runLookup(for: track)
        }
    }

    private func runLookup(for track: Track) async {
        isLookingUp = true
        lookupError = nil
        acoustIDNote = nil
        candidates = []
        selectedCandidateID = nil
        diffPlan = nil
        fetchedCoverArt = nil
        coverArtMessage = nil
        defer {
            // Stopped by a newer search, this one says nothing about it.
            if !Task.isCancelled {
                isLookingUp = false
                lookupTask = nil
            }
        }

        let token = appState.preferences.discogsPersonalToken.isEmpty ? nil : appState.preferences.discogsPersonalToken
        saveAcoustIDKeyIfChanged()
        let key = acoustIDAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)

        var queryTrack = track
        if useManualQuery {
            queryTrack.title = queryTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedArtist = queryArtist.trimmingCharacters(in: .whitespacesAndNewlines)
            queryTrack.artists = trimmedArtist.isEmpty ? [] : [trimmedArtist]
            queryTrack.album = queryAlbum.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedISRC = queryISRC.trimmingCharacters(in: .whitespacesAndNewlines)
            queryTrack.isrc = trimmedISRC.isEmpty ? nil : trimmedISRC
        }

        // CRITICAL BUG #8 FIX:
        // NEVER POST the proprietary "mbaf1:..." spectral hash to AcoustID's web API!
        // Only invoke lookupAcoustID when genuine Chromaprint (fpcalc CLI) succeeds.
        var chromaprintResult: (duration: Int, fingerprint: String)? = nil
        #if !MAC_APP_STORE
        if useAcoustID {
            if let fpcalcURL = ExternalToolLocator.fpcalcURL {
                if key.isEmpty {
                    acoustIDNote = String(localized: "Enter an AcoustID API key to enable fingerprint lookup.")
                } else if !track.isOffline {
                    chromaprintResult = await Self.computeChromaprintViaFpcalc(
                        filePath: track.filePath,
                        fpcalcURL: fpcalcURL
                    )
                    if chromaprintResult == nil {
                        acoustIDNote = String(localized: "Could not generate an acoustic fingerprint for this file.")
                    }
                }
            } else {
                acoustIDNote = String(localized: "AcoustID skipped because the Chromaprint helper is not installed.")
            }
        }
        #endif

        do {
            let ranked = try await appState.autoTagMatcher.lookUp(
                queryTrack,
                for: track,
                useMusicBrainz: useMusicBrainz,
                useDiscogs: useDiscogs && token != nil,
                chromaprint: chromaprintResult.map { ($0.fingerprint, $0.duration) },
                acoustIDAPIKey: key,
                discogsToken: token
            )
            guard !Task.isCancelled else { return }
            candidates = ranked
            if let top = ranked.first {
                selectCandidate(top)
            } else {
                lookupError = String(localized: "No candidates returned. Refine the manual query or enable additional sources.")
            }
        } catch {
            guard !Task.isCancelled else { return }
            lookupError = UserFacingErrorFormatter.format(error, fallback: String(localized: "Couldn't look up this track. Try again."))
        }
    }

    private nonisolated static func computeChromaprintViaFpcalc(
        filePath: String,
        fpcalcURL: URL
    ) async -> (duration: Int, fingerprint: String)? {
        #if MAC_APP_STORE
        return nil
        #else
        await Task.detached(priority: .userInitiated) {
            struct FpcalcJSON: Decodable {
                let duration: Double
                let fingerprint: String
            }

            func run(_ args: [String]) -> (Int32, Data)? {
                let process = Process()
                process.executableURL = fpcalcURL
                process.arguments = args
                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = outPipe
                process.standardError = errPipe
                do {
                    try process.run()
                } catch {
                    return nil
                }
                var outData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    _ = errPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                process.waitUntilExit()
                group.wait()
                return (process.terminationStatus, outData)
            }

            // Preferred: fpcalc -json <path> (returns compressed base64 Chromaprint directly)
            if let (code, data) = run(["-json", filePath]), code == 0,
               let parsed = try? JSONDecoder().decode(FpcalcJSON.self, from: data),
               !parsed.fingerprint.isEmpty, parsed.duration > 0 {
                return (Int(clamped: parsed.duration.rounded()), parsed.fingerprint)
            }

            // Fallback: plain `fpcalc <path>` (without -raw)
            if let (code, data) = run([filePath]), code == 0 {
                let text = String(decoding: data, as: UTF8.self)
                var dur: Int?
                var fp: String?
                for line in text.components(separatedBy: .newlines) {
                    if line.hasPrefix("DURATION=") {
                        dur = Int(Double(line.dropFirst("DURATION=".count))?.rounded() ?? 0)
                    } else if line.hasPrefix("FINGERPRINT=") {
                        fp = String(line.dropFirst("FINGERPRINT=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                if let dur, dur > 0, let fp, !fp.isEmpty {
                    return (dur, fp)
                }
            }

            return nil
        }.value
        #endif
    }

    /// Another candidate, or the tags just written, can leave fewer differences than there are rows on the page.
    static func isChosen(_ row: Int, in items: [SelectableTagDiffItem]?) -> Bool {
        guard let items, items.indices.contains(row) else { return false }
        return items[row].isSelected
    }

    private func selectCandidate(_ scored: ScoredAutoTagCandidate) {
        selectedCandidateID = scored.id
        fetchedCoverArt = nil
        coverArtMessage = nil
        if let track = activeTrack {
            diffPlan = appState.autoTagMatcher.buildDiffPlan(for: track, candidate: scored.candidate)
        }
    }

    private func fetchCoverArt(for candidate: AutoTagCandidate) async {
        isFetchingCoverArt = true
        coverArtMessage = nil
        defer { isFetchingCoverArt = false }
        /// Another album can be chosen while the picture is on its way. It would get the cover of this one.
        func isStillChosen() -> Bool { selectedCandidateID == candidate.id }

        do {
            let art = try await appState.coverArtClient.frontCover(
                releaseMBID: candidate.musicBrainzReleaseID, otherwise: candidate.coverArtURL.flatMap(URL.init(string:))
            )
            guard isStillChosen() else { return }
            fetchedCoverArt = art
            if art == nil { coverArtMessage = String(localized: "No cover art found for this release.") }
        } catch {
            guard isStillChosen() else { return }
            coverArtMessage = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not download cover art."))
        }
    }

    private func applySelectedPlan(to track: Track) async {
        guard let plan = diffPlan else { return }
        isApplying = true
        defer { isApplying = false }

        var updated = plan.applySelected(to: track)
        var artworkEdits: [UUID: EmbeddedArtworkEdit] = [:]

        if !isLibraryOnly, includeCoverArt, var art = fetchedCoverArt {
            art.kind = .frontCover
            if let info = ArtworkManager.inspectImage(art.data) {
                updated.artworkHash = info.sha256
                updated.artworkWidth = info.width
                updated.artworkHeight = info.height
                updated.hasFrontCover = true
                try? await appState.database.saveArtwork(
                    hash: info.sha256,
                    mimeType: info.mimeType,
                    width: info.width,
                    height: info.height,
                    data: art.data
                )
                appState.artworkCache.store(hash: info.sha256, data: art.data)
            }
            artworkEdits[updated.id] = .replace(art)
        }

        let candidate = plan.candidate
        let updatedID = updated.id
        _ = await appState.requestTagEditCommit(
            updatedTracks: [updated],
            operationName: String(localized: "Auto-Tag from \(candidate.sourceName)"),
            artworkEdits: artworkEdits
        ) { ok in
            if ok, let refreshed = appState.tracksByID[updatedID] ?? appState.resolvedTrackCache[updatedID] {
                diffPlan = appState.autoTagMatcher.buildDiffPlan(for: refreshed, candidate: candidate)
            }
        }
    }
}
