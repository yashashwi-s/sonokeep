import Foundation
import SonoKeepCore
import SonoKeepMetadata

enum MobileTagEditError: LocalizedError {
    case songsGone, changedSince

    var errorDescription: String? {
        switch self {
        case .songsGone:
            return String(localized: "These songs are no longer in your library.")
        case .changedSince:
            return String(localized: "These tags were changed again since then. Nothing was undone.")
        }
    }
}

// MARK: - What an edit does to a song

/// The tags and the cover of one song. Lyrics are only kept when they changed, because they can be long.
struct MobileTagValues: Sendable {
    let title: String
    let artists: [String]
    let album: String
    let albumArtists: [String]
    let composers: [String]
    let genres: [String]
    let year: Int?
    let trackNumber: Int?
    let trackTotal: Int?
    let discNumber: Int?
    let discTotal: Int?
    let isCompilation: Bool
    let work: String?
    let movement: String?
    let movementNumber: Int?
    let movementTotal: Int?
    let conductors: [String]
    let orchestra: String?
    let lyricsPlain: String?
    let lyricsSyncedLRC: String?
    let artworkHash: String?
    let artworkWidth: Int
    let artworkHeight: Int
    let hasFrontCover: Bool

    init(_ track: Track, changed fields: Set<String>) {
        title = track.title
        artists = track.artists
        album = track.album
        albumArtists = track.albumArtists
        composers = track.composers
        genres = track.genres
        year = track.year
        trackNumber = track.trackNumber
        trackTotal = track.trackTotal
        discNumber = track.discNumber
        discTotal = track.discTotal
        isCompilation = track.isCompilation
        work = track.work
        movement = track.movement
        movementNumber = track.movementNumber
        movementTotal = track.movementTotal
        conductors = track.conductors
        orchestra = track.orchestra
        let keepsLyrics = fields.contains(TrackMetadataField.lyrics.rawValue)
        lyricsPlain = keepsLyrics ? track.lyricsPlain : nil
        lyricsSyncedLRC = keepsLyrics ? track.lyricsSyncedLRC : nil
        artworkHash = track.artworkHash
        artworkWidth = track.artworkWidth
        artworkHeight = track.artworkHeight
        hasFrontCover = track.hasFrontCover
    }

    /// Puts back these fields and leaves everything else in the song as it is.
    func restore(_ fields: Set<String>, in track: inout Track) {
        for name in fields {
            guard let field = TrackMetadataField(rawValue: name) else { continue }
            switch field {
            case .title: track.title = title
            case .artist, .artists: track.artists = artists
            case .album: track.album = album
            case .albumArtist, .albumArtists: track.albumArtists = albumArtists
            case .composer: track.composers = composers
            case .genre, .genres: track.genres = genres
            case .year: track.year = year
            case .trackNumber: track.trackNumber = trackNumber
            case .trackTotal: track.trackTotal = trackTotal
            case .discNumber: track.discNumber = discNumber
            case .discTotal: track.discTotal = discTotal
            case .isCompilation: track.isCompilation = isCompilation
            case .work: track.work = work
            case .movement: track.movement = movement
            case .movementNumber: track.movementNumber = movementNumber
            case .movementTotal: track.movementTotal = movementTotal
            case .conductor: track.conductors = conductors
            case .orchestra: track.orchestra = orchestra
            case .lyrics:
                track.lyricsPlain = lyricsPlain
                track.lyricsSyncedLRC = lyricsSyncedLRC
                track.hasLyricsFlag = Self.hasText(lyricsPlain) || Self.hasText(lyricsSyncedLRC)
            case .artwork:
                track.artworkHash = artworkHash
                track.artworkWidth = artworkWidth
                track.artworkHeight = artworkHeight
                track.hasFrontCover = hasFrontCover
            default:
                break
            }
        }
    }

    static func hasText(_ text: String?) -> Bool {
        text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }
}

