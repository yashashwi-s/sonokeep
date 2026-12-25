import Foundation
import SonoKeepCore

@MainActor public protocol BenchProbing: AnyObject {
    func observeBench(_ settings: BenchSettings, receive: @escaping @MainActor @Sendable (BenchFrame) -> Void) -> UUID
    func setBenchObserverLive(_ token: UUID, live: Bool)
    func removeBenchObserver(_ token: UUID)
    func holdBench(at outputFrame: UInt64) async throws -> BenchSlice
    func listen(_ slice: BenchSlice, preset: CrossfeedPreset, output: CrossfeedListen) async throws
    func stopListening()
}

public extension BenchProbing {
    func setBenchObserverLive(_ token: UUID, live: Bool) {}
}

@MainActor public protocol PrivatePreviewing: AnyObject {
    func preview(track: Track, range: Range<Double>) async throws
    func stopPreview()
}

@MainActor public protocol BenchProviding: BenchProbing, PrivatePreviewing {
    var benchProbe: BenchProbeEngine { get }
}

public extension BenchProviding {
    func observeBench(_ settings: BenchSettings, receive: @escaping @MainActor @Sendable (BenchFrame) -> Void) -> UUID {
        benchProbe.observeBench(settings, receive: receive)
    }
    func observeBench(_ settings: BenchSettings, live: Bool, receive: @escaping @MainActor @Sendable (BenchFrame) -> Void) -> UUID {
        benchProbe.observeBench(settings, live: live, receive: receive)
    }
    func setBenchObserverLive(_ token: UUID, live: Bool) { benchProbe.setBenchObserverLive(token, live: live) }
    func removeBenchObserver(_ token: UUID) { benchProbe.removeBenchObserver(token) }
    func holdBench(at outputFrame: UInt64) async throws -> BenchSlice { try await benchProbe.holdBench(at: outputFrame) }
    func listen(_ slice: BenchSlice, preset: CrossfeedPreset, output: CrossfeedListen) async throws {
        try await benchProbe.listen(slice, preset: preset, output: output)
    }
    func stopListening() { benchProbe.stopListening() }
    func preview(track: Track, range: Range<Double>) async throws { try await benchProbe.preview(track: track, range: range) }
    func stopPreview() { benchProbe.stopPreview() }
}

public struct ProbeTimeline: Sendable {
    public let outputOrigin: UInt64
    public let mediaOrigin, rate, sampleRate: Double
    public let delayFrames: Int
    public init(outputOrigin: UInt64, mediaOrigin: Double, rate: Double, sampleRate: Double, delayFrames: Int = 0) {
        self.outputOrigin = outputOrigin
        self.mediaOrigin = mediaOrigin
        self.rate = rate
        self.sampleRate = sampleRate
        self.delayFrames = delayFrames
    }
    public func media(at frame: UInt64) -> Double {
        mediaOrigin + (Double(Int64(bitPattern: frame &- outputOrigin)) - Double(delayFrames)) * rate / sampleRate
    }
}

private struct BenchHistory {
    let timeline: ProbeTimeline
    let reliable: Bool
    let epoch, dropped: UInt64
    let capacity: Int
    var end, dryStart: UInt64
    var start: UInt64 { max(timeline.outputOrigin, end > UInt64(capacity) ? end - UInt64(capacity) : 0) }
    private var left, right: [Float]
    private var dryL = [Float](), dryR = [Float]()

    init(_ h: ProbeSlabs.Header) {
        epoch = h.epoch
        dropped = h.dropped
        timeline = ProbeTimeline(outputOrigin: h.start, mediaOrigin: h.mediaOrigin, rate: h.rate,
                                 sampleRate: h.sampleRate, delayFrames: h.delayFrames)
        reliable = h.reliable
        end = h.start
        dryStart = h.start
        capacity = Int(h.sampleRate * 4)
        left = .init(repeating: 0, count: capacity)
        right = .init(repeating: 0, count: capacity)
    }

