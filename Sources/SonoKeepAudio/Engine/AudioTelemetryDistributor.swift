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
    /// Ticks since the last new sound. A page on a television or a phone keeps asking while the music is paused, for hours.
    private var quietTicks = 0
    private var isSlow = false
    /// The meters have sunk to the bottom long before this: five seconds.
    static let quietTicksBeforeSlow = 150
    /// The buffer of the tap holds 170 ms at 384 kHz, so the first sound after a pause is measured completely.
    private static let slowNanoseconds = 150_000_000

    internal init(tap: AudioTelemetryTap) { self.tap = tap }

    deinit { timer?.cancel() }

    public var observerCount: Int { lock.withLock { observers.count } }
    public var isRunning: Bool { lock.withLock { timer != nil } }
    var isSlowForTesting: Bool { lock.withLock { isSlow } }
    public var latestSnapshot: AudioMeterSnapshot { lock.withLock { latest } }

    public func addObserver(_ observer: @escaping Observer) -> ObserverToken {
        lock.withLock {
            let token = ObserverToken()
            observers[token] = observer
            if !latest.isAvailable || isSlow { scheduleDeliveryLocked() }
            if timer == nil, let tap {
                tap.beginDistribution()
                let source = DispatchSource.makeTimerSource(queue: queue)
                quietTicks = 0
                isSlow = false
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
            quietTicks = 0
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
            let hasNewSound = tap.hasUnreadSound
            let frame = tap.consumeDistributedFrame()
            quietTicks = hasNewSound ? 0 : min(quietTicks + 1, Self.quietTicksBeforeSlow)
            let slow = quietTicks >= Self.quietTicksBeforeSlow
            if slow != isSlow {
                isSlow = slow
                let nanoseconds = slow ? Self.slowNanoseconds : 1_000_000_000 / 30
                timer?.schedule(
                    deadline: .now() + .nanoseconds(nanoseconds), repeating: .nanoseconds(nanoseconds),
                    leeway: .milliseconds(slow ? 15 : 2)
                )
            }
            if (slow || !frame.isAvailable) && frame == latest { return }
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
