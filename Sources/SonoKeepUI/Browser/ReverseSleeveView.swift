import AppKit
import SwiftUI
import SonoKeepCore

/// The small cover stays in the grid so closing the print returns to the same focus and scroll anchor.
struct ReverseSleeveButton: View {
    @EnvironmentObject private var appState: AppState
    let album: AlbumSummaryCardModel
    let tracks: [Track]
    @State private var presented = false

    init(album: AlbumSummaryCardModel, tracks: [Track]) {
        self.album = album
        self.tracks = tracks
    }

    init(track: Track) {
        album = AlbumSummaryCardModel(album: track.album, albumArtist: AlbumGrouper.resolvedAlbumArtist(for: track),
                                      artworkHash: track.artworkHash, representativeTrackID: track.id)
        tracks = [track]
    }

    var body: some View {
        Button { presented = true } label: {
            Label("Reverse Sleeve", systemImage: "arrow.triangle.2.circlepath")
                .labelStyle(.iconOnly).font(.system(size: 12, weight: .semibold))
                .frame(width: 26, height: 26).foregroundStyle(.primary)
                .background(.regularMaterial, in: Circle())
        }
        .buttonStyle(.plain).help("Reverse Sleeve").padding(5)
        .sheet(isPresented: $presented) {
            ReverseSleeveSheet(album: album, tracks: tracks)
                .skThemedPresentation(appState: appState)
        }
    }
}

struct ReverseSleeveFlipContainer<Front: View, Back: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let reversed: Bool
    @ViewBuilder var front: () -> Front
    @ViewBuilder var back: () -> Back

    var body: some View {
        let degrees = reversed ? 180.0 : 0.0
        ZStack {
            front().modifier(SleeveRotation(degrees: degrees, back: false, instant: reduceMotion))
                .accessibilityHidden(reversed).allowsHitTesting(!reversed)
            back().modifier(SleeveRotation(degrees: degrees, back: true, instant: reduceMotion))
                .accessibilityHidden(!reversed).allowsHitTesting(reversed)
        }
        .animation(reduceMotion ? nil : .timingCurve(0.65, 0, 0.35, 1, duration: 0.42), value: reversed)
    }
}

private struct SleeveRotation: AnimatableModifier {
    var degrees: Double
    let back: Bool
    let instant: Bool
    var animatableData: Double {
        get { degrees }
        set { degrees = newValue }
    }

    func body(content: Content) -> some View {
        let visible = (degrees >= 90) == back
        let lift = instant ? 0 : sin(degrees * .pi / 180) * 4
        content
            .rotation3DEffect(.degrees(instant ? 0 : degrees - (back ? 180 : 0)),
                              axis: (x: 0, y: 1, z: 0), perspective: 0.38)
            .shadow(color: .black.opacity(0.12), radius: lift, x: lift, y: 0)
            .opacity(visible ? 1 : 0)
    }
}

