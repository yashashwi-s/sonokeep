import Foundation

/// Serializable snapshot of `PlayQueueManager` state for session persistence.
public struct PlayQueueSnapshot: Codable, Sendable, Hashable {
    public var queue: [UUID]
    public var originalOrder: [UUID]
    public var currentIndex: Int?
    public var repeatMode: RepeatMode
    public var shuffleMode: ShuffleMode
    public var stopAfterCurrent: Bool
    public var history: [PlayHistoryEntry]
    /// True when the playing song is not in the queue any more: `currentIndex` is then the song before it. Nil otherwise.
    public var currentLeftQueue: Bool?

    public init(
        queue: [UUID] = [],
        originalOrder: [UUID] = [],
        currentIndex: Int? = nil,
        repeatMode: RepeatMode = .off,
        shuffleMode: ShuffleMode = .off,
        stopAfterCurrent: Bool = false,
        history: [PlayHistoryEntry] = []
    ) {
        self.queue = queue
        self.originalOrder = originalOrder
        self.currentIndex = currentIndex
        self.repeatMode = repeatMode
        self.shuffleMode = shuffleMode
        self.stopAfterCurrent = stopAfterCurrent
        self.history = history
    }
}

/// Manages the active playback queue, play-next injection, reordering, track & album shuffle,
/// repeat modes, stop-after-current, play history, and saving the queue as a manual playlist.
public final class PlayQueueManager: @unchecked Sendable {
    public struct TrackAlbumMeta: Sendable, Hashable {
        public let albumKey: String
        public let discNumber: Int
        public let trackNumber: Int

        public init(albumKey: String, discNumber: Int, trackNumber: Int) {
            self.albumKey = albumKey
            self.discNumber = discNumber
            self.trackNumber = trackNumber
        }

        public static func make(
            id: UUID,
            album: String,
            albumArtistDisplay: String,
            discNumber: Int?,
            trackNumber: Int?
        ) -> TrackAlbumMeta {
            let albumTrimmed = album.trimmingCharacters(in: .whitespacesAndNewlines)
            let key: String
            if albumTrimmed.isEmpty {
                key = "single|\(id.uuidString)"
            } else {
                let artist = albumArtistDisplay.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                key = "\(artist)|\(albumTrimmed.lowercased())"
            }
            return TrackAlbumMeta(
                albumKey: key,
                discNumber: discNumber ?? 1,
                trackNumber: trackNumber ?? Int.max
            )
        }
    }

    internal static let maxRetainedAlbumMetaCount = 10_000

    private let lock = NSLock()
    private var _queue: [UUID]
    private var _originalOrder: [UUID]
    private var _currentIndex: Int? { didSet { _currentLeftQueue = false } }
    /// The playing song was taken out of the queue. `_currentIndex` then stands on the song before it, or is nil when there
    /// was none, so that the queue goes on with the song that followed.
    private var _currentLeftQueue = false
    private var _repeatMode: RepeatMode
    private var _shuffleMode: ShuffleMode
    private var _stopAfterCurrent: Bool
    private var _history: [PlayHistoryEntry]
    private var _albumMeta: [UUID: TrackAlbumMeta] = [:]
    private var _originalOrderIDSet: Set<UUID>?
    private var _skippedInAutomationIDs: Set<UUID> = []
    /// Where the song that was playing when shuffle was switched on stands in the original order. The same song can be
    /// in the queue more than once.
    private var _anchorOriginalIndex: Int?
    private let maxHistoryCount: Int

    public init(
        queue: [UUID] = [],
        currentIndex: Int? = nil,
        repeatMode: RepeatMode = .off,
        shuffleMode: ShuffleMode = .off,
        maxHistoryCount: Int = 500
    ) {
        self._queue = queue
        self._originalOrder = queue
        if let idx = currentIndex, idx >= 0 && idx < queue.count {
            self._currentIndex = idx
        } else {
            self._currentIndex = nil
        }
        self._repeatMode = repeatMode
        self._shuffleMode = shuffleMode
        self._stopAfterCurrent = false
        self._history = []
        self.maxHistoryCount = max(1, maxHistoryCount)
    }

    // MARK: - Thread-safe Properties

    public var queue: [UUID] {
        lock.lock()
        defer { lock.unlock() }
        return _queue
    }