    func continues(_ h: ProbeSlabs.Header) -> Bool {
        end == h.start && h.epoch == epoch && dropped == h.dropped && reliable == h.reliable &&
        h.rate == timeline.rate && h.sampleRate == timeline.sampleRate &&
        h.delayFrames == timeline.delayFrames &&
        (!reliable || abs(timeline.media(at: end) - h.mediaOrigin) < 0.5 / h.sampleRate)
    }

    mutating func append(_ h: ProbeSlabs.Header, pcm: UnsafePointer<Float>) {
        if h.hasDry && dryL.isEmpty {
            let dryCap = capacity + Int(ceil(h.sampleRate * 0.05)) + 1
            dryL = .init(repeating: 0, count: dryCap)
            dryR = dryL
        }
        for j in 0..<h.count {
            let i = Int(end % UInt64(capacity))
            left[i] = pcm[j]
            right[i] = pcm[ProbeSlabs.frames + j]
            if h.hasDry {
                let k = Int(end % UInt64(dryL.count))
                dryL[k] = pcm[ProbeSlabs.frames * 2 + j]
                dryR[k] = pcm[ProbeSlabs.frames * 3 + j]
            }
            end += 1
        }
        if !h.hasDry { dryStart = end }
        else if end > UInt64(dryL.count) { dryStart = max(dryStart, end - UInt64(dryL.count)) }
    }

    func samples(_ source: BenchSource, at frame: UInt64, count: Int) -> [Float] {
        guard frame >= start, frame + UInt64(count) <= end else { return [] }
        return (0..<count).map { j in
            let i = (Int(frame % UInt64(capacity)) + j) % capacity
            switch source {
            case .left: return left[i]
            case .right: return right[i]
            case .mid: return (left[i] + right[i]) * 0.5
            case .side: return (left[i] - right[i]) * 0.5
            }
        }
    }

    func slice(at frame: UInt64, count: Int, track: UUID?) -> BenchSlice {
        let mediaStart = timeline.media(at: frame)
        let mediaEnd = timeline.media(at: frame + UInt64(count))
        let mapped = reliable && track != nil && mediaStart.isFinite && mediaEnd.isFinite && mediaStart >= 0 && mediaEnd > mediaStart
        return BenchSlice(epoch: epoch, startOutputFrame: frame, frameCount: count, sampleRate: timeline.sampleRate,
            trackID: track, mediaStartSeconds: mapped ? mediaStart : nil, mediaEndSeconds: mapped ? mediaEnd : nil,
            isContinuityReliable: mapped, discontinuityReason: mapped ? nil : "Uncertain source mapping")
    }

    func excerpt(_ slice: BenchSlice, preset: CrossfeedPreset) throws -> PrivateExcerpt {
        let pre = Int(ceil(timeline.sampleRate * 0.05))
        guard slice.epoch == epoch, reliable, slice.isContinuityReliable, slice.frameCount > 0,
              slice.frameCount <= Int(timeline.sampleRate * 2), slice.startOutputFrame >= dryStart + UInt64(pre),
              slice.startOutputFrame < end, UInt64(slice.frameCount) <= end - slice.startOutputFrame,
              !dryL.isEmpty else { throw BenchError.uncertain }
        let first = slice.startOutputFrame - UInt64(pre)
        let n = pre + slice.frameCount
        let a = (0..<n).map { dryL[Int((first + UInt64($0)) % UInt64(dryL.count))] }
        let b = (0..<n).map { dryR[Int((first + UInt64($0)) % UInt64(dryR.count))] }
        return try PrivateExcerpt(left: a, right: b, sampleRate: timeline.sampleRate, preset: preset, preRollFrames: pre)
    }
}

private final class BenchChannel {
    let settings: BenchSettings
    var fft: RidgeFFT?
    var next: UInt64 = 0
    var trigger = ScopeTrigger()
    var rows: [(frame: UInt64, bins: [Float])] = []
    var held: BenchHistory?
    var lastDelivery: UInt64 = 0
    var isLive: Bool
    init(_ settings: BenchSettings, isLive: Bool = true) {
        self.settings = settings
        self.isLive = isLive
    }

