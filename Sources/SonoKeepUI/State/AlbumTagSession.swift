import Combine
import Foundation
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepIntegrations

/// Auto-Tag for whole albums: looks for the release of each album, one after the other, and writes what the listener ticked
/// in one step. Looking up changes nothing.
@MainActor
final class AlbumTagSession: ObservableObject {
    enum State: Equatable {
        case waiting, looking, found, nothingFound, applied
        case failed(String)
    }

    struct Album: Identifiable {
        var id: UUID { group.id }
        var group: AlbumTagGroup
        var state: State = .waiting
        var choices: [AlbumTagChoice] = []
        var chosenID: String?
        var plan: AlbumTagPlan?
        var isTicked = false
        var cover: EmbeddedArtwork?
        var isFetchingCover = false
        var coverNote: String?
        var usesCover = true
        /// Covers the songs have are kept unless the listener says otherwise.
        var replacesCovers = false

        var fit: AlbumTagFit? { choices.first { $0.id == chosenID }?.fit }
        var songsWithoutCover: Int { group.tracks.filter { !AlbumTagSession.hasCover($0) }.count }

        /// The songs of the release that get the picture.
        func coverSongs() -> Set<UUID> {
            guard usesCover, cover != nil, let plan else { return [] }
            return Set(plan.songs.filter { $0.isIncluded && (replacesCovers || !AlbumTagSession.hasCover($0.track)) }.map(\.id))
        }

        var changedSongs: Set<UUID> { coverSongs().union(plan?.changedSongs.map(\.id) ?? []) }
    }

    @Published private(set) var albums: [Album] = []
    @Published var shownID: UUID?
    @Published private(set) var isLookingUp = false
    @Published private(set) var isApplying = false
    @Published private(set) var searched = 0
    @Published private(set) var toSearch = 0
    @Published private(set) var note: String?

    private let matcher: AlbumTagMatcher
    private let coverClient: CoverArtArchiveClient
    private(set) var task: Task<Void, Never>?
    /// The songs the albums were made of. An answer for other songs comes too late.
    private var generation = 0
    /// So many times without an answer, one after the other, and the service is down or the Mac is offline.
    private static let failuresUntilPause = 3

    init(musicBrainzClient: MusicBrainzClient, coverClient: CoverArtArchiveClient) {
        matcher = AlbumTagMatcher(client: musicBrainzClient)
        self.coverClient = coverClient
    }

    nonisolated static func hasCover(_ track: Track) -> Bool { track.hasFrontCover || track.artworkHash?.isEmpty == false }

    // MARK: - Albums

    func load(_ tracks: [Track]) async {
        cancel()
        generation += 1
        let own = generation
        let groups = await Task.detached(priority: .userInitiated) { AlbumTagGrouper.groups(of: tracks) }.value
        guard own == generation else { return }
        albums = groups.map { Album(group: $0) }
        shownID = albums.first?.id
        note = nil
    }

    var shown: Album? { albums.first { $0.id == shownID } }

    /// The albums that a search would ask about.
    var open: Int {
        albums.reduce(0) { sum, album in
            if case .failed = album.state { return sum + 1 }
            return sum + (album.state == .waiting ? 1 : 0)
        }
    }

    /// Two to three requests for an album, and MusicBrainz allows one a second.
    var expectedSeconds: Double { Double(open) * 2.5 * MusicBrainzClient.minimumSpacingSeconds }

    func edit(_ id: UUID, _ change: (inout Album) -> Void) {
        guard let index = albums.firstIndex(where: { $0.id == id }) else { return }
        change(&albums[index])
    }

    // MARK: - Looking up

    func search() {
        guard !isLookingUp else { return }
        let waiting = albums.filter {
            if case .failed = $0.state { return true }
            return $0.state == .waiting
        }.map(\.id)
        run(waiting)
    }

    /// Asks again about one album, with the names the listener typed.
    func search(_ id: UUID, album: String, artist: String) {
        cancel()
        edit(id) {
            $0.group.album = album.trimmingCharacters(in: .whitespacesAndNewlines)
            $0.group.artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
            ($0.state, $0.choices, $0.chosenID, $0.plan, $0.isTicked) = (.waiting, [], nil, nil, false)
            // A download that this search interrupts no longer reports back, and no other could start.
            ($0.cover, $0.coverNote, $0.isFetchingCover) = (nil, nil, false)
        }
        run([id])
    }

