import SonoKeepCore
import SwiftUI

private struct MobileSleeveCorner: ViewModifier {
    let store: MobileLibraryStore?
    let album: GroupedAlbum?
    /// On a thumbnail the full-size badge would hide most of the cover.
    let compact: Bool
    /// The page shows the sleeve, because the cover may be built anew while it is open.
    let onOpen: (GroupedAlbum) -> Void

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottomTrailing) {
            if let album, store != nil {
                Button {
                    onOpen(album)
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(compact ? .system(size: 10, weight: .semibold) : .body.weight(.medium))
                        .foregroundStyle(.primary)
                        .dynamicTypeSize(...DynamicTypeSize.large) // the arrows stay inside their circle
                        .frame(width: compact ? 18 : 32, height: compact ? 18 : 32)
                        .background(.regularMaterial, in: Circle())
                        .padding(compact ? 2 : 0)
                        .frame(width: 44, height: 44, alignment: compact ? .bottomTrailing : .center)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Reverse Sleeve")
            }
        }
    }
}

extension View {
    func mobileSleeveCorner(
        album: GroupedAlbum?, store: MobileLibraryStore?, compact: Bool = false,
        onOpen: @escaping (GroupedAlbum) -> Void
    ) -> some View {
        modifier(MobileSleeveCorner(store: store, album: album, compact: compact, onOpen: onOpen))
    }

    func mobileSleeveCorner(
        track: Track?, store: MobileLibraryStore?, compact: Bool = false,
        onOpen: @escaping (GroupedAlbum) -> Void
    ) -> some View {
        mobileSleeveCorner(
            album: track.flatMap { store?.album(containing: $0.id) }, store: store, compact: compact, onOpen: onOpen
        )
    }

    /// The sleeve a page opened from its cover. It stays when the page is laid out anew.
    func reverseSleeveSheet(_ album: Binding<GroupedAlbum?>, store: MobileLibraryStore?) -> some View {
        sheet(item: album) { shown in
            if let store {
                MobileReverseSleeveView(album: shown, store: store)
                    .mobileSheetTheme()
            }
        }
    }
}

/// Both sides remain mounted so that turning the sleeve preserves the reader's position.
private struct SleeveRotation: AnimatableModifier {
    var angle: Double
    let reverse: Bool
    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        content
            .opacity((angle >= 90) == reverse ? 1 : 0)
            .rotation3DEffect(.degrees(angle - (reverse ? 180 : 0)), axis: (0, 1, 0), perspective: 0.38)
            .shadow(color: .black.opacity(0.12), radius: 0, x: 4 * sin(angle * .pi / 180))
    }
}

struct MobileReverseSleeveView: View {
    let album: GroupedAlbum
    @ObservedObject var store: MobileLibraryStore
    @Environment(\.mobileStudio) private var studio
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var document: AlbumLinerDocument?
    @State private var turned = false
    @State private var editions = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color.clear.aspectRatio(1, contentMode: .fit)
                    .overlay {
                        MobileArtworkImage(artworkHash: album.artworkHash, trackFilePath: album.artworkFallbackFilePath,
                                           size: 480, cornerRadius: 0, cache: store.artworkCache,
                                           accessibilityLabelText: album.title.shownName, showsBorder: false)
                    }
                    .clipped()
                    .frame(maxWidth: 580)
                    .modifier(SleeveRotation(angle: turned ? 180 : 0, reverse: false))
                    .accessibilityHidden(turned)
                Group {
                    if let document {
                        MobileLinerPaper(document: document, style: studio.value.look.linerTreatment,
                                         showEditions: { editions = true }) { row in
                            let tracks = document.discs.flatMap(\.tracks).map(\.track)
                            if let index = tracks.firstIndex(where: { $0.id == row.id }) {
                                store.play(tracks: tracks, startingAt: index)
                            }
                        }
                    } else {
                        ProgressView()
                    }
                }
                .modifier(SleeveRotation(angle: turned ? 180 : 0, reverse: true))
                .allowsHitTesting(turned)
                .accessibilityHidden(!turned)
            }
            .musicHost()
            .navigationTitle(turned ? Text("Reverse Sleeve") : Text(album.title.shownName))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: flip) {
                        Image(systemName: "arrow.triangle.2.circlepath").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(turned ? Text("Front Cover") : Text("Reverse Sleeve"))
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .sheet(isPresented: $editions) {
                if let document {
                    MobileLocalVersions(items: document.localVersions)
                        .mobileSheetTheme()
                }
            }
            .task(id: store.searchIndexVersion) {
                let current = store.album(by: album.id) ?? album
                let library = store.tracks
                let result = await Task.detached(priority: .userInitiated) {
                    AlbumLinerDocument.build(albumTitle: current.title, albumArtist: current.albumArtist,
                                             tracks: current.tracks, allLibraryTracks: library)
                }.value
                guard !Task.isCancelled else { return }
                let firstLoad = document == nil
                document = result
                if firstLoad && !turned { flip() }
            }
        }
    }

    private func flip() {
        withAnimation(reduceMotion ? nil : .timingCurve(0.65, 0, 0.35, 1, duration: 0.42)) {
            turned.toggle()
        }
    }
}