    public var currentIndex: Int? {
        lock.lock()
        defer { lock.unlock() }
        return _currentIndex
    }

    /// The place of the playing song, or nil when it was taken out of the queue while it plays.
    public var playingIndex: Int? {
        lock.lock()
        defer { lock.unlock() }
        return _currentLeftQueue ? nil : _currentIndex
    }

    /// What `nextTrack()` plays when the current song ends, without moving there. Ignores Stop After This Song.
    public var trackIDWhenSongEnds: UUID? {
        lock.lock()
        defer { lock.unlock() }
        guard let idx = _currentIndex, _queue.indices.contains(idx) else { return _queue.first }
        if _repeatMode == .one, !_currentLeftQueue { return _queue[idx] }
        if idx + 1 < _queue.count { return _queue[idx + 1] }
        return _repeatMode == .all ? _queue.first : nil
    }

    public var currentTrackID: UUID? {
        lock.lock()
        defer { lock.unlock() }
        guard let idx = _currentIndex, idx >= 0 && idx < _queue.count else { return nil }
        return _queue[idx]
    }

    public var upcomingTrackIDs: [UUID] {
        lock.lock()
        defer { lock.unlock() }
        guard !_queue.isEmpty else { return [] }
        guard let idx = _currentIndex else { return _queue }
        let nextStart = idx + 1
        guard nextStart < _queue.count else { return [] }
        return Array(_queue[nextStart...])
    }