    func analyze(_ history: BenchHistory, center: UInt64? = nil, id: UInt64,
                 library: UUID, track: UUID?) -> BenchFrame? {
        let fs = history.timeline.sampleRate
        if fft == nil {
            fft = RidgeFFT(sampleRate: fs, longMode: settings.longFFTMode)
            next = history.start
        }
        guard let fft else { return nil }
        let n = UInt64(fft.size)
        if next < history.start { next = history.start }
        while next + n <= history.end {
            let values = history.samples(settings.source, at: next, count: fft.size)
            rows.append((next + n / 2, fft.magnitudesDB(values)))
            next += UInt64(fft.hop)
        }
        rows.removeAll { $0.frame < history.start }
        let width = max(2, Int(fs * min(10, max(0.1, Double(settings.msPerDiv))) / 100))
        let available = Int(history.end - history.start)
        guard available >= width, !rows.isEmpty else { return nil }
        let first: UInt64
        if let center {
            guard center >= history.start, center < history.end else { return nil }
            first = min(history.end - UInt64(width), max(history.start, center - min(center, UInt64(width / 2))))
        } else {
            guard history.end >= lastDelivery + UInt64(fs / 30), held == nil else { return nil }
            lastDelivery = history.end
            let length = min(available, width + Int(fs * 0.04))
            let origin = history.end - UInt64(length)
            let values = history.samples(settings.source, at: origin, count: length)
            guard let offset = trigger.start(in: values, origin: origin, width: width, sampleRate: fs, settings: settings) else { return nil }
            first = origin + UInt64(offset)
            if settings.isHeld || trigger.frozen { held = history }
        }
        let frame = center ?? (first + UInt64(width / 2))
        let trace = history.samples(settings.source, at: first, count: width)
        let slice = history.slice(at: first, count: width, track: track)
        let selection: MusicSelection?
        if let track, slice.isContinuityReliable,
           let mStart = slice.mediaStartSeconds,
           let mEnd = slice.mediaEndSeconds,
           mEnd > mStart {
            selection = MusicSelection(libraryID: library, trackID: track,
                mediaRange: mStart..<mEnd, editionID: nil)
        } else { selection = nil }
        let nearest = rows.min { abs(Double($0.frame) - Double(frame)) < abs(Double($1.frame) - Double(frame)) }!
        // Order ridges newest-first (index 0 = foremost ridge) matching BenchGeometry.obliqueRidgePolygon.
        let visible = Array(rows.suffix(48).reversed())
        return BenchFrame(frameID: id, epoch: history.epoch, outputFrameIndex: frame, sampleRate: fs,
            source: settings.source, triggerLocked: center == nil && trigger.locked,
            triggerCrossingOffset: center == nil ? trigger.crossingOffset : nil,
            cycleJitterSamples: center == nil ? trigger.jitter : nil, scopeSamples: trace, fftMagnitudesDB: nearest.bins,
            fftSize: fft.size, fftBinSpacingHz: fft.binSpacingHz, waterfallRidges: visible.map(\.bins),
            ridgeTimestamps: visible.map { Double($0.frame) / fs }, droppedGapCount: history.dropped,
            isUncertainMapping: !slice.isContinuityReliable, activeSelection: selection, slice: slice)
    }
}

/// All mutable measurement state, including frozen snapshots, belongs to queue.
private final class BenchWorker: @unchecked Sendable {
    let queue = DispatchQueue(label: "SonoKeep.Bench", qos: .userInitiated)
    let slabs: ProbeSlabs
    var timer: DispatchSourceTimer?
    var channels: [UUID: BenchChannel] = [:]
    var history: BenchHistory?
    var epoch: UInt64 = 0, generation: UInt64 = 0, frameID: UInt64 = 0
    var library = UUID()
    var track: UUID?
    var send: (@Sendable (UUID, BenchFrame) -> Void)?
    private let timerActiveFlag = CompatAtomicBool(false)
    private let timerWakeCount = CompatAtomicUInt64(0)

    var isTimerActive: Bool { timerActiveFlag.load(ordering: .acquiring) }
    var wakeCount: UInt64 { timerWakeCount.load(ordering: .acquiring) }
    var hasLiveChannels: Bool { channels.values.contains { $0.isLive && $0.held == nil } }