extension MobileTagEditDraft {
    /// The song after this edit and the fields that are different. `cover` is the new cover, already measured.
    func applied(to original: Track, cover: ArtworkDimensions?) -> (track: Track, changed: Set<String>) {
        var edited = original
        var touched: Set<String> = []

        if case .set(let val) = title { edited.title = val }
        if case .set(let val) = artists { edited.artists = val }
        if case .set(let val) = album { edited.album = val }
        if case .set(let val) = albumArtists { edited.albumArtists = val }
        if case .set(let val) = composers { edited.composers = val }
        if case .set(let val) = genres { edited.genres = val }
        if case .set(let val) = year { edited.year = val }
        if case .set(let val) = trackNumber { edited.trackNumber = val }
        if case .set(let val) = trackTotal { edited.trackTotal = val }
        if case .set(let val) = discNumber { edited.discNumber = val }
        if case .set(let val) = discTotal { edited.discTotal = val }
        if case .set(let val) = isCompilation { edited.isCompilation = val }
        if case .set(let val) = work { edited.work = Self.trimmed(val) }
        if case .set(let val) = movement { edited.movement = Self.trimmed(val) }
        if case .set(let val) = movementNumber { edited.movementNumber = val }
        if case .set(let val) = movementTotal { edited.movementTotal = val }
        if case .set(let val) = conductors { edited.conductors = val }
        if case .set(let val) = orchestra { edited.orchestra = Self.trimmed(val) }

        var lyricsTouched = false
        if case .set(let val) = lyricsPlain {
            let next = MobileTagValues.hasText(val) ? val : nil
            if next != original.lyricsPlain {
                edited.lyricsPlain = next
                lyricsTouched = true
            }
        }
        if case .set(let val) = lyricsSyncedLRC {
            let next = MobileTagValues.hasText(val) ? val : nil
            if next != original.lyricsSyncedLRC {
                edited.lyricsSyncedLRC = next
                lyricsTouched = true
            }
        }
        if lyricsTouched {
            touched.insert(TrackMetadataField.lyrics.rawValue)
            edited.hasLyricsFlag = MobileTagValues.hasText(edited.lyricsPlain) || MobileTagValues.hasText(edited.lyricsSyncedLRC)
        }

        let artwork = TrackMetadataField.artwork.rawValue
        if let cover {
            if original.artworkHash != cover.sha256 || original.artworkWidth != cover.width
                || original.artworkHeight != cover.height || !original.hasFrontCover {
                edited.artworkHash = cover.sha256
                edited.artworkWidth = cover.width
                edited.artworkHeight = cover.height
                edited.hasFrontCover = true
                touched.insert(artwork)
            }
        } else if removeArtwork {
            let alreadyRemoved = original.artworkHash == nil && !original.hasFrontCover
                && original.userEditedFields.contains(artwork)
            if !alreadyRemoved {
                edited.artworkHash = nil
                edited.artworkWidth = 0
                edited.artworkHeight = 0
                edited.hasFrontCover = false
                touched.insert(artwork)
            }
        }

        return (edited, Track.diffEditableFields(from: original, to: edited).union(touched))
    }

    private static func trimmed(_ text: String?) -> String? {
        guard let cleaned = text?.trimmingCharacters(in: .whitespacesAndNewlines), !cleaned.isEmpty else { return nil }
        return cleaned
    }
}

// MARK: - What can be undone

/// One finished tag edit with the old values of every song it changed.
final class MobileTagEditRecord: Identifiable, Sendable {
    struct Song: Sendable {
        let id: UUID
        let fields: Set<String>
        let before: MobileTagValues
        /// Fields that did not count as edited by hand before.
        let newMarks: Set<String>
        let releaseTypeBefore: AlbumReleaseType
        let releaseTypeAfter: AlbumReleaseType

        func only(_ kept: Set<String>) -> Song {
            Song(id: id, fields: kept, before: before, newMarks: newMarks.intersection(kept),
                 releaseTypeBefore: releaseTypeBefore, releaseTypeAfter: releaseTypeAfter)
        }
    }

    let id: UUID
    let songs: [Song]
    private let draft: MobileTagEditDraft
    private let cover: ArtworkDimensions?

    init(songs: [Song], draft: MobileTagEditDraft, cover: ArtworkDimensions?) {
        var small = draft
        small.replacementArtworkData = nil // Its measures are enough to recognise it again.
        id = UUID()
        self.songs = songs
        self.draft = small
        self.cover = cover
    }

    /// What is left of an edit when some of its songs wait for a newer edit to be undone first.
    init(_ edit: MobileTagEditRecord, waiting: [Song]) {
        id = edit.id
        songs = waiting
        draft = edit.draft
        cover = edit.cover
    }

