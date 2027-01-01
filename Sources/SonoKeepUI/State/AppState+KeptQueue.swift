import Combine
import Foundation
import SonoKeepCore

/// The queue outlives Quit: its songs, the way back from shuffle, the song on the player and its place. Every library has its
/// own. Switching libraries keeps it in the session of the library, as before.
extension AppState {
    /// One write after the other, so that an older queue never replaces a newer one.
    private static let keptQueueWriter = DispatchQueue(label: "audio.sonokeep.kept-queue", qos: .userInitiated)
    /// The file of a longer queue is not written again for every song that starts. Quit writes it.
    private static let longQueue = 10_000

    private var keptQueueURL: URL {
        let name = KeptQueue.fileName(forLibraryAt: activeLibraryDirectory.standardizedFileURL.path)
        return appDataDirectory.appendingPathComponent(name)
    }

    /// Puts the queue of the last session back, with its song waiting on the player. Nothing plays.
    /// The songs are read already. Those on a drive that is away are in the library too, so they stay in the queue.
    func takeKeptQueue() async {
        guard primaryState == nil, !hasTakenKeptQueue, !isUsingInMemoryDatabase else { return }
        let url = keptQueueURL
        let db = database
        let generation = activeLibraryGeneration
        let commands = playbackCommandCount
        let reading = Task.detached(priority: .userInitiated) { () async throws -> (file: KeptQueue, left: KeptQueue)? in
            guard let data = try? Data(contentsOf: url), let file = KeptQueue(data: data) else { return nil }
            let known = try await db.fetchQueueAlbumMeta(ids: file.queue + file.originalOrder)
            return (file: file, left: file.keeping { known[$0] != nil })
        }
        let kept: (file: KeptQueue, left: KeptQueue)
        do {
            guard let found = try await reading.value else {
                hasTakenKeptQueue = true
                return
            }
            kept = found
        } catch {
            // The library can't be asked. The file stays as it is: nothing is written in this session.
            return
        }
        var song: Track?
        if let id = kept.left.currentTrackID { song = await resolveFullTrack(id: id) }
        hasTakenKeptQueue = true
        guard activeLibraryGeneration == generation else { return }
        writtenQueue = (url: url, queue: kept.file)
        // Something was played or queued meanwhile. That is newer.
        guard !kept.left.queue.isEmpty, queueManager.queue.isEmpty, currentTrack == nil,
              playbackCommandCount == commands, playbackEngine.status == .stopped else { return }
        var queue = queueManager.snapshot()
        queue.queue = kept.left.queue
        queue.originalOrder = queue.shuffleMode == .off ? [] : kept.left.originalOrder
        queue.currentIndex = kept.left.currentIndex
        queue.currentLeftQueue = nil
        invalidateAlbumShuffleMetaFetch()
        queueManager.restore(from: queue)
        syncQueueSnapshot()
        if let song { wait(in: song, at: kept.left.seconds) }
    }

    /// A library whose drive was away at the start is opened by a switch. What its last Quit kept is newer than `session`, which
    /// is from the last time somebody switched away from it, and would else be lost.
    func takeKeptQueue(ifNewerThan session: URL) async {
        guard primaryState == nil, !isUsingInMemoryDatabase else { return }
        func written(_ url: URL) -> Date {
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            return attributes?[.modificationDate] as? Date ?? .distantPast
        }
        guard written(keptQueueURL) > written(session) else {
            hasTakenKeptQueue = true
            return
        }
        queueManager.clear()
        syncQueueSnapshot()
        hasTakenKeptQueue = false
        await takeKeptQueue()
    }

    /// The song on the player came back before its folder was open, so its waveform could not be read then.
    func readWaveformOfWaitingSong() {
        guard playbackStatus == .stopped, let song = currentTrack, playbackProgress.spectralWaveformEnvelope == nil else { return }
        scheduleUnifiedWaveformLoad(for: song)
    }

    /// Writes the queue a few seconds after the last change, so that a crash does not lose it either.
    func keepQueueAfterChanges() {
        $queueTrackIDs.map { _ in () }
            .merge(with: $queueCurrentIndex.map { _ in () })
            .debounce(for: .seconds(5), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.keepQueue() }
            .store(in: &cancellables)
    }

    /// Before the old queue is back, and while another library is opened, the empty queue would take the place of the kept one.
    public func keepQueue(atQuit: Bool = false) {
        guard primaryState == nil, hasTakenKeptQueue, !isUsingInMemoryDatabase, !isSwitchingLibrary else { return }
        let url = keptQueueURL
        let queue = queueToKeep
        let before = writtenQueue.flatMap { $0.url == url ? $0.queue : nil }
        let hasSameSongs = before?.queue == queue.queue && before?.originalOrder == queue.originalOrder
        if before != queue, atQuit || !hasSameSongs || queue.queue.count <= Self.longQueue {
            writtenQueue = (url: url, queue: queue)
            Self.keptQueueWriter.async {
                if queue.queue.isEmpty {
                    try? FileManager.default.removeItem(at: url)
                } else if let data = try? queue.encoded() {
                    try? data.write(to: url, options: .atomic)
                }
            }
        }
        guard atQuit else { return }
        let written = DispatchSemaphore(value: 0)
        Self.keptQueueWriter.async { written.signal() }
        _ = written.wait(timeout: .now() + .seconds(1))
    }

    private var queueToKeep: KeptQueue {
        let live = queueManager.snapshot()
        let order = live.shuffleMode == .off ? [] : live.originalOrder
        guard live.currentIndex != nil || live.currentLeftQueue == true else {
            return KeptQueue(queue: live.queue, originalOrder: order, currentIndex: nil, seconds: 0)
        }
        let place = queuePlaceToKeep
        // The song had ended, as after Stop After This Song: Play goes on with the next one.
        if stoppedBecauseSongEnded, live.repeatMode != .one, live.currentLeftQueue != true {
            let next = min(place.index + 1, live.queue.count - 1)
            return KeptQueue(queue: live.queue, originalOrder: order, currentIndex: next, seconds: 0)
        }
        // The time can belong to a sample, or to a song that is not in the queue.
        let isOnPlayer = live.queue.indices.contains(place.index) && live.queue[place.index] == currentTrack?.id
        let seconds = isOnPlayer && !isNeedleDropActive ? place.seconds : 0
        return KeptQueue(queue: live.queue, originalOrder: order, currentIndex: place.index, seconds: seconds)
    }
}