    init(_ slabs: ProbeSlabs) { self.slabs = slabs }
    deinit { timer?.cancel() }

    @discardableResult
    func reset() -> [UUID] {
        history = nil
        var releasedHeldTokens: [UUID] = []
        var nextChannels: [UUID: BenchChannel] = [:]
        nextChannels.reserveCapacity(channels.count)
        for (token, existing) in channels {
            let wasHeld = existing.held != nil
            if wasHeld {
                releasedHeldTokens.append(token)
            }
            nextChannels[token] = BenchChannel(existing.settings, isLive: wasHeld ? true : existing.isLive)
        }
        channels = nextChannels
        syncPollingState()
        return releasedHeldTokens
    }

    func setLive(_ token: UUID, live: Bool) {
        guard let channel = channels[token] else { return }
        channel.isLive = live
        syncPollingState()
    }

    func syncPollingState() {
        if hasLiveChannels {
            slabs.enable(epoch: epoch)
            if timer == nil {
                let source = DispatchSource.makeTimerSource(queue: queue)
                source.schedule(deadline: .now(), repeating: .milliseconds(6), leeway: .milliseconds(1))
                source.setEventHandler { [weak self] in
                    guard let self else { return }
                    let prev = self.timerWakeCount.load(ordering: .relaxed)
                    self.timerWakeCount.store(prev &+ 1, ordering: .releasing)
                    self.drain()
                }
                timer = source
                timerActiveFlag.store(true, ordering: .releasing)
                source.resume()
            }
        } else {
            if let active = timer {
                active.cancel()
                timer = nil
            }
            timerActiveFlag.store(false, ordering: .releasing)
            slabs.enable(epoch: 0)
        }
    }

    func drain() {
        var changed = false
        slabs.drain { h, pcm in
            guard h.epoch == epoch, h.generation == generation, (8000...1_536_000).contains(h.sampleRate) else { return }
            if history?.continues(h) != true {
                history = BenchHistory(h)
                channels = channels.mapValues { existing in
                    guard existing.held == nil else { return existing }
                    return BenchChannel(existing.settings, isLive: existing.isLive)
                }
            }
            history?.append(h, pcm: pcm)
            changed = true
        }
        guard changed, let history else { return }
        for (token, channel) in channels where channel.isLive && channel.held == nil {
            frameID &+= 1
            if let frame = channel.analyze(history, id: frameID, library: library, track: track) { send?(token, frame) }
        }
        syncPollingState()
    }

    func hold(_ frame: UInt64) throws -> (slice: BenchSlice, token: UUID) {
        for (token, channel) in channels {
            guard let h = channel.held ?? history, frame >= h.start, frame < h.end else { continue }
            frameID &+= 1
            guard let result = channel.analyze(h, center: frame, id: frameID, library: library, track: track) else { continue }
            channel.held = h
            syncPollingState()
            send?(token, result)
            let maxLen = min(Int(h.end - h.start), Int(h.timeline.sampleRate * 2))
            var first = min(h.end - UInt64(maxLen), max(h.start, frame - min(frame, UInt64(maxLen / 2))))
            let pre = UInt64(ceil(h.timeline.sampleRate * 0.05))
            if h.dryStart + pre < h.end {
                first = max(first, h.dryStart + pre)
            }
            let n = max(1, min(maxLen, Int(h.end - first)))
            return (h.slice(at: first, count: n, track: track), token)
        }
        throw BenchError.stale
    }
}