    /// The fields that still hold what this edit wrote. What was changed again later is not touched.
    func undoableFields(of song: Song, now: Track) -> Set<String> {
        let edited = draft.applied(to: now, cover: cover).track
        var changedSince = Track.diffEditableFields(from: now, to: edited)
        let artwork = TrackMetadataField.artwork.rawValue
        // The Mac may have measured the same picture differently.
        if edited.artworkHash == now.artworkHash, edited.hasFrontCover == now.hasFrontCover {
            changedSince.remove(artwork)
        }
        return song.fields.subtracting(changedSince)
    }

    func restore(_ fields: Set<String>, of song: Song, in track: inout Track) {
        let plain = track.lyricsPlain
        let synced = track.lyricsSyncedLRC
        song.before.restore(fields, in: &track)
        // Both kinds of lyrics count as one field. The kind this edit left alone may have come later.
        guard fields.contains(TrackMetadataField.lyrics.rawValue) else { return }
        if draft.lyricsPlain == .unchanged { track.lyricsPlain = plain }
        if draft.lyricsSyncedLRC == .unchanged { track.lyricsSyncedLRC = synced }
        track.hasLyricsFlag = MobileTagValues.hasText(track.lyricsPlain) || MobileTagValues.hasText(track.lyricsSyncedLRC)
    }
}

/// How far a change of many songs is. Lists do not watch it, only the progress display does.
@MainActor
final class MobileTagProgress: ObservableObject {
    @Published private(set) var done = 0
    @Published private(set) var total = 0

    func start(_ total: Int) {
        done = 0
        self.total = total
    }

    func reach(_ count: Int) {
        done = max(done, min(count, total))
    }
}

/// The tag edits that can be undone until the app is closed, the newest last.
@MainActor
final class MobileTagUndoHistory: ObservableObject {
    @Published private(set) var edits: [MobileTagEditRecord] = []
    @Published private(set) var isUndoing = false
    /// Said for a moment after an undo.
    @Published private(set) var note: String?
    let progress = MobileTagProgress()
    private var noteTask: Task<Void, Never>?

    func add(_ edit: MobileTagEditRecord) {
        var next = edits + [edit]
        var songCount = next.reduce(0) { $0 + $1.songs.count }
        while next.count > 1, next.count > 20 || songCount > 60_000 {
            songCount -= next.removeFirst().songs.count
        }
        note = nil
        edits = next
    }

    /// Fields that a newer edit changed again can only be undone after that one. They stay in the history: without
    /// them, undoing the newer edit later would bring this one back for good.
    func split(_ edit: MobileTagEditRecord) -> (now: [MobileTagEditRecord.Song], waiting: [MobileTagEditRecord.Song]) {
        guard let index = edits.firstIndex(where: { $0.id == edit.id }), index < edits.count - 1 else {
            return (edit.songs, [])
        }
        var changedAgain: [UUID: Set<String>] = [:]
        for newer in edits[(index + 1)...] {
            for song in newer.songs { changedAgain[song.id, default: []].formUnion(song.fields) }
        }
        var now: [MobileTagEditRecord.Song] = []
        var waiting: [MobileTagEditRecord.Song] = []
        for song in edits[index].songs {
            let later = song.fields.intersection(changedAgain[song.id] ?? [])
            let open = song.fields.subtracting(later)
            if !later.isEmpty { waiting.append(song.only(later)) }
            if !open.isEmpty { now.append(later.isEmpty ? song : song.only(open)) }
        }
        return (now, waiting)
    }

    func finish(_ edit: MobileTagEditRecord, waiting: [MobileTagEditRecord.Song]) {
        guard let index = edits.firstIndex(where: { $0.id == edit.id }) else { return }
        if waiting.isEmpty {
            edits.remove(at: index)
        } else {
            edits[index] = MobileTagEditRecord(edits[index], waiting: waiting)
        }
    }

    /// False when this edit was undone already or another undo is still running.
    func begin(_ edit: MobileTagEditRecord) -> Bool {
        guard !isUndoing, edits.contains(where: { $0.id == edit.id }) else { return false }
        note = nil
        progress.start(edit.songs.count)
        isUndoing = true
        return true
    }

