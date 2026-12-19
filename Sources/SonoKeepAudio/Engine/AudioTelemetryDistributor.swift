import Foundation

/// One per engine, accessed through telemetryTap.distributor. Subscribe only while visible
/// and playing. Observers receive the same frame on the main queue. Slow UI coalesces to
/// the latest frame without preventing the analyzer queue from draining PCM.
public final class AudioTelemetryDistributor: @unchecked Sendable {
    public typealias ObserverToken = UUID
    public typealias Observer = @MainActor @Sendable (AudioMeterSnapshot) -> Void

    private weak var tap: AudioTelemetryTap?
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "SonoKeep.telemetry", qos: .userInitiated)
    private var observers: [ObserverToken: Observer] = [:]
    private var timer: DispatchSourceTimer?
    private var latest = AudioMeterSnapshot.silent
    private var deliveryPending = false

    internal init(tap: AudioTelemetryTap) { self.tap = tap }

    deinit { timer?.cancel() }

    public var observerCount: Int { lock.withLock { observers.count } }
    public var isRunning: Bool { lock.withLock { timer != nil } }
    public var latestSnapshot: AudioMeterSnapshot { lock.withLock { latest } }

    public func addObserver(_ observer: @escaping Observer) -> ObserverToken {
        lock.withLock {
            let token = ObserverToken()
            observers[token] = observer
            if !latest.isAvailable { scheduleDeliveryLocked() }
            if timer == nil, let tap {
                tap.beginDistribution()
                let source = DispatchSource.makeTimerSource(queue: queue)
                source.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / 30), leeway: .milliseconds(2))
                source.setEventHandler { [weak self] in self?.consume() }
                timer = source
                source.resume()
            }
            return token
        }
    }

    public func removeObserver(_ token: ObserverToken) {
        lock.withLock {
            guard observers.removeValue(forKey: token) != nil, observers.isEmpty else { return }
            timer?.cancel()
            timer = nil
            tap?.endDistribution()
            latest = .silent
        }
    }

    public func resetPeaks() {
        lock.withLock {
            tap?.resetPeaks()
            latest.clearPeaks()
        }
    }

    private func consume() {
        lock.withLock {
            guard timer != nil else { return }
            guard let tap else {
                timer?.cancel()
                timer = nil
                return
            }
            let frame = tap.consumeDistributedFrame()
            if !frame.isAvailable && frame == latest { return }
            latest = frame
            scheduleDeliveryLocked()
        }
    }

    private func scheduleDeliveryLocked() {
        guard !deliveryPending else { return }
        deliveryPending = true
        DispatchQueue.main.async { [weak self] in self?.deliver() }
    }

    @MainActor private func deliver() {
        let (frame, callbacks) = lock.withLock {
            deliveryPending = false
            return (latest, observers)
        }
        for callback in callbacks.values { callback(frame) }
    }
}