@MainActor public final class BenchProbeEngine: BenchProbing, PrivatePreviewing {
    private let worker: BenchWorker
    private let replay: PrivatePCMSource
    private var observers: [UUID: @MainActor @Sendable (BenchFrame) -> Void] = [:]
    private var liveObservers: Set<UUID> = []
    private var heldObservers: Set<UUID> = []
    private var observerMutationCount: UInt64 = 0
    private var epoch: UInt64 = 1, lease: UInt64 = 0, generation: UInt64 = 0
    private var library = UUID(), track: UUID?
    var outputRate: () -> Double? = { nil }
    var isProtectedOutput: () -> Bool = { false }
    var ensurePrivateOutputRunning: (@MainActor (Double) throws -> Void)?
    var onPrivateOutputStopped: (@MainActor () -> Void)?
    var slabs: ProbeSlabs { worker.slabs }
    var privateReplay: PrivatePCMSource { replay }
    public init() {
        worker = BenchWorker(ProbeSlabs())
        replay = PrivatePCMSource()
    }
    init(slabs: ProbeSlabs, replay: PrivatePCMSource) {
        worker = BenchWorker(slabs)
        self.replay = replay
    }

    public func setLibraryID(_ id: UUID) {
        guard library != id else { return }
        library = id
        reset(track: nil, generation: generation)
    }

    func reset(track: UUID?, generation: UInt64) {
        stopListening()
        self.track = track
        self.generation = generation
        epoch &+= 1
        observerMutationCount &+= 1
        if !heldObservers.isEmpty {
            for token in heldObservers where observers[token] != nil {
                liveObservers.insert(token)
            }
            heldObservers.removeAll()
        }
        worker.slabs.enable(epoch: 0)
        let nextEpoch = epoch
        let mutation = observerMutationCount
        if !liveObservers.isEmpty { worker.slabs.enable(epoch: nextEpoch) }
        worker.queue.async { [weak self, worker, epoch = nextEpoch, library, mutation] in
            worker.epoch = epoch
            worker.track = track
            worker.generation = generation
            worker.library = library
            let releasedHeldTokens = worker.reset()
            guard !releasedHeldTokens.isEmpty else { return }
            Task { @MainActor [weak self] in
                guard let self, self.epoch == epoch, self.observerMutationCount == mutation else { return }
                for token in releasedHeldTokens where self.observers[token] != nil {
                    self.liveObservers.insert(token)
                }
            }
        }
    }

    public func armDifference(_ armed: Bool) {
        let effective = armed && !isProtectedOutput()
        worker.slabs.armDifference(effective)
        if !effective { stopListening() }
    }

    public func observeBench(_ settings: BenchSettings, receive: @escaping @MainActor @Sendable (BenchFrame) -> Void) -> UUID {
        observeBench(settings, live: true, receive: receive)
    }

    public func observeBench(_ settings: BenchSettings, live: Bool, receive: @escaping @MainActor @Sendable (BenchFrame) -> Void) -> UUID {
        let token = UUID()
        observers[token] = receive
        if live {
            liveObservers.insert(token)
            worker.slabs.enable(epoch: epoch)
        }
        let currentEpoch = epoch
        worker.queue.async { [weak self, worker, epoch = currentEpoch] in
            worker.epoch = epoch
            worker.channels[token] = BenchChannel(settings, isLive: live)
            worker.send = { [weak self] token, frame in
                Task { @MainActor in
                    guard let self, self.epoch == frame.epoch else { return }
                    self.observers[token]?(frame)
                }
            }
            worker.syncPollingState()
        }
        return token
    }

    public func setBenchObserverLive(_ token: UUID, live: Bool) {
        guard observers[token] != nil else { return }
        observerMutationCount &+= 1
        if live {
            liveObservers.insert(token)
            worker.slabs.enable(epoch: epoch)
        } else {
            liveObservers.remove(token)
            if liveObservers.isEmpty {
                worker.slabs.enable(epoch: 0)
            }
        }
        worker.queue.async { [worker] in
            worker.setLive(token, live: live)
        }
    }

    public func removeBenchObserver(_ token: UUID) {
        observers[token] = nil
        liveObservers.remove(token)
        heldObservers.remove(token)
        observerMutationCount &+= 1
        if observers.isEmpty {
            worker.slabs.enable(epoch: 0)
            worker.slabs.armDifference(false)
            epoch &+= 1
            stopListening()
        } else if liveObservers.isEmpty {
            worker.slabs.enable(epoch: 0)
        }
        worker.queue.async { [worker] in
            worker.channels[token] = nil
            worker.syncPollingState()
            if worker.channels.isEmpty {
                worker.history = nil
                worker.send = nil
            }
        }
    }