    func end() {
        isUndoing = false
    }

    func newestEdit(of songIDs: Set<UUID>) -> MobileTagEditRecord? {
        edits.last { edit in edit.songs.contains { songIDs.contains($0.id) } }
    }

    func say(_ text: String) {
        noteTask?.cancel()
        note = text
        noteTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.note = nil
        }
    }
}

// MARK: - Database

private struct ArtworkChangeLogPayload: Codable {
    let mimeType: String
    let width: Int
    let height: Int
}

struct MobileTagEditCommit: Sendable {
    let tracks: [Track]
    /// Nil when every song already had these tags.
    let edit: MobileTagEditRecord?
}

struct MobileTagUndoPart: Sendable {
    /// Songs of the edit that are still in the library.
    let found: Int
    let restored: [Track]
}

/// Reading and writing happen in one step on the database. A heart, a play or a removal in between cannot get lost.
extension LibraryDatabase {
    func commitMobileTagEdit(
        _ draft: MobileTagEditDraft,
        cover: ArtworkDimensions?,
        releaseTypes: [UUID: AlbumReleaseType],
        to ids: [UUID],
        originDeviceID: String,
        onProgress: @escaping @Sendable (Int) throws -> Void
    ) throws -> MobileTagEditCommit {
        let encoder = JSONEncoder()
        var logs: [AtomicChangeLogRecord] = []
        var tracks: [Track] = []
        var songs: [MobileTagEditRecord.Song] = []
        var found = 0

        for start in stride(from: 0, to: ids.count, by: 500) {
            try Task.checkCancellation()
            let part = Array(ids[start..<min(start + 500, ids.count)])
            for original in try fetchTracks(ids: part, includeBlobs: true) {
                found += 1
                let result = draft.applied(to: original, cover: cover)
                guard !result.changed.isEmpty else { continue }
                var edited = result.track
                let now = SyncMergeEngine.nextMonotonicTimestamp(after: original.tagsUpdatedAt)
                edited.userEditedFields.formUnion(result.changed)
                edited.tagsUpdatedAt = now
                edited.dateModified = max(original.dateModified, now)
                edited.albumReleaseType = releaseTypes[original.id] ?? AlbumGrouper.classifyReleaseType(for: [edited])
                edited.waveformPeaks = [] // The database keeps the waveform it has.
                tracks.append(edited)
                songs.append(MobileTagEditRecord.Song(
                    id: original.id,
                    fields: result.changed,
                    before: MobileTagValues(original, changed: result.changed),
                    newMarks: result.changed.subtracting(original.userEditedFields),
                    releaseTypeBefore: original.albumReleaseType,
                    releaseTypeAfter: edited.albumReleaseType
                ))
                if let log = try Self.tagChangeLog(edited, fields: result.changed, at: now, from: originDeviceID, encoder: encoder) {
                    logs.append(log)
                }
            }
        }
        guard found > 0 else { throw MobileTagEditError.songsGone }
        guard !tracks.isEmpty else { return MobileTagEditCommit(tracks: [], edit: nil) }

        var picture: CachedArtwork?
        if let cover, let data = draft.replacementArtworkData {
            picture = CachedArtwork(
                hash: cover.sha256, mimeType: cover.mimeType, width: cover.width, height: cover.height, data: data
            )
            let payload = ArtworkChangeLogPayload(mimeType: cover.mimeType, width: cover.width, height: cover.height)
            logs.insert(AtomicChangeLogRecord(
                entityType: .artwork,
                entityID: cover.sha256,
                op: .upsert,
                payloadJSON: String(decoding: try encoder.encode(payload), as: UTF8.self),
                originDeviceID: originDeviceID,
                updatedAt: Date()
            ), at: 0)
        }
        try commitAtomicTagEdits(artwork: picture, tracks: tracks, changeLogs: logs, onProgress: onProgress)
        return MobileTagEditCommit(tracks: tracks, edit: MobileTagEditRecord(songs: songs, draft: draft, cover: cover))
    }