struct ReverseSleeveSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    let album: AlbumSummaryCardModel
    var tracks: [Track] = []
    @State private var document: AlbumLinerDocument?
    @State private var reversed = false
    @State private var loaded = false

    var body: some View {
        let side = min(480, max(300, (NSScreen.main?.visibleFrame.height ?? 700) - 160))
        VStack(spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    flipAndGatefoldButtons
                    Spacer(minLength: 8)
                    if reversed {
                        ListeningRoomPicker(title: "Reverse Sleeve Print Style", key: \.linerTreatment)
                            .labelsHidden().frame(maxWidth: 205, alignment: .leading)
                    }
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        flipAndGatefoldButtons
                        Spacer(minLength: 8)
                        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                    }
                    if reversed {
                        ListeningRoomPicker(title: "Reverse Sleeve Print Style", key: \.linerTreatment)
                            .labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .controlSize(.small)
            ReverseSleeveFlipContainer(reversed: reversed) {
                CachedArtworkView(hash: album.artworkHash, fallbackPath: tracks.first?.filePath,
                                  size: side, cornerRadius: 0)
                    .accessibilityLabel("\(album.album), \(album.displayArtist)")
            } back: {
                if let document {
                    ReverseSleeveView(document: document, treatment: state.studioAppearance.linerTreatment)
                } else if loaded {
                    Text("No tracks available")
                } else {
                    ProgressView().accessibilityLabel("Reverse Sleeve")
                }
            }
            .frame(width: side, height: side)
        }
        .frame(width: side).padding(16)
        .task {
            await Task.yield()
            reversed = true
            await load()
        }
    }

    @ViewBuilder
    private var flipAndGatefoldButtons: some View {
        Button { reversed.toggle() } label: {
            if reversed {
                Label("Front Cover", systemImage: "arrow.triangle.2.circlepath")
            } else {
                Label("Reverse Sleeve", systemImage: "arrow.triangle.2.circlepath")
            }
        }
        if let track = document?.discs.first?.tracks.first?.track {
            Button(musicText("deck.gatefold", "Gatefold")) {
                dismiss()
                state.openMusic(.rehearsal, track: track, gatefold: true)
            }
        }
    }

    private func load() async {
        var members = tracks
        if members.isEmpty { members = album.trackIDs.compactMap { state.tracksByID[$0] } }
        let artist = album.albumArtist
        let title = album.album
        let titleKey = AlbumGrouper.normalizeGroupingToken(AlbumGrouper.stripDiscSuffix(from: title).baseTitle)
        let artistKey = AlbumGrouper.normalizeGroupingToken(artist)
        let base = CreditsGraphEngine.canonicalBaseAlbumTitle(titleKey)
        var library = state.allTracks
        if state.shouldUseSQLiteAlbumSummaries || library.isEmpty {
            // Always resolve the selected row, even when a missing artist falls back to a display name.
            let selected = await state.fetchTracksForAlbum(album: title, albumArtist: artist)
            if !selected.isEmpty { members = selected }
            // Only hydrate related titles in a virtualized library. Compilation artists may vary by track.
            let compilation = artistKey == "various artists"
            let rows = await state.fetchAlbumSummaries(
                filter: AlbumQueryFilter(artist: compilation ? nil : artist, includeOffline: true),
                search: compilation ? AlbumGrouper.stripDiscSuffix(from: title).baseTitle : nil
            )
            library = members
            for row in rows where AlbumGrouper.normalizeGroupingToken(row.albumArtist) == artistKey {
                guard !Task.isCancelled else { return }
                if row.album == title && !selected.isEmpty { continue }
                let candidate = AlbumGrouper.stripDiscSuffix(from: row.album).baseTitle
                guard CreditsGraphEngine.canonicalBaseAlbumTitle(candidate) == base else { continue }
                library += await state.fetchTracksForAlbum(album: row.album, albumArtist: row.albumArtist)
            }
        }
        guard !Task.isCancelled else { return }
        let result = await Task.detached(priority: .userInitiated) { [members, library] () -> AlbumLinerDocument? in
            var tracks = members
            var seen = Set(members.map(\.id))
            if !titleKey.isEmpty {
                for track in library where !seen.contains(track.id) {
                    guard AlbumGrouper.normalizeGroupingToken(AlbumGrouper.resolvedAlbumArtist(for: track)) == artistKey,
                          AlbumGrouper.normalizeGroupingToken(AlbumGrouper.stripDiscSuffix(from: track.album).baseTitle) == titleKey
                    else { continue }
                    tracks.append(track)
                    seen.insert(track.id)
                }
            }
            guard !tracks.isEmpty else { return nil }
            return AlbumLinerDocument.build(albumTitle: title, albumArtist: artist, tracks: tracks,
                                            allLibraryTracks: library.isEmpty ? tracks : library)
        }.value
        guard !Task.isCancelled else { return }
        document = result
        loaded = true
    }
}

