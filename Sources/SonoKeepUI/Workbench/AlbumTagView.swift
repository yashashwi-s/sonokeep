import SwiftUI
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepIntegrations

/// Auto-Tag for whole albums: the albums at the left, and at the right the old and the new values of every song.
struct AlbumTagView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @StateObject private var session: AlbumTagSession
    @State private var isTypingNames = false
    @State private var typedAlbum = ""
    @State private var typedArtist = ""

    private let songs: [Track]

    init(songs: [Track], musicBrainzClient: MusicBrainzClient, coverClient: CoverArtArchiveClient) {
        self.songs = songs
        _session = StateObject(wrappedValue: AlbumTagSession(musicBrainzClient: musicBrainzClient, coverClient: coverClient))
    }

    /// Changes with the songs, but not with their order, which new tags can change. A large library is only counted.
    private var selection: [Int] { [songs.count, songs.count > 5_000 ? 0 : songs.reduce(0) { $0 ^ $1.id.hashValue }] }

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                VStack(spacing: 10) {
                    searchCard
                    albumList
                }
                .padding(12)
                .frame(minWidth: 230, idealWidth: 320, maxHeight: .infinity, alignment: .top)

                Group {
                    if let album = session.shown { page(for: album) } else { Color.clear }
                }
                .frame(minWidth: 240, idealWidth: 480, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            Divider()
            footer
        }
        .task(id: selection) { await session.load(songs) }
        .onDisappear { session.cancel() }
        .onChange(of: session.shownID) { _, _ in takeNames() }
        .onChange(of: session.albums.count) { _, _ in takeNames() }
    }

    private func takeNames() {
        isTypingNames = false
        (typedAlbum, typedArtist) = (session.shown?.group.album ?? "", session.shown?.group.artist ?? "")
    }

    // MARK: - Search

    private var searchCard: some View {
        WorkbenchCard(title: "MusicBrainz", subtitle: countText(session.albums.count, "album")) {
            VStack(alignment: .leading, spacing: 8) {
                if session.isLookingUp {
                    ProgressView(value: Double(session.searched), total: Double(max(1, session.toSearch)))
                    HStack(spacing: 8) {
                        Text(verbatim: "\(session.searched.formatted())/\(session.toSearch.formatted())")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                        Spacer()
                        Button("Cancel") { session.cancel() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                } else {
                    Text("Finds the release that fits all songs of an album. Nothing is written until you apply it.")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                    if session.expectedSeconds > 60 {
                        Text("MusicBrainz allows one request a second. This takes about \(shortTimeText(session.expectedSeconds)).")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button("Search") { session.search() }
                        .prominentButton()
                        .controlSize(.small)
                        .disabled(session.open == 0 || session.isApplying)
                }
                if let note = session.note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(palette.criticalTextColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - Albums

    private var albumList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(session.albums) { album in
                    row(for: album)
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
        .frame(maxHeight: .infinity)
    }

    private func name(of album: AlbumTagSession.Album) -> String {
        album.group.album.isEmpty ? String(localized: "No Album") : album.group.album
    }

    private func row(for album: AlbumTagSession.Album) -> some View {
        let isShown = session.shownID == album.id
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Toggle("Include \(name(of: album))", isOn: Binding(
                get: { album.isTicked && !album.changedSongs.isEmpty },
                set: { isOn in session.edit(album.id) { $0.isTicked = isOn } }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(album.changedSongs.isEmpty)

            Button { session.shownID = album.id } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(name(of: album))
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Text(verbatim: "\(album.group.artist.isEmpty ? "" : album.group.artist + " · ")\(countText(album.group.tracks.count, "song"))")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                    status(of: album)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isShown ? .isSelected : [])
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(isShown ? palette.accentSoftFill : Color.clear)
    }

    @ViewBuilder
    private func status(of album: AlbumTagSession.Album) -> some View {
        switch album.state {
        case .waiting:
            EmptyView()
        case .looking:
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text("Searching…")
            }
            .font(.caption2)
            .foregroundStyle(palette.secondaryInk)
        case .nothingFound:
            Text("No release fits").font(.caption2).foregroundStyle(palette.secondaryInk)
        case .failed(let reason):
            Text(reason).font(.caption2).foregroundStyle(palette.criticalTextColor).lineLimit(3)
        case .applied:
            Label("Saved", systemImage: "checkmark").font(.caption2).foregroundStyle(palette.secondaryInk)
        case .found:
            if let fit = album.fit { ConfidenceScoreBar(score: fit.score) }
        }
    }

    // MARK: - One album

    private func page(for album: AlbumTagSession.Album) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                releaseCard(for: album)
                if let plan = album.plan {
                    coverCard(for: album)
                    let shared = plan.sharedFields
                    if !shared.isEmpty { sharedCard(shared, of: album.id) }
                    Text("Songs")
                        .textCase(.uppercase)
                        .font(SKTokens.captionFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.secondaryInk)
                    let sharedIDs = Set(shared.map(\.id))
                    ForEach(plan.songs) { song in
                        songCard(song, sharedIDs: sharedIDs, place: album.fit?.places[song.id], release: plan.release, albumID: album.id)
                    }
                }
            }
            .padding(12)
        }
    }

    private func releaseCard(for album: AlbumTagSession.Album) -> some View {
        WorkbenchCard(title: name(of: album), subtitle: album.group.artist) {
            VStack(alignment: .leading, spacing: 8) {
                if !album.choices.isEmpty {
                    Picker("Release", selection: Binding(
                        get: { album.chosenID ?? "" },
                        set: { id in Task { await session.choose(id, for: album.id) } }
                    )) {
                        // A famous album has a hundred editions, and the menu would take long to open with all of them.
                        ForEach(album.choices.prefix(40)) { choice in
                            Text(Self.label(for: choice)).tag(choice.id)
                        }
                    }
                    .controlSize(.small)
                    .font(.caption)
                }
                if let fit = album.fit {
                    if !fit.isSure(for: album.group) {
                        Text("Low confidence · review fields")
                            .font(.caption2)
                            .foregroundStyle(palette.criticalTextColor)
                    }
                    if fit.missing > 0 {
                        Text("Not in your selection: \(countText(fit.missing, "song"))")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryInk)
                    }
                } else if album.chosenID != nil, album.state == .found {
                    ProgressView().controlSize(.small)
                }
                if case .failed(let reason) = album.state {
                    Text(reason).font(.caption).foregroundStyle(palette.criticalTextColor)
                }
                DisclosureGroup("Manual Query", isExpanded: $isTypingNames) {
                    HStack(spacing: 6) {
                        TextField("Album", text: $typedAlbum).onSubmit { searchAgain(album) }
                        TextField("Artist", text: $typedArtist).onSubmit { searchAgain(album) }
                        Button("Search") { searchAgain(album) }
                            .buttonStyle(.bordered)
                            .disabled(!canSearchAgain)
                    }
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .padding(.top, 4)
                }
                .font(.caption)
            }
        }
    }

    private var canSearchAgain: Bool {
        !session.isLookingUp && !session.isApplying && !typedAlbum.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func searchAgain(_ album: AlbumTagSession.Album) {
        if canSearchAgain { session.search(album.id, album: typedAlbum, artist: typedArtist) }
    }

    /// "Kind of Blue · Miles Davis · 1959 · US · Columbia CS 8163 · 5 songs": what tells two editions apart.
    static func label(for choice: AlbumTagChoice) -> String {
        let release = choice.summary
        let label = [release.recordLabel, release.catalogNumber].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        let count: String = release.trackCount.map { countText($0, "song") } ?? ""
        let artists: String = release.artists.joined(separator: ", ")
        let parts: [String] = [release.title, artists, release.date ?? "", release.country ?? "", label, count]
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func coverCard(for album: AlbumTagSession.Album) -> some View {
        WorkbenchCard(title: String(localized: "Cover Art"), subtitle: String(localized: "Cover Art Archive")) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                        .fill(palette.background)
                    if let art = album.cover {
                        CoverDataImage(data: art.data, id: art.id, maxPixels: 240)
                            .clipShape(RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous))
                    } else if album.isFetchingCover {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "photo").foregroundStyle(palette.tertiaryInk)
                    }
                }
                .frame(width: 80, height: 80)
                .overlay(
                    RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                )

                VStack(alignment: .leading, spacing: 6) {
                    if let art = album.cover {
                        Text(verbatim: "\(art.width) × \(art.height) px · \(WorkbenchFormatters.byteCount(Int64(art.data.count)))")
                            .font(.caption.monospacedDigit())
                        Toggle("Use this cover", isOn: Binding(
                            get: { album.usesCover }, set: { isOn in session.edit(album.id) { $0.usesCover = isOn } }
                        ))
                        if album.songsWithoutCover < album.group.tracks.count {
                            Toggle("Also for songs that already have a cover", isOn: Binding(
                                get: { album.replacesCovers }, set: { isOn in session.edit(album.id) { $0.replacesCovers = isOn } }
                            ))
                            .disabled(!album.usesCover)
                        }
                    } else {
                        if let note = album.coverNote {
                            Text(note).foregroundStyle(palette.secondaryInk)
                        } else if album.songsWithoutCover == 0 {
                            Text("All songs have a cover.").foregroundStyle(palette.secondaryInk)
                        }
                        Button("Fetch Cover") { Task { await session.fetchCover(of: album.id) } }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(album.isFetchingCover)
                    }
                }
                .toggleStyle(.checkbox)
                .font(.caption)
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Old and new

    private func sharedCard(_ fields: [AlbumTagPlan.SharedField], of albumID: UUID) -> some View {
        WorkbenchCard(title: String(localized: "All Songs")) {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Color.clear.frame(width: 18, height: 1)
                    Text("Field").frame(width: 96, alignment: .leading)
                    Text("Current").frame(maxWidth: .infinity, alignment: .leading)
                    Text("New Value").frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(palette.secondaryInk)
                .padding(.horizontal, 6)
                ForEach(fields) { field in
                    let old = field.oldValues.map { $0.isEmpty ? String(localized: "(empty)") : $0 }.joined(separator: " / ")
                    AlbumTagFieldRow(
                        field: field.field, customKey: field.customKey, old: old, new: field.newValue, isSelected: field.isSelected,
                        select: { isOn in session.edit(albumID) { $0.plan?.setShared(field.field, customKey: field.customKey, selected: isOn) } },
                        write: { text in session.edit(albumID) { $0.plan?.setShared(field.field, customKey: field.customKey, value: text) } }
                    )
                }
            }
        }
    }

    private func songCard(
        _ song: AlbumSongPlan, sharedIDs: Set<String>, place: Int?, release: MusicBrainzReleaseDetail, albumID: UUID
    ) -> some View {
        let track = song.track
        let found = place.flatMap { release.tracks.indices.contains($0) ? release.tracks[$0] : nil }
        let known: [Double] = [track.effectiveDurationSeconds, found?.durationSeconds ?? 0].filter { $0 > 0 }
        let lengths: String = known.map { WorkbenchFormatters.duration($0) }.joined(separator: " → ")
        let title: String = (track.trackNumber.map { "\($0). " } ?? "") + track.displayTitle
        let items = (song.changes?.items ?? []).filter { !sharedIDs.contains("\($0.entry.field.rawValue)-\($0.entry.customKey ?? "")") }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Toggle("Include \(track.displayTitle)", isOn: Binding(
                    get: { song.isIncluded }, set: { isOn in session.edit(albumID) { $0.plan?.setIncluded(isOn, song: song.id) } }
                ))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(song.changes == nil)
                Text(verbatim: title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .help(track.filePath)
                Spacer(minLength: 6)
                // The lengths side by side: the best sign that it is the same recording.
                Text(verbatim: lengths)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize()
            }
            if song.changes == nil {
                Text("Not on this release. It stays as it is.")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryInk)
                    .padding(.leading, 24)
            } else {
                ForEach(items) { item in
                    AlbumTagFieldRow(
                        field: item.entry.field, customKey: item.entry.customKey,
                        old: item.entry.oldValue.isEmpty ? String(localized: "(empty)") : item.entry.oldValue,
                        new: item.entry.newValue, isSelected: item.isSelected,
                        select: { isOn in session.edit(albumID) { $0.plan?.set(item.entry.field, customKey: item.entry.customKey, ofSong: song.id, selected: isOn) } },
                        write: { text in session.edit(albumID) { $0.plan?.set(item.entry.field, customKey: item.entry.customKey, ofSong: song.id, value: text) } }
                    )
                }
                .disabled(!song.isIncluded)
                .opacity(song.isIncluded ? 1 : 0.5)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous).fill(palette.surface))
    }

    // MARK: - Writing

    private var footer: some View {
        let ticked = session.ticked
        let songCount = ticked.reduce(0) { $0 + $1.changedSongs.count }
        return HStack(spacing: 10) {
            Spacer()
            if songCount > 0 {
                Text(verbatim: "\(countText(ticked.count, "album")) · \(countText(songCount, "song"))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
            }
            Button {
                Task { await session.apply(using: appState) }
            } label: {
                if session.isApplying { ProgressView().controlSize(.small) } else { Text("Apply Selected") }
            }
            .prominentButton()
            .controlSize(.small)
            .disabled(songCount == 0 || session.isApplying || session.isLookingUp)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// One field: whether it is written, the value it has, and the new one, which can be corrected.
private struct AlbumTagFieldRow: View {
    @Environment(\.skPalette) private var palette
    let field: TagField
    let customKey: String?
    let old: String
    let new: String
    let isSelected: Bool
    let select: (Bool) -> Void
    let write: (String) -> Void

    var body: some View {
        let name = field == .custom ? (customKey ?? String(localized: "Custom")) : field.displayLabel
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Toggle("Apply \(name) change", isOn: Binding(get: { isSelected }, set: select))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .frame(width: 18)
            Text(name)
                .font(.caption)
                .foregroundStyle(palette.secondaryInk)
                .lineLimit(1)
                .help(name)
                .frame(width: 96, alignment: .leading)
            Text(old)
                .font(.caption)
                .foregroundStyle(palette.secondaryInk)
                .strikethrough(isSelected)
                .lineLimit(2)
                .help(old)
                .frame(maxWidth: .infinity, alignment: .leading)
            TextField(name, text: Binding(get: { new }, set: { if $0 != new { write($0) } }))
                .textFieldStyle(.plain)
                .labelsHidden()
                .font(.caption)
                .foregroundStyle(isSelected ? palette.ink : palette.tertiaryInk)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
    }
}