    func undoMobileTagEdit(
        _ edit: MobileTagEditRecord,
        songs: [MobileTagEditRecord.Song],
        originDeviceID: String
    ) throws -> MobileTagUndoPart {
        // The sync only sends fields that count as edited by hand, and takes the Mac's tags for a song without any.
        // With a paired Mac the restored fields keep that mark, otherwise the next sync would bring the edit back.
        let mayBeOnMac = try !fetchSyncPeers().isEmpty
        let songsByID = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = try fetchTracks(ids: songs.map(\.id), includeBlobs: true)
        let encoder = JSONEncoder()
        var logs: [AtomicChangeLogRecord] = []
        var restored: [Track] = []

        for row in rows {
            guard let song = songsByID[row.id] else { continue }
            let fields = edit.undoableFields(of: song, now: row)
            guard !fields.isEmpty else { continue }
            var track = row
            edit.restore(fields, of: song, in: &track)
            if mayBeOnMac {
                track.userEditedFields.formUnion(fields)
            } else {
                track.userEditedFields.subtract(fields.intersection(song.newMarks))
            }
            if track.albumReleaseType == song.releaseTypeAfter { track.albumReleaseType = song.releaseTypeBefore }
            let now = SyncMergeEngine.nextMonotonicTimestamp(after: row.tagsUpdatedAt)
            track.tagsUpdatedAt = now
            track.dateModified = max(row.dateModified, now)
            track.waveformPeaks = []
            restored.append(track)
            if let log = try Self.tagChangeLog(track, fields: fields, at: now, from: originDeviceID, encoder: encoder) {
                logs.append(log)
            }
        }
        if !restored.isEmpty { try commitAtomicTagEdits(artwork: nil, tracks: restored, changeLogs: logs) }
        return MobileTagUndoPart(found: rows.count, restored: restored)
    }

    private static let sentTagFields: Set<String> = {
        let fields: [TrackMetadataField] = [
            .title, .artist, .artists, .album, .albumArtist, .albumArtists, .genre, .genres, .composer,
            .work, .movement, .movementNumber, .movementTotal, .conductor, .orchestra,
            .year, .trackNumber, .trackTotal, .discNumber, .discTotal, .lyrics, .isCompilation, .artwork
        ]
        return Set(fields.map(\.rawValue))
    }()

    private static func tagChangeLog(
        _ track: Track, fields: Set<String>, at time: Date, from originDeviceID: String, encoder: JSONEncoder
    ) throws -> AtomicChangeLogRecord? {
        let sent = fields.intersection(sentTagFields)
        guard !sent.isEmpty else { return nil }
        func has(_ field: TrackMetadataField) -> Bool { sent.contains(field.rawValue) }

        var edit = SyncTrackTagEdit(
            trackID: track.id, userEditedFields: sent, updatedAt: time, originDeviceID: originDeviceID
        )
        if has(.title) { edit.title = track.title }
        if has(.artist) { edit.artists = track.artists }
        if has(.album) { edit.album = track.album }
        if has(.albumArtist) { edit.albumArtists = track.albumArtists }
        if has(.genre) { edit.genres = track.genres }
        if has(.composer) { edit.composers = track.composers }
        if has(.year) { edit.year = track.year }
        if has(.trackNumber) { edit.trackNumber = track.trackNumber }
        if has(.trackTotal) { edit.trackTotal = track.trackTotal }
        if has(.discNumber) { edit.discNumber = track.discNumber }
        if has(.discTotal) { edit.discTotal = track.discTotal }
        if has(.isCompilation) { edit.isCompilation = track.isCompilation }
        if has(.lyrics) {
            edit.lyricsPlain = track.lyricsPlain
            edit.lyricsSyncedLRC = track.lyricsSyncedLRC
        }
        edit.work = track.work
        edit.movement = track.movement
        edit.movementNumber = track.movementNumber
        edit.movementTotal = track.movementTotal
        edit.conductors = track.conductors
        edit.orchestra = track.orchestra
        if has(.artwork) {
            edit.artworkHash = track.artworkHash
            if track.artworkHash == nil, !track.hasFrontCover { edit.artworkRemoved = true }
        }
        return AtomicChangeLogRecord(
            entityType: .track,
            entityID: track.id.uuidString,
            op: .tagEdit,
            payloadJSON: String(decoding: try encoder.encode(edit), as: UTF8.self),
            originDeviceID: originDeviceID,
            updatedAt: time
        )
    }
}
