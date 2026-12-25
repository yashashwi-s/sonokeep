import SwiftUI
import SonoKeepCore
import SonoKeepAudio

/// The room is per scene. Only the lease holder can bind the engine progress
/// callback or apply a temporary EQ. No track is installed in the public queue.
@MainActor
final class MobileListeningFlightCoordinator: ObservableObject {
    enum Phase: Equatable { case idle, preparing, ready, listening, keeping, kept, failed }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var pack: ListeningFlight?
    @Published private(set) var selected: UUID?
    @Published private(set) var position = 0.0
    @Published private(set) var starting = false
    /// The sample song that is being added now.
    @Published private(set) var keepStep: (song: Int, total: Int)?
    @Published var repeating = true
    @Published var error: String?
    @Published var manualOffset = 0.0
    @Published var gain = 0.0 { didSet { applyEQ() } }
    @Published var bypass = false { didSet { applyEQ() } }
    private let player: MobilePlaybackController
    private let importer: MobileImportManager
    private var lease: MobilePrivateListenCoordinator.Lease?
    private var auditionGeneration = 0
    private var keepGeneration = 0
    private var monitor: Task<Void, Never>?
    private var keeping: Task<Void, Never>?
    private var albumMode = false

    init(player: MobilePlaybackController, importer: MobileImportManager) {
        self.player = player
        self.importer = importer
    }

    var track: Track? { pack?.tracks.first { $0.id == selected } }
    var isPair: Bool { selected != nil && (selected == pack?.pair.a || selected == pack?.pair.b) }
    var duration: Double { track?.effectiveDurationSeconds ?? 0 }
    var alignment: EditionAlignmentResult {
        guard let pack, pack.alignment.isReliable else {
            return EditionAlignmentResult(offsetSeconds: manualOffset, confidence: 0)
        }
        return pack.alignment
    }

    func prepare() async {
        // After `.kept` nobody was in the room any more to empty it.
        guard phase == .idle || phase == .failed || phase == .kept else { return }
        auditionGeneration += 1
        let request = auditionGeneration
        phase = .preparing
        error = nil
        do {
            let loaded = try await ListeningFlightPack.load()
            guard request == auditionGeneration else { return }
            pack = loaded
            selected = loaded.pair.a
            phase = .ready
        } catch {
            guard request == auditionGeneration else { return }
            phase = error is CancellationError ? .idle : .failed
            if phase == .failed { self.error = wm("flight.failed") }
        }
    }

    /// Adds the sample songs, also when the page is left meanwhile: another tab shows the same room, and "Add your
    /// music" shows how far it is.
    func startKeeping(whenKept: @escaping @MainActor () -> Void) {
        guard phase == .ready || phase == .listening else { return }
        keeping = Task {
            await keep()
            if phase == .kept { whenKept() }
        }
    }

    func stopKeeping() {
        keeping?.cancel()
    }

    /// The page of the room is gone. Songs that are being added right now still arrive.
    func leave() {
        guard phase != .keeping else { return }
        cancel()
    }

    func keep() async {
        guard let pack, phase == .ready || phase == .listening else { return }
        stop()
        keepGeneration += 1
        let keepRequest = keepGeneration
        phase = .keeping
        defer { if keepRequest == keepGeneration { keepStep = nil } }
        do {
            try await importer.keepFlight(pack) { [weak self] song, total in
                guard let self, keepRequest == self.keepGeneration else { return }
                self.keepStep = (song, total)
            }
            guard keepRequest == keepGeneration else { return }
            phase = .kept
        } catch {
            guard keepRequest == keepGeneration else { return }
            phase = .ready
            if !(error is CancellationError) { self.error = error.plainText }
        }
    }

    func stop() {
        auditionGeneration += 1
        monitor?.cancel()
        starting = false
        if let lease { player.privateListen.release(lease) }
        lease = nil
        if phase == .listening { phase = .ready }
    }

    func cancel() {
        keepGeneration += 1
        keepStep = nil
        stop()
        phase = .idle
        pack = nil
        selected = nil
        albumMode = false
        repeating = true
        position = 0
        gain = 0
        bypass = false
        error = nil
    }