struct ReverseSleeveView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.displayScale) private var scale
    @Environment(\.dismiss) private var dismiss
    @State private var comparing = false
    @State private var playTask: Task<Void, Never>?
    let document: AlbumLinerDocument
    let treatment: StudioLinerTreatment

    private var paper: Color {
        switch treatment {
        case .standard: .white
        case .archivePaper: Color(red: 0.965, green: 0.941, blue: 0.875)
        case .carbonPrint: Color(white: 0.095)
        case .swissCatalogue: Color(white: 0.965)
        }
    }
    private var ink: Color { treatment == .carbonPrint ? Color(white: 0.95) : Color(white: 0.095) }
    private var accent: Color {
        treatment == .swissCatalogue ? Color(red: 0.52, green: 0.12, blue: 0.06) : ink
    }
    private var rule: some View { Rectangle().fill(ink).frame(height: 1 / scale) }
    private var catalogue: Font { .system(size: 11, weight: .semibold, design: .monospaced) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    let credits = document.sharedCredits
                    Text([credits.recordLabel, credits.catalogNumber, credits.year.map(String.init)]
                        .compactMap { $0 }.joined(separator: "   /   "))
                        .font(catalogue).tracking(1.1)
                    Spacer()
                    if document.localVersions.count > 1 {
                        Button { comparing = true } label: {
                            Text("Editions").font(catalogue).underline().foregroundStyle(accent)
                        }.buttonStyle(.plain)
                    }
                }
                rule
                VStack(alignment: .leading, spacing: 4) {
                    Button(GroupedNames.shown(document.albumArtist)) { follow(document.albumArtist) }
                        .buttonStyle(.plain).font(.system(size: 16, weight: .medium)).foregroundStyle(accent)
                    Text(GroupedNames.shown(document.albumTitle))
                        .font(.system(size: 30, weight: .semibold, design: treatment == .swissCatalogue ? .default : .serif))
                        .accessibilityAddTraits(.isHeader)
                }
                ForEach(document.discs) { disc in
                    VStack(alignment: .leading, spacing: 6) {
                        if let number = disc.discNumber, number > 0 {
                            Text("Disc \(number)").font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(accent).accessibilityAddTraits(.isHeader)
                        }
                        rule
                        ForEach(disc.tracks) { row in trackRow(row) }
                    }
                }
                rule
                credits(document.sharedCredits)
                let shared = document.sharedCredits
                let people = Set(shared.composers + shared.conductors + shared.performers).sorted()
                ForEach(people, id: \.self) { person in
                    Button(person) { follow(person) }.buttonStyle(.textLink)
                }
                colophon(document.colophon)
            }
            .padding(28).frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(ink).background(paper)
        .sheet(isPresented: $comparing) { editions }
        .onDisappear {
            playTask?.cancel()
            playTask = nil
        }
    }

    private func follow(_ name: String) {
        guard let track = document.discs.first?.tracks.first?.track else { return }
        dismiss()
        state.openMusic(.lines, track: track, credit: .init(kind: .contributor,displayName: name))
    }

    private func trackRow(_ row: AlbumLinerTrack) -> some View {
        let track = row.track
        return Button {
            let ordered = document.discs.flatMap(\.tracks).map(\.track)
            guard let index = ordered.firstIndex(where: { $0.id == track.id }) else { return }
            playTask?.cancel()
            playTask = Task { @MainActor in
                guard !Task.isCancelled else { return }
                await state.playTracks(ordered, startAt: index)
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text((track.trackNumber ?? track.cueTrackNumber).map(String.init) ?? "")
                    .font(catalogue).frame(width: 30, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.displayTitle).font(.system(size: 15, design: treatment == .archivePaper ? .serif : .default))
                    if track.artistDisplay != document.albumArtist && !track.artistDisplay.isEmpty {
                        Text(track.artistDisplay).font(.system(size: 13, weight: .medium))
                    }
                    credits(row.exceptionCredits, includeImprint: true)
                    if let spec = row.specBadge { Text(spec.displayName).font(catalogue) }
                    if row.spectralVerdict.isSuspect { Text(verdict(row.spectralVerdict)).font(catalogue) }
                }.frame(maxWidth: .infinity, alignment: .leading)
                Text(SonoKeepFormatters.duration(track.effectiveDurationSeconds))
                    .font(.system(size: 13).monospacedDigit()).frame(width: 54, alignment: .trailing)
            }.padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain).multilineTextAlignment(.leading)
        .accessibilityElement(children: .combine).accessibilityHint("Play from this track")
        .help("Play from this track")
    }

    private func credits(_ value: AlbumLinerCredits, includeImprint: Bool = false) -> some View {
        var lines: [String] = []
        if !value.composers.isEmpty { lines.append(String(localized: "Composition") + "  " + value.composers.joined(separator: ", ")) }
        if !value.conductors.isEmpty { lines.append(String(localized: "Conducting") + "  " + value.conductors.joined(separator: ", ")) }
        if !value.performers.isEmpty { lines.append(String(localized: "Performers") + "  " + value.performers.joined(separator: ", ")) }
        if let orchestra = value.orchestra {
            let normalizedOrchestra = orchestra.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let alreadyInPerformers = value.performers.contains {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedOrchestra
            }
            if !alreadyInPerformers {
                lines.append(orchestra)
            }
        }
        if includeImprint {
            let imprint = [value.recordLabel, value.catalogNumber, value.year.map(String.init)].compactMap { $0 }
            if !imprint.isEmpty { lines.append(imprint.joined(separator: " · ")) }
        }
        return Group {
            if !lines.isEmpty {
                Text(lines.joined(separator: "\n")).font(.system(size: 13)).lineSpacing(4)
            }
        }
    }

    private func verdict(_ value: SpectralVerdict) -> String {
        switch value {
        case .unscanned: String(localized: "Unscanned")
        case .fakeHiRes: String(localized: "Suspect Hi-Res")
        case .verifiedLossless: String(localized: "LOSSLESS")
        case .inconclusive: String(localized: "? CHECK")
        case .lossy: String(localized: "LOSSY")
        default: value.badgeLabel()
        }
    }

    private func colophon(_ info: AlbumLinerColophon) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let spec = info.unifiedSpec { Text(spec.displayName) }
            Text("\(countText(info.trackCount, "track")) · \(SonoKeepFormatters.longDuration(info.totalDurationSeconds))" as String)
            if let dr = info.averageDR14 {
                Text(verbatim: shownNumber("DR14 %.1f  ·  %d/%d", dr, info.analyzedDRCount, info.trackCount))
            }
            Text(info.verdictCounts.keys.sorted { $0.severityRank > $1.severityRank }
                .map { "\(verdict($0)) × \(info.verdictCounts[$0] ?? 0)" }.joined(separator: " · "))
        }.font(.system(size: 11, design: .monospaced))
    }

    private var editions: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Local versions").font(.title2.bold())
                Spacer()
                Button("Done") { comparing = false }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(document.localVersions) { item in
                        rule
                        HStack(alignment: .top, spacing: 20) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.title).font(.headline)
                                Text([item.year.map(String.init), item.recordLabel, item.catalogNumber]
                                    .compactMap { $0 }.joined(separator: " · "))
                            }.frame(width: 230, alignment: .leading)
                            colophon(item.colophon)
                        }
                    }
                }
            }
        }.padding(28).frame(width: 600, height: 420).foregroundStyle(ink).background(paper)
    }
}
