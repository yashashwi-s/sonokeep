import CoreHaptics
import UIKit

/// Positions are unwrapped tooth coordinates. Quantize with a Schmitt trigger so
/// the input and the displayed engraving agree even if output is muted.
@MainActor
final class MechanicalDetents {
    static let teeth = 60
    struct Pulse: Equatable {
        let intensity: Float
        let sharpness: Float
    }
    private var tooth: Int?
    private var lastTime = -Double.infinity
    private var lastPulse = -Double.infinity
    private var engine: CHHapticEngine?
    private var engineGeneration: UInt64 = 0
    private var running = false
    private let sink: ((Pulse) -> Void)?
    private let fallback: @MainActor () -> Void
    private let supportsHaptics: Bool
    private let policy: @MainActor () -> MobileHapticsPolicy

    init(supportsHaptics: Bool = CHHapticEngine.capabilitiesForHardware().supportsHaptics,
         policy: (@MainActor () -> MobileHapticsPolicy)? = nil,
         fallback: (@MainActor () -> Void)? = nil,
         sink: ((Pulse) -> Void)? = nil) {
        self.supportsHaptics = supportsHaptics
        self.policy = policy ?? { MobileHaptics.policy }
        self.fallback = fallback ?? { MobileHaptics.selectionConfirmed() }
        self.sink = sink
    }

    func prepare() {
        guard sink == nil, supportsHaptics, MobileHaptics.shouldPlay(), policy() != .off, !running else { return }
        do {
            if engine == nil {
                let unit = try CHHapticEngine()
                engineGeneration &+= 1
                let generation = engineGeneration
                unit.playsHapticsOnly = true
                unit.isAutoShutdownEnabled = true
                unit.stoppedHandler = { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.engineGeneration == generation else { return }
                        self.running = false
                    }
                }
                unit.resetHandler = { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.engineGeneration == generation else { return }
                        self.running = false
                        self.engine = nil
                    }
                }
                engine = unit
            }
            try engine?.start()
            running = true
        } catch {
            running = false
            engineGeneration &+= 1
            engine = nil
        }
    }

    func stop() {
        engineGeneration &+= 1
        running = false
        let activeEngine = engine
        engine = nil
        activeEngine?.stop(completionHandler: { _ in })
    }

    func reset() { tooth = nil }

    func crossDetent(from: Int, to: Int, endpoint: Bool, at time: TimeInterval) {
        crossDetent(from: Double(from), to: Double(to), endpoint: endpoint, at: time)
    }

    @discardableResult
    func crossDetent(from: Double, to: Double, endpoint: Bool,
                     at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Int {
        guard time.isFinite, time >= lastTime, abs(from) < 1e12, abs(to) < 1e12 else { return tooth ?? 0 }
        lastTime = time
        let old = tooth ?? Int(from.rounded())
        tooth = old
        guard abs(to - Double(old)) >= 0.6 || endpoint else { return old }
        let next = Int(to.rounded())
        guard old != next else { return old }
        tooth = next // Consume skipped crossings even during cooldown.
        let major = endpoint || next.isMultiple(of: 10)
        let mode = policy()
        guard MobileHaptics.shouldPlay(), mode != .off, mode != .reduced || major,
              time - lastPulse >= 1.0 / 15 else { return next }
        lastPulse = time
        let strength: Float = endpoint ? 0.60 : major ? 0.42 : 0.20
        let pulse = Pulse(intensity: mode == .reduced ? min(strength, 0.25) : strength,
                          sharpness: endpoint ? 0.30 : major ? 0.45 : 0.65)
        if let sink { sink(pulse) }
        else { emit(pulse) }
        return next
    }

    private func emit(_ pulse: Pulse) {
        for attempt in 0..<2 {
            prepare()
            guard let engine, running else {
                fallback()
                return
            }
            do {
                let event = CHHapticEvent(eventType: .hapticTransient, parameters: [
                    .init(parameterID: .hapticIntensity, value: pulse.intensity),
                    .init(parameterID: .hapticSharpness, value: pulse.sharpness)
                ], relativeTime: 0)
                let pattern = try CHHapticPattern(events: [event], parameters: [])
                try engine.makePlayer(with: pattern).start(atTime: CHHapticTimeImmediate)
                return
            } catch {
                running = false
                engineGeneration &+= 1
                self.engine = nil
                if attempt == 1 {
                    fallback()
                }
            }
        }
    }
}