    private func applyEQ() {
        guard let lease, player.privateListen.owns(lease) else { return }
        let bell = EQBand(frequencyHz: 1000, gainDb: gain, q: 1)
        player.engine.applyEQSettings(bypass || gain == 0 ? .flat : EQSettings(isEnabled: true, parametricBands: [bell]))
    }

    func choose(_ id: UUID, play: Bool = false, album: Bool = false) async {
        guard let pack, !starting, phase == .listening || phase == .ready else { return }
        let matched = !album && isPair && (id == pack.pair.a || id == pack.pair.b)
        albumMode = album
        if play || phase == .listening {
            let current = player.engine.currentPlaybackTimeSeconds
            let clock = selected == pack.pair.b ? alignment.mappedPositionInA(fromB: current) : current
            await start(id, at: matched && phase == .listening ? clock : 0)
        } else {
            selected = id
            if !matched { position = 0 }
        }
    }

    func toggle() async {
        guard let selected else { return }
        if phase == .listening {
            player.engine.pause()
            monitor?.cancel()
            phase = .ready
        } else { await start(selected, at: position >= duration ? 0 : position) }
    }

    func seek(_ time: Double) {
        guard !starting else { return }
        position = min(duration, max(0, time))
        if let lease, player.privateListen.owns(lease), phase == .listening {
            player.engine.seek(to: selected == pack?.pair.b ? alignment.mappedPositionInB(fromA: position) : position)
        }
    }

    private func start(_ id: UUID, at time: Double) async {
        guard !starting, phase == .ready || phase == .listening,
              let pack, let row = pack.tracks.first(where: { $0.id == id }) else { return }
        auditionGeneration += 1
        let request = auditionGeneration
        monitor?.cancel()
        starting = true
        error = nil
        defer { if request == auditionGeneration { starting = false } }
        do {
            if lease == nil {
                let token = try await player.privateListen.acquire { [weak self] in
                    guard let self else { return }
                    self.lease = nil
                    self.monitor?.cancel()
                    self.player.restoreRouteEQ()
                    self.starting = false
                    self.auditionGeneration += 1
                    if self.phase == .listening { self.phase = .ready }
                }
                guard request == auditionGeneration else { player.privateListen.release(token); return }
                lease = token
            }
            guard let lease, player.privateListen.owns(lease) else { throw MobileMusicError.busy }
            let b = id == pack.pair.b
            let mapping = alignment
            player.engine.onPrivateAuditionProgressUpdated = { [weak self] elapsed, _ in
                guard let self, self.auditionGeneration == request, self.player.privateListen.owns(lease),
                      !self.starting, self.phase == .listening else { return }
                self.position = max(0, b ? mapping.mappedPositionInA(fromB: elapsed) : elapsed)
            }
            applyEQ()
            let offset = b ? mapping.mappedPositionInB(fromA: time) : time
            try await player.engine.play(track: row, startAtSeconds: max(0, min(offset, row.effectiveDurationSeconds)),
                                         privateAudition: true, auditionGainTrimDb: b ? -pack.diff.deltaIntegratedLU : 0)
            guard request == auditionGeneration, player.privateListen.owns(lease) else { return }
            selected = id
            position = max(0, time)
            phase = .listening
            // Private playback deliberately suppresses onStreamCompleted. Observe
            // completion only. All displayed time comes from the engine callback.
            monitor = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                    guard let self, self.auditionGeneration == request, self.player.privateListen.owns(lease) else { return }
                    guard self.player.engine.status == .stopped else { continue }
                    if self.albumMode, let next = pack.tracks.first(where: {
                        $0.album == row.album && $0.trackNumber == (row.trackNumber ?? 0) + 1
                    }) {
                        await self.start(next.id, at: 0)
                    } else if !self.albumMode && self.repeating && self.isPair {
                        await self.start(id, at: 0)
                    } else {
                        self.position = self.duration
                        self.stop()
                    }
                    return
                }
            }
        } catch {
            guard request == auditionGeneration else { return }
            stop()
            self.error = error.plainText
        }
    }
}