    public var repeatMode: RepeatMode {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _repeatMode
        }
        set {
            lock.lock()
            _repeatMode = newValue
            lock.unlock()
        }
    }

    public var shuffleMode: ShuffleMode {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _shuffleMode
        }
        set {
            setShuffleMode(newValue)
        }
    }

    public var stopAfterCurrent: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _stopAfterCurrent
        }
        set {
            lock.lock()
            _stopAfterCurrent = newValue
            lock.unlock()
        }
    }

    public var history: [PlayHistoryEntry] {
        lock.lock()
        defer { lock.unlock() }
        return _history
    }

    // MARK: - Metadata Registration for Album Shuffle

    internal var albumMetaCountForTesting: Int {
        lock.lock()
        defer { lock.unlock() }
        return _albumMeta.count
    }

    /// Clears cached album-shuffle metadata while keeping automation skip exclusions intact.
    public func clearMetadata() {
        lock.lock()
        defer { lock.unlock() }
        _albumMeta.removeAll()
    }

    public func setSkippedInAutomationIDs(_ ids: Set<UUID>) {
        lock.lock()
        defer { lock.unlock() }
        _skippedInAutomationIDs = ids
    }

    public func updateTrackMetadata(_ tracks: [Track]) {
        lock.lock()
        defer { lock.unlock() }
        ingestTrackMetaLocked(tracks)
    }

    /// Returns track IDs in `_originalOrder` that currently lack cached album-shuffle metadata.
    public func missingAlbumMetaIDs() -> [UUID] {
        lock.lock()
        defer { lock.unlock() }
        guard !_originalOrder.isEmpty else { return [] }
        if _albumMeta.isEmpty {
            return _originalOrder
        }
        var missing: [UUID] = []
        for id in _originalOrder where _albumMeta[id] == nil {
            missing.append(id)
        }
        return missing
    }

    /// Merges newly loaded album metadata and, if `.albums` shuffle is still active, re-groups the queue
    /// while keeping the currently playing track anchored. Returns `true` if the queue order was refreshed.
    @discardableResult
    public func reapplyAlbumShuffleIfNeeded(
        meta: [UUID: TrackAlbumMeta],
        seed: UInt64? = nil
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        if !meta.isEmpty {
            mergeAlbumMetaLocked(meta)
            pruneAlbumMetaToOriginalOrderLocked()
        }

        guard _shuffleMode == .albums, !_queue.isEmpty else { return false }

        let currentID: UUID? = _currentIndex.flatMap { ($0 >= 0 && $0 < _queue.count) ? _queue[$0] : nil }
        let currentLeftQueue = _currentLeftQueue
        defer { _currentLeftQueue = currentLeftQueue }

        applyShuffleLocked(mode: .albums, anchorTrackID: currentID, seed: seed)
        return true
    }

    private func mergeAlbumMetaLocked(_ meta: [UUID: TrackAlbumMeta]) {
        if _albumMeta.capacity < _albumMeta.count + meta.count {
            _albumMeta.reserveCapacity(_albumMeta.count + meta.count)
        }
        for (id, entry) in meta {
            _albumMeta[id] = entry
        }
    }

    private func originalOrderIDSetLocked() -> Set<UUID> {
        if let cached = _originalOrderIDSet {
            return cached
        }
        let built = Set(_originalOrder)
        _originalOrderIDSet = built
        return built
    }

    private func pruneAlbumMetaToOriginalOrderLocked() {
        guard _albumMeta.count > Self.maxRetainedAlbumMetaCount else { return }
        if _originalOrder.isEmpty {
            _albumMeta.removeAll()
            return
        }
        guard _originalOrder.count <= Self.maxRetainedAlbumMetaCount else { return }
        let activeIDs = originalOrderIDSetLocked()
        if _albumMeta.count <= activeIDs.count {
            var hasStale = false
            for key in _albumMeta.keys where !activeIDs.contains(key) {
                hasStale = true
                break
            }
            if !hasStale { return }
        }
        var kept: [UUID: TrackAlbumMeta] = [:]
        kept.reserveCapacity(min(_albumMeta.count, activeIDs.count))
        for (id, meta) in _albumMeta where activeIDs.contains(id) {
            kept[id] = meta
        }
        _albumMeta = kept
    }

    private func updateSkipStatusLocked(_ track: Track) {
        if track.isSkippedInAutomation {
            _skippedInAutomationIDs.insert(track.id)
        } else {
            _skippedInAutomationIDs.remove(track.id)
        }
    }

    private func ingestTrackMetaLocked(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        var activeIDs: Set<UUID>?
        for track in tracks {
            if _albumMeta.count < Self.maxRetainedAlbumMetaCount || _albumMeta[track.id] != nil {
                recordTrackMetaLocked(track)
            } else if !_originalOrder.isEmpty && _originalOrder.count <= Self.maxRetainedAlbumMetaCount {
                let ids: Set<UUID>
                if let cached = activeIDs {
                    ids = cached
                } else {
                    let built = originalOrderIDSetLocked()
                    activeIDs = built
                    ids = built
                }
                if ids.contains(track.id) {
                    recordTrackMetaLocked(track)
                } else {
                    updateSkipStatusLocked(track)
                }
            } else {
                updateSkipStatusLocked(track)
            }
        }
    }

    private func ingestTrackMetaLocked(forIDs ids: [UUID], from tracksByID: [UUID: Track]) {
        guard !ids.isEmpty, !tracksByID.isEmpty else { return }
        for id in ids {
            guard let track = tracksByID[id] else { continue }
            recordTrackMetaLocked(track)
        }
    }

    private func recordTrackMetaLocked(_ track: Track) {
        _albumMeta[track.id] = TrackAlbumMeta.make(
            id: track.id,
            album: track.album,
            albumArtistDisplay: track.albumArtistDisplay,
            discNumber: track.discNumber,
            trackNumber: track.trackNumber
        )
        updateSkipStatusLocked(track)
    }

    // MARK: - Queue Operations

    /// Replaces the entire queue and starts playback at `startAt`.
    /// When `preserveOrder` is `true` (e.g. B1 Play Album), the supplied disc/track order is preserved even while shuffle is active.
    public func replaceQueue(
        _ trackIDs: [UUID],
        startAt index: Int = 0,
        tracksByID: [UUID: Track] = [:],
        seed: UInt64? = nil,
        preserveOrder: Bool = false
    ) {
        lock.lock()
        defer { lock.unlock() }

        _originalOrder = trackIDs
        _originalOrderIDSet = nil
        _stopAfterCurrent = false

        guard !trackIDs.isEmpty else {
            _queue = []
            _currentIndex = nil
            _anchorOriginalIndex = nil
            if _albumMeta.count > Self.maxRetainedAlbumMetaCount {
                _albumMeta.removeAll()
            }
            return
        }

        if _albumMeta.count > Self.maxRetainedAlbumMetaCount && trackIDs.count > Self.maxRetainedAlbumMetaCount {
            // Drop stale overflow before ingesting a huge new queue without building a 500k Set.
            _albumMeta.removeAll()
        }

        if !tracksByID.isEmpty {
            ingestTrackMetaLocked(forIDs: trackIDs, from: tracksByID)
        }
        pruneAlbumMetaToOriginalOrderLocked()

        let clampedIndex = max(0, min(index, trackIDs.count - 1))
        let anchorID = trackIDs[clampedIndex]

        if preserveOrder || _shuffleMode == .off {
            _queue = trackIDs
            _currentIndex = clampedIndex
        } else {
            _anchorOriginalIndex = clampedIndex
            applyShuffleLocked(mode: _shuffleMode, anchorTrackID: anchorID, seed: seed)
        }
    }

    /// Plays `trackID` immediately while preserving every currently upcoming item after it (B1: Play Now, Keep Queue).
    public func playNowKeepingUpcoming(_ trackID: UUID, tracksByID: [UUID: Track] = [:]) {
        lock.lock()
        defer { lock.unlock() }

        if let track = tracksByID[trackID] {
            recordTrackMetaLocked(track)
        }
        _stopAfterCurrent = false

        if let idx = _currentIndex, idx >= 0 && idx < _queue.count {
            let insertPos = idx + 1
            _queue.insert(trackID, at: insertPos)
            insertInOriginalOrderLocked([trackID], afterSongAt: idx)
            _currentIndex = insertPos
        } else if _queue.isEmpty {
            _queue = [trackID]
            _originalOrder = [trackID]
            _currentIndex = 0
        } else {
            _queue.insert(trackID, at: 0)
            _originalOrder.insert(trackID, at: 0)
            _currentIndex = 0
        }
        _originalOrderIDSet = nil
    }

    /// Inserts tracks immediately after the currently playing track (or at index 0 if idle).
    public func playNext(_ trackIDs: [UUID]) {
        guard !trackIDs.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }

        if let idx = _currentIndex, idx >= 0 && idx < _queue.count {
            let insertPos = idx + 1
            _queue.insert(contentsOf: trackIDs, at: insertPos)
            insertInOriginalOrderLocked(trackIDs, afterSongAt: idx)
        } else {
            _queue.insert(contentsOf: trackIDs, at: 0)
            _originalOrder.insert(contentsOf: trackIDs, at: 0)
        }
        _originalOrderIDSet = nil
    }

    /// After songs were put into the queue behind the one at `index`.
    private func insertInOriginalOrderLocked(_ trackIDs: [UUID], afterSongAt index: Int) {
        if _shuffleMode == .off {
            // The same song can be in the queue twice, so its first place is not always the right one.
            _originalOrder = _queue
        } else if let place = originalIndexLocked(of: _queue[index]) {
            _originalOrder.insert(contentsOf: trackIDs, at: place + 1)
        } else {
            _originalOrder.append(contentsOf: trackIDs)
        }
    }

    /// Appends tracks to the end of the queue.
    public func append(_ trackIDs: [UUID]) {
        guard !trackIDs.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        _queue.append(contentsOf: trackIDs)
        _originalOrder.append(contentsOf: trackIDs)
        _originalOrderIDSet = nil
    }

    /// Reorders items in the queue using standard `IndexSet` move semantics while keeping `currentIndex` synced.
    public func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard !_queue.isEmpty else { return }

        let validOffsets = IndexSet(offsets.filter { $0 >= 0 && $0 < _queue.count })
        guard !validOffsets.isEmpty else { return }

        let tagged: [(origIdx: Int, id: UUID)] = _queue.enumerated().map { ($0.offset, $0.element) }
        var moving: [(origIdx: Int, id: UUID)] = []
        var remaining: [(origIdx: Int, id: UUID)] = []
        var removedBeforeDestination = 0

        for item in tagged {
            if validOffsets.contains(item.origIdx) {
                moving.append(item)
                if item.origIdx < destination {
                    removedBeforeDestination += 1
                }
            } else {
                remaining.append(item)
            }
        }

        let insertAt = max(0, min(destination - removedBeforeDestination, remaining.count))
        remaining.insert(contentsOf: moving, at: insertAt)

        _queue = remaining.map(\.id)
        if let oldCurrent = _currentIndex {
            if _currentLeftQueue {
                // The place stays, not the song before it: moving that one must not skip songs or bring some again.
                let gap = oldCurrent + 1
                var before = tagged.prefix(gap).filter { !validOffsets.contains($0.origIdx) }.count
                if destination < gap { before += moving.count }
                // Put down right there, a song comes next, unless it already was the last one before the place.
                if destination == gap, validOffsets.contains(oldCurrent) { before += moving.filter { $0.origIdx < gap }.count }
                _currentIndex = before > 0 ? before - 1 : nil
                _currentLeftQueue = true
            } else {
                _currentIndex = remaining.firstIndex(where: { $0.origIdx == oldCurrent })
            }
        }
        if _shuffleMode == .off {
            _originalOrder = _queue
        }
    }

    /// Removes a single track at `index` and adjusts `currentIndex` safely.
    public func remove(at index: Int) {
        remove(atOffsets: IndexSet(integer: index))
    }

    /// Removes tracks at the given offsets and adjusts `currentIndex` safely.
    public func remove(atOffsets offsets: IndexSet) {
        lock.lock()
        defer { lock.unlock() }
        let valid = offsets.filter { $0 >= 0 && $0 < _queue.count }.sorted(by: >)
        guard !valid.isEmpty else { return }

        var removedIDs: [UUID] = []
        let currentLeaves = _currentLeftQueue || _currentIndex.map(valid.contains) == true
        for idx in valid {
            let removed = _queue.remove(at: idx)
            removedIDs.append(removed)
            if let cur = _currentIndex {
                if idx < cur {
                    _currentIndex = cur - 1
                } else if idx == cur {
                    if _queue.isEmpty || cur == 0 {
                        _currentIndex = nil
                    } else {
                        _currentIndex = min(cur - 1, _queue.count - 1)
                    }
                }
            }
        }
        _currentLeftQueue = currentLeaves

        if _shuffleMode == .off {
            _originalOrder = _queue
        } else {
            for id in removedIDs {
                if let pos = _originalOrder.firstIndex(of: id) {
                    _originalOrder.remove(at: pos)
                }
            }
        }
        _originalOrderIDSet = nil
    }

    /// Empties the queue and resets playback position.
    /// Retains `_albumMeta` below `maxRetainedAlbumMetaCount` so Undo (`restore(from:)`) keeps album-shuffle grouping.
    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        _queue.removeAll()
        _originalOrder.removeAll()
        _originalOrderIDSet = nil
        if _albumMeta.count > Self.maxRetainedAlbumMetaCount {
            _albumMeta.removeAll()
        }
        // The song plays on. What is added now comes after it, also when shuffle is switched on.
        let currentLeaves = _currentLeftQueue || _currentIndex != nil
        _currentIndex = nil
        _currentLeftQueue = currentLeaves
        _anchorOriginalIndex = nil
        _stopAfterCurrent = false
    }

    /// Jumps directly to a specific index in the queue.
    @discardableResult
    public func jumpTo(index: Int) -> UUID? {
        lock.lock()
        defer { lock.unlock() }
        guard index >= 0 && index < _queue.count else { return nil }
        _currentIndex = index
        return _queue[index]
    }

    // MARK: - Playback Advancement

    /// Advances to the next track according to `stopAfterCurrent` and `repeatMode`.
    /// When `manual` is `false` (default), `stopAfterCurrent` halts advancement and resets to `false`,
    /// and `repeatMode == .one` replays the current track.
    @discardableResult
    public func nextTrack(manual: Bool = false) -> UUID? {
        lock.lock()
        defer { lock.unlock() }

        guard !_queue.isEmpty else { return nil }

        if _stopAfterCurrent && !manual {
            _stopAfterCurrent = false
            return nil
        }

        guard let idx = _currentIndex else {
            _currentIndex = 0
            return _queue[0]
        }

        if _repeatMode == .one && !manual && !_currentLeftQueue {
            return _queue[idx]
        }

        if idx + 1 < _queue.count {
            _currentIndex = idx + 1
            return _queue[idx + 1]
        }

        if _repeatMode == .all {
            _currentIndex = 0
            return _queue[0]
        }

        return nil
    }

    /// Moves to the previous track according to `repeatMode`.
    @discardableResult
    public func previousTrack() -> UUID? {
        lock.lock()
        defer { lock.unlock() }

        guard !_queue.isEmpty else { return nil }

        guard let idx = _currentIndex else {
            _currentIndex = 0
            return _queue[0]
        }

        if _repeatMode == .one || _currentLeftQueue {
            _currentLeftQueue = false
            return _queue[idx]
        }

        if idx > 0 {
            _currentIndex = idx - 1
            return _queue[idx - 1]
        }

        if _repeatMode == .all {
            _currentIndex = _queue.count - 1
            return _queue[_queue.count - 1]
        }

        return nil
    }

    // MARK: - Shuffle Mode

    /// Sets shuffle mode (`.off`, `.tracks`, or `.albums`), optionally providing track metadata for album grouping and a deterministic seed.
    public func setShuffleMode(
        _ mode: ShuffleMode,
        tracksByID: [UUID: Track] = [:],
        seed: UInt64? = nil
    ) {
        lock.lock()
        defer { lock.unlock() }

        if !tracksByID.isEmpty {
            ingestTrackMetaLocked(forIDs: _originalOrder, from: tracksByID)
        }

        let currentID: UUID? = _currentIndex.flatMap { ($0 >= 0 && $0 < _queue.count) ? _queue[$0] : nil }
        // Without shuffle the queue is the original order, so this is the playing copy's own place.
        if _shuffleMode == .off, mode != .off { _anchorOriginalIndex = currentID == nil ? nil : _currentIndex }
        _shuffleMode = mode

        guard !_queue.isEmpty else { return }
        // Moving the songs does not bring the playing one back into the queue.
        let currentLeftQueue = _currentLeftQueue
        defer { _currentLeftQueue = currentLeftQueue }

        if mode == .off {
            _queue = _originalOrder
            if let currentID {
                _currentIndex = originalIndexLocked(of: currentID)
            }
            _anchorOriginalIndex = nil
        } else {
            applyShuffleLocked(mode: mode, anchorTrackID: currentID, seed: seed)
        }
    }

    private func originalIndexLocked(of id: UUID) -> Int? {
        if let own = _anchorOriginalIndex, _originalOrder.indices.contains(own), _originalOrder[own] == id { return own }
        return _originalOrder.firstIndex(of: id)
    }

    private func applyShuffleLocked(mode: ShuffleMode, anchorTrackID: UUID?, seed: UInt64?) {
        switch mode {
        case .off:
            _queue = _originalOrder
            if let anchorTrackID {
                _currentIndex = _queue.firstIndex(of: anchorTrackID)
            }

        case .tracks:
            var remaining = _originalOrder
            var result: [UUID] = []
            if let anchor = anchorTrackID, let pos = originalIndexLocked(of: anchor) {
                remaining.remove(at: pos)
                result.append(anchor)
            }
            // B3: Exclude tracks marked "Skip in Automation" automatically during Shuffle
            // (preserving explicit user-clicked anchor track if any).
            if !_skippedInAutomationIDs.isEmpty {
                remaining.removeAll { _skippedInAutomationIDs.contains($0) }
            }
            if let seed {
                var rng = SeededRandomGenerator(seed: seed)
                remaining.shuffle(using: &rng)
            } else {
                remaining.shuffle()
            }
            result.append(contentsOf: remaining)
            _queue = result
            // Nil keeps the first song next: it is not the playing one, which was taken out of the queue.
            _currentIndex = result.isEmpty || (anchorTrackID == nil && _currentLeftQueue) ? nil : 0

        case .albums:
            // Group original order into contiguous album groups, keeping each album's tracks sorted together.
            var groupsByKey: [String: [UUID]] = [:]
            var keyOrder: [String] = []

            for id in _originalOrder {
                // B3: Exclude marked tracks from shuffled album playback unless explicitly anchored.
                if _skippedInAutomationIDs.contains(id) && id != anchorTrackID {
                    continue
                }
                let key = _albumMeta[id]?.albumKey ?? "single|\(id.uuidString)"
                if groupsByKey[key] == nil {
                    keyOrder.append(key)
                }
                groupsByKey[key, default: []].append(id)
            }

            var albumGroups: [(key: String, tracks: [UUID])] = keyOrder.compactMap { key in
                guard var ids = groupsByKey[key] else { return nil }
                ids.sort { a, b in
                    guard let ma = _albumMeta[a], let mb = _albumMeta[b] else { return false }
                    if ma.discNumber != mb.discNumber { return ma.discNumber < mb.discNumber }
                    return ma.trackNumber < mb.trackNumber
                }
                return (key: key, tracks: ids)
            }

            var anchorAlbum: [UUID]?
            if let anchor = anchorTrackID {
                let anchorKey = _albumMeta[anchor]?.albumKey ?? "single|\(anchor.uuidString)"
                if let groupIdx = albumGroups.firstIndex(where: { $0.key == anchorKey }) {
                    anchorAlbum = albumGroups.remove(at: groupIdx).tracks
                }
            }

            if let seed {
                var rng = SeededRandomGenerator(seed: seed)
                albumGroups.shuffle(using: &rng)
            } else {
                albumGroups.shuffle()
            }

            var flattened: [UUID] = []
            flattened.reserveCapacity(_originalOrder.count)
            if let anchorAlbum {
                flattened.append(contentsOf: anchorAlbum)
            }
            for group in albumGroups {
                flattened.append(contentsOf: group.tracks)
            }

            _queue = flattened
            if let anchor = anchorTrackID {
                _currentIndex = flattened.firstIndex(of: anchor)
            } else {
                _currentIndex = nil
            }
        }
    }

    // MARK: - Play History & Save as Playlist

    public func recordHistory(_ entry: PlayHistoryEntry) {
        lock.lock()
        defer { lock.unlock() }
        _history.insert(entry, at: 0)
        if _history.count > maxHistoryCount {
            _history.removeLast(_history.count - maxHistoryCount)
        }
    }

    public func recordPlay(
        track: Track,
        durationPlayedSeconds: Double,
        completed: Bool = true,
        playedAt: Date = Date()
    ) {
        let entry = PlayHistoryEntry(
            trackID: track.id,
            trackTitle: track.displayTitle,
            artistDisplay: track.artistDisplay,
            album: track.album,
            playedAt: playedAt,
            durationPlayedSeconds: durationPlayedSeconds,
            completed: completed
        )
        recordHistory(entry)
    }

    public func clearHistory() {
        lock.lock()
        defer { lock.unlock() }
        _history.removeAll()
    }

    /// Saves the current queue order as a new `ManualPlaylist`.
    public func saveQueueAsPlaylist(
        name: String,
        folderID: UUID? = nil,
        description: String = ""
    ) -> ManualPlaylist {
        lock.lock()
        let ids = _queue
        lock.unlock()
        let now = Date()
        return ManualPlaylist(
            name: name,
            folderID: folderID,
            trackIDs: ids,
            dateCreated: now,
            dateModified: now,
            description: description
        )
    }

    // MARK: - Snapshot Persistence

    public func snapshot() -> PlayQueueSnapshot {
        lock.lock()
        defer { lock.unlock() }
        var snapshot = PlayQueueSnapshot(
            queue: _queue,
            originalOrder: _originalOrder,
            currentIndex: _currentIndex,
            repeatMode: _repeatMode,
            shuffleMode: _shuffleMode,
            stopAfterCurrent: _stopAfterCurrent,
            history: _history
        )
        if _currentLeftQueue { snapshot.currentLeftQueue = true }
        return snapshot
    }

    public func restore(from snapshot: PlayQueueSnapshot) {
        lock.lock()
        defer { lock.unlock() }
        _queue = snapshot.queue
        _originalOrder = snapshot.originalOrder.isEmpty ? snapshot.queue : snapshot.originalOrder
        _originalOrderIDSet = nil
        pruneAlbumMetaToOriginalOrderLocked()
        if let idx = snapshot.currentIndex, idx >= 0 && idx < _queue.count {
            _currentIndex = idx
        } else {
            _currentIndex = nil
        }
        _currentLeftQueue = snapshot.currentLeftQueue ?? false
        _repeatMode = snapshot.repeatMode
        _shuffleMode = snapshot.shuffleMode
        _stopAfterCurrent = snapshot.stopAfterCurrent
        _history = Array(snapshot.history.prefix(maxHistoryCount))
    }
}