struct MobileLinerPaper: View {
    @Environment(\.musicWorkspace) private var music
    let document: AlbumLinerDocument
    let style: StudioLinerTreatment
    let showEditions: (() -> Void)?
    let play: ((AlbumLinerTrack) -> Void)?
    @Environment(\.displayScale) private var scale
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .title) private var phoneTitle: CGFloat = 24
    @ScaledMetric(relativeTo: .title) private var padTitle: CGFloat = 30

    private var wide: Bool { sizeClass == .regular }
    private var swiss: Bool { style == .swissCatalogue }
    private var paper: Color {
        switch style {
        case .standard: return Color(uiColor: .systemBackground)
        case .archivePaper: return StudioSRGB(hex: "#F5F1E7")?.color ?? .white
        case .carbonPrint: return StudioSRGB(hex: "#191B1B")?.color ?? .black
        case .swissCatalogue: return .white
        }
    }
    private var ink: Color {
        switch style {
        case .standard: return .primary
        case .archivePaper, .swissCatalogue: return StudioSRGB(hex: "#20211F")?.color ?? .black
        case .carbonPrint: return StudioSRGB(hex: "#F5F1E7")?.color ?? .white
        }
    }
    private var rule: some View { Rectangle().fill(ink).frame(height: 1 / scale) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                let shared = document.sharedCredits
                let imprint = Self.imprint(shared)
                if !imprint.isEmpty {
                    Text(imprint).font(.caption2.monospaced().weight(.semibold)).tracking(1.1)
                }
                Text(document.albumArtist.shownName).font(.callout.weight(.medium))
                Text(document.albumTitle.shownName)
                    .font(.system(size: wide ? padTitle : phoneTitle, weight: .semibold, design: swiss ? .default : .serif))
                    .accessibilityAddTraits(.isHeader)
                if document.localVersions.count > 1, let showEditions {
                    Button(action: showEditions) {
                        Label("Editions", systemImage: "square.stack").frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                ForEach(document.discs) { disc in
                    rule
                    if let number = disc.discNumber, number > 0 {
                        Text("Disc \(number)").font(.caption.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    }
                    ForEach(disc.tracks) { row in
                        VStack(alignment: .leading, spacing: 4) {
                            if let play {
                                Button { play(row) } label: { trackRow(row) }
                                    .buttonStyle(.plain)
                                    .accessibilityHint("Play")
                            } else {
                                trackRow(row)
                            }
                            if hasCredits(row.exceptionCredits) {
                                credits(row.exceptionCredits, contextTrack: row.track)
                                    .padding(.leading, type.isAccessibilitySize ? 0 : 36)
                            }
                        }
                    }
                }
                rule
                credits(shared, contextTrack: document.discs.first?.tracks.first?.track)
                SleeveColophon(value: document.colophon)
            }
            .frame(maxWidth: 580)
            .padding(wide ? 28 : 18)
            .frame(maxWidth: .infinity)
        }
        .fontDesign(style == .archivePaper ? .serif : style == .carbonPrint ? .monospaced : .default)
        .foregroundStyle(ink).background(paper)
    }

    private static func imprint(_ value: AlbumLinerCredits) -> String {
        [value.recordLabel, value.catalogNumber, value.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
    }

    private func hasCredits(_ value: AlbumLinerCredits) -> Bool {
        !value.composers.isEmpty
            || !value.conductors.isEmpty
            || !value.performers.isEmpty
            || (value.orchestra?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
    }

    private func credits(_ value: AlbumLinerCredits, contextTrack: Track?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            credit("Composers", value.composers, contextTrack: contextTrack, kind: .contributor)
            credit("Conductors", value.conductors, contextTrack: contextTrack, kind: .contributor)
            credit("Performers", value.performers, contextTrack: contextTrack, kind: .contributor)
            if let orchestra = value.orchestra {
                let normalizedOrchestra = orchestra.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let alreadyInPerformers = value.performers.contains {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedOrchestra
                }
                if !alreadyInPerformers {
                    credit("Orchestra", [orchestra], contextTrack: contextTrack, kind: .orchestra)
                }
            }
        }.font(.footnote).lineSpacing(3)
    }

    @ViewBuilder
    private func credit(
        _ role: LocalizedStringKey,
        _ names: [String],
        contextTrack: Track?,
        kind: CreditEntityKind
    ) -> some View {
        if !names.isEmpty {
            if music != nil {
                Text(role).bold()
                ForEach(names, id: \.self) { name in
                    MusicEntry(
                        surface: .lines,
                        track: contextTrack,
                        credit: CreditID(kind: kind, displayName: name),
                        title: name
                    )
                    .underline()
                }
            } else {
                Text(role).bold() + Text(verbatim: "  " + names.joined(separator: ", "))
            }
        }
    }

    private func trackRow(_ row: AlbumLinerTrack) -> some View {
        let track = row.track
        let stacked = type.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                             : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6))
        return layout {
            if let number = track.trackNumber ?? track.cueTrackNumber {
                Text(String(number)).monospacedDigit().frame(minWidth: 30, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(track.displayTitle)
                if !track.artistDisplay.isEmpty && track.artistDisplay != document.albumArtist {
                    Text(track.artistDisplay).font(.footnote)
                }
                let imprint = Self.imprint(row.exceptionCredits)
                if !imprint.isEmpty { Text(imprint).font(.caption) }
                if let spec = row.specBadge, !spec.displayName.isEmpty {
                    Text(spec.displayName).font(.caption2.monospaced())
                }
                if row.spectralVerdict.isSuspect {
                    Text(row.spectralVerdict.sleeveDescription).font(.caption2.monospaced())
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if track.effectiveDurationSeconds > 0 {
                Text(MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds))
                    .monospacedDigit().frame(minWidth: 54, alignment: .trailing)
            }
        }.font(.subheadline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
    }
}

private extension SpectralVerdict {
    var sleeveDescription: String {
        switch self {
        case .unscanned: return String(localized: "Unscanned")
        case .fakeHiRes: return String(localized: "Possibly upsampled")
        case .fakeLossless: return String(localized: "Possibly lossy source")
        case .upsampled44to48: return String(localized: "Possibly upsampled")
        case .inconclusive: return String(localized: "Inconclusive")
        case .verifiedHiRes: return String(localized: "Hi-res content found")
        case .verifiedLossless: return String(localized: "No sign of lossy encoding")
        case .lossy: return String(localized: "Lossy")
        }
    }
}

private struct SleeveColophon: View {
    let value: AlbumLinerColophon
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            let duration = MobileLibraryFormatting.trackDuration(value.totalDurationSeconds)
            Text("Tracks · \(value.trackCount) · \(duration)")
            if let spec = value.unifiedSpec, !spec.displayName.isEmpty { Text(spec.displayName) }
            if let dr = value.averageDR14 {
                Text(shownNumber("DR14 %.1f · %d/%d", dr, value.analyzedDRCount, value.trackCount))
            }
            ForEach(SpectralVerdict.allCases, id: \.self) { verdict in
                if let count = value.verdictCounts[verdict] {
                    let name = verdict.sleeveDescription
                    Text("\(name) · \(count)/\(value.trackCount)")
                }
            }
        }.font(.caption2.monospaced())
    }
}

private struct MobileLocalVersions: View {
    let items: [AlbumEditionComparisonItem]
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List(items) { item in
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.title).font(.headline)
                    if let tag = item.editionQualifier { Text(tag).font(.subheadline) }
                    let imprint = [item.year.map(String.init), item.recordLabel, item.catalogNumber].compactMap { $0 }
                    if !imprint.isEmpty { Text(imprint.joined(separator: " · ")).font(.footnote) }
                    if item.colophon.unifiedSpec == nil {
                        let spec = [item.formatLabel, item.sampleRateHz > 0 ? "\(item.sampleRateHz) Hz" : "",
                                    item.bitDepth > 0 ? "\(item.bitDepth)-bit" : ""]
                        Text(spec.filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption.monospaced())
                    }
                    SleeveColophon(value: item.colophon)
                }.padding(.vertical, 8)
            }
            .navigationTitle("Local versions")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