    func cancel() {
        task?.cancel()
        task = nil
        isLookingUp = false
        for index in albums.indices where albums[index].state == .looking { albums[index].state = .waiting }
    }

    private func run(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        (isLookingUp, searched, toSearch, note) = (true, 0, ids.count, nil)
        task = Task {
            var failures = 0
            for id in ids {
                guard !Task.isCancelled, let group = albums.first(where: { $0.id == id })?.group else { break }
                // An older list would let somebody pick a release that this search then replaces.
                edit(id) { ($0.state, $0.choices, $0.chosenID, $0.plan, $0.isTicked) = (.looking, [], nil, nil, false) }
                do {
                    let choices = try await matcher.choices(for: group)
                    guard !Task.isCancelled else { return }
                    failures = 0
                    edit(id) {
                        $0.choices = choices
                        $0.state = choices.isEmpty ? .nothingFound : .found
                    }
                    if let best = choices.first, let fit = best.fit {
                        show(fit, in: id)
                        edit(id) { $0.isTicked = fit.isSure(for: group) }
                        if fit.isSure(for: group) { await fetchMissingCover(of: id) }
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    failures += 1
                    edit(id) { $0.state = .failed(UserFacingErrorFormatter.format(error, fallback: String(localized: "Couldn't look up this album. Try again."))) }
                }
                guard !Task.isCancelled else { return }
                searched += 1
                if failures == Self.failuresUntilPause, searched < ids.count {
                    note = String(localized: "MusicBrainz did not answer several times in a row, so the search has stopped. Search again later for the other albums.")
                    break
                }
            }
            guard !Task.isCancelled else { return }
            isLookingUp = false
            task = nil
        }
    }

    /// The old and the new values for another release.
    func choose(_ releaseID: String, for id: UUID) async {
        guard let album = albums.first(where: { $0.id == id }), album.chosenID != releaseID || album.plan == nil && album.state != .found else { return }
        edit(id) {
            ($0.chosenID, $0.plan, $0.isTicked, $0.state) = (releaseID, nil, false, .found)
            ($0.cover, $0.coverNote, $0.isFetchingCover) = (nil, nil, false)
        }
        if let fit = album.choices.first(where: { $0.id == releaseID })?.fit {
            show(fit, in: id)
        } else {
            do {
                let fit = try await matcher.fit(ofRelease: releaseID, for: album.group)
                // Another one was picked while this one was on its way.
                guard albums.first(where: { $0.id == id })?.chosenID == releaseID else { return }
                edit(id) { changed in
                    if let place = changed.choices.firstIndex(where: { $0.id == releaseID }) { changed.choices[place].fit = fit }
                    changed.state = .found
                }
                show(fit, in: id)
            } catch {
                guard albums.first(where: { $0.id == id })?.chosenID == releaseID else { return }
                edit(id) { $0.state = .failed(UserFacingErrorFormatter.format(error, fallback: String(localized: "Couldn't look up this album. Try again."))) }
                return
            }
        }
        edit(id) { $0.isTicked = true }
        await fetchMissingCover(of: id)
    }

    private func show(_ fit: AlbumTagFit, in id: UUID) {
        edit(id) {
            $0.chosenID = fit.release.id
            $0.plan = AlbumTagPlan(group: $0.group, fit: fit)
            $0.state = .found
        }
    }

    // MARK: - Covers

    private func fetchMissingCover(of id: UUID) async {
        guard let album = albums.first(where: { $0.id == id }), album.songsWithoutCover > 0 else { return }
        await fetchCover(of: id)
    }

    func fetchCover(of id: UUID) async {
        guard let album = albums.first(where: { $0.id == id }), let release = album.plan?.release, !album.isFetchingCover else { return }
        edit(id) { ($0.isFetchingCover, $0.coverNote) = (true, nil) }
        var found: EmbeddedArtwork?, text: String?
        do {
            found = try await coverClient.frontCover(releaseMBID: release.id, otherwise: release.albumCoverArtURL.flatMap(URL.init(string:)))
            if found == nil { text = String(localized: "No cover art found for this release.") }
        } catch {
            text = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not download cover art."))
        }
        // Another release can be chosen while the picture is on its way. It would get the cover of this one.
        guard albums.first(where: { $0.id == id })?.chosenID == release.id else { return }
        edit(id) {
            $0.isFetchingCover = false
            $0.cover = found
            $0.coverNote = Task.isCancelled ? nil : text
        }
    }

    // MARK: - Writing

    var ticked: [Album] { albums.filter { $0.isTicked && !$0.changedSongs.isEmpty } }

    /// Writes everything that is ticked, in one step that one Undo takes back.
    func apply(using appState: AppState) async {
        let chosen = ticked
        guard !chosen.isEmpty, !isApplying, !isLookingUp else { return }
        isApplying = true
        defer { isApplying = false }

        // What was rated or edited since the search stays: the changes go on top of the songs as they are now.
        let rows = await appState.resolveFullTracks(ids: chosen.flatMap { Array($0.changedSongs) })
        let rowsByID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let mayWriteFiles = appState.preferences.tagWritePolicy == .canWriteTags || appState.shouldPromptForFirstTagEdit
        var updated: [Track] = [], covers: [UUID: EmbeddedArtworkEdit] = [:], unavailable = 0
        for album in chosen {
            guard let plan = album.plan else { continue }
            let coverSongs = album.coverSongs(), changedSongs = album.changedSongs
            var picture: EmbeddedArtwork?, pictureHash = ""
            if !coverSongs.isEmpty, var art = album.cover, let info = ArtworkManager.inspectImage(art.data) {
                do {
                    try await appState.database.saveArtwork(hash: info.sha256, mimeType: info.mimeType, width: info.width, height: info.height, data: art.data)
                    appState.artworkCache.store(hash: info.sha256, data: art.data)
                    (art.kind, art.mimeType, art.width, art.height) = (.frontCover, info.mimeType, info.width, info.height)
                    (picture, pictureHash) = (art, info.sha256)
                } catch {
                    note = String(localized: "Failed to save cover in SonoKeep cache: \(error.plainText)")
                    return
                }
            }
            for song in plan.songs where changedSongs.contains(song.id) {
                guard let row = rowsByID[song.id] else { continue }
                // One file that cannot be reached would stop the whole step.
                if mayWriteFiles, row.isOffline { unavailable += 1; continue }
                var track = plan.applied(to: [row]).first ?? row
                // A cover that came after the search stays as well.
                if let picture, coverSongs.contains(song.id), album.replacesCovers || !Self.hasCover(row) {
                    (track.artworkHash, track.artworkWidth, track.artworkHeight, track.hasFrontCover) = (pictureHash, picture.width, picture.height, true)
                    covers[track.id] = .replace(picture)
                }
                updated.append(track)
            }
        }
        note = unavailable == 0 ? nil
            : String(localized: "Left out because their files are not available right now: \(countText(unavailable, "song"))")
        guard !updated.isEmpty else { return }

        let own = generation
        let written = Set(updated.map(\.id))
        _ = await appState.requestTagEditCommit(
            updatedTracks: updated, operationName: String(localized: "Auto-Tag from \("MusicBrainz")"), artworkEdits: covers
        ) { [weak self] ok in
            guard ok, let self, own == self.generation else { return }
            Task { await self.showWritten(chosen.map(\.id), songs: written, from: appState) }
        }
    }

    /// The songs as they are after writing, so that the page shows what is still different.
    private func showWritten(_ ids: [UUID], songs: Set<UUID>, from appState: AppState) async {
        let own = generation
        let rows = await appState.resolveFullTracks(ids: Array(songs))
        guard own == generation else { return }
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for id in ids {
            edit(id) { album in
                album.group.tracks = album.group.tracks.map { byID[$0.id] ?? $0 }
                if let fit = album.fit { album.plan = AlbumTagPlan(group: album.group, fit: fit) }
                (album.isTicked, album.state) = (false, .applied)
            }
        }
    }
}