    public func holdBench(at outputFrame: UInt64) async throws -> BenchSlice {
        let (result, token) = try await withCheckedThrowingContinuation { (c: CheckedContinuation<(slice: BenchSlice, token: UUID), Error>) in
            worker.queue.async { [worker] in c.resume(with: Result { try worker.hold(outputFrame) }) }
        }
        guard result.epoch == epoch else { throw BenchError.stale }
        if observers[token] != nil {
            heldObservers.insert(token)
        }
        return result
    }

    public func listen(_ slice: BenchSlice, preset: CrossfeedPreset, output: CrossfeedListen) async throws {
        guard !isProtectedOutput(), slice.epoch == epoch, outputRate() == slice.sampleRate else {
            throw BenchError.unavailable
        }
        lease &+= 1
        let request = lease
        let pcm = try await withCheckedThrowingContinuation { (c: CheckedContinuation<StereoExcerpt, Error>) in
            worker.queue.async { [worker] in
                c.resume(with: Result {
                    for h in worker.channels.values.compactMap(\.held) + [worker.history].compactMap({ $0 }) {
                        if let excerpt = try? h.excerpt(slice, preset: preset) { return excerpt[output] }
                    }
                    throw BenchError.uncertain
                })
            }
        }
        try Task.checkCancellation()
        guard !isProtectedOutput(), request == lease, outputRate() == slice.sampleRate else { throw BenchError.stale }
        try ensurePrivateOutputRunning?(slice.sampleRate)
        do {
            try replay.play(pcm)
        } catch {
            if !replay.isActive && (error as? BenchError) != .busy {
                onPrivateOutputStopped?()
            }
            throw error
        }
    }

    public func preview(track: Track, range: Range<Double>) async throws {
        guard !isProtectedOutput(), let fs = outputRate() else { throw BenchError.unavailable }
        lease &+= 1
        let request = lease
        let pcm = try await Task.detached { try PrivateExcerpt.decode(track: track, range: range, sampleRate: fs) }.value
        try Task.checkCancellation()
        guard !isProtectedOutput(), request == lease, outputRate() == fs else { throw BenchError.stale }
        try ensurePrivateOutputRunning?(fs)
        do {
            try replay.play(pcm)
        } catch {
            if !replay.isActive && (error as? BenchError) != .busy {
                onPrivateOutputStopped?()
            }
            throw error
        }
    }

    /// Renders and plays a safety-capped (`<= -24 dBFS`) EarMatch psychoacoustic probe through
    /// the isolated `PrivatePCMSource` output path without affecting queue or play history.
    public func previewEarMatch(_ config: EarMatchProbeConfig) async throws {
        guard !isProtectedOutput(), let fs = outputRate(), fs >= 8_000.0 else { throw BenchError.unavailable }
        lease &+= 1
        let request = lease
        let pcm = try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return EarMatchSweepGenerator.stereoExcerpt(config: config, sampleRate: fs)
        }.value
        try Task.checkCancellation()
        guard !isProtectedOutput(), request == lease, outputRate() == fs else { throw BenchError.stale }
        try ensurePrivateOutputRunning?(fs)
        do {
            try replay.play(pcm)
        } catch {
            if !replay.isActive && (error as? BenchError) != .busy {
                onPrivateOutputStopped?()
            }
            throw error
        }
    }

    public func stopListening() {
        lease &+= 1
        replay.stop()
        onPrivateOutputStopped?()
    }
    public func stopPreview() { stopListening() }

    /// Synchronizes on the analysis worker queue and forces an immediate drain pass (deterministic test helper).
    internal func drainNowForTesting() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            worker.queue.async { [worker] in
                worker.drain()
                c.resume()
            }
        }
    }

    internal var isPollingTimerActiveForTesting: Bool {
        worker.queue.sync { worker.isTimerActive }
    }

    internal var pollingWakeCountForTesting: UInt64 {
        worker.queue.sync { worker.wakeCount }
    }
}
