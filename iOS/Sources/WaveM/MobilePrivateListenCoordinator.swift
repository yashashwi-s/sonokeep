import AVFoundation
import SonoKeepAudio
import SonoKeepCore

/// Shared by all windows using this player. The controller owns the one
/// authoritative queue snapshot, including any older nested ABX context.
@MainActor
final class MobilePrivateListenCoordinator {
    struct Lease: Equatable {
        fileprivate let token: UUID
    }

    private unowned let player: MobilePlaybackController
    var isActive: Bool { active != nil }
    private var active: Lease?
    private var previousProgress: ((Double, Double) -> Void)?
    private var restoring: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var onLoss: (() -> Void)?
    private var observers: [NSObjectProtocol] = []

    init(player: MobilePlaybackController) {
        self.player = player
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                if name == AVAudioSession.routeChangeNotification,
                   let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                   raw == AVAudioSession.RouteChangeReason.categoryChange.rawValue
                       || raw == AVAudioSession.RouteChangeReason.routeConfigurationChange.rawValue { return }
                Task { @MainActor in self?.cancel() }
            })
        }
    }

    deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }

    func owns(_ lease: Lease) -> Bool {
        active == lease && player.containsAudition(lease.token)
    }

    func acquire(onLoss: @escaping () -> Void = {}) async throws -> Lease {
        await restoring?.value
        try Task.checkCancellation()
        guard active == nil, !player.hasPrivateAudition, !player.engine.isEngineLoopArmed,
              player.engine.practiceDrive == .unity, !player.isChangingPracticeLoop else { throw MobileMusicError.busy }
        let lease = Lease(token: player.beginPrivateAudition())
        active = lease
        self.onLoss = onLoss
        previousProgress = player.engine.onPrivateAuditionProgressUpdated
        player.engine.onPrivateAuditionProgressUpdated = nil
        return lease
    }

    func expire(_ lease: Lease, after seconds: Double) {
        guard owns(lease) else { return }
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.release(lease)
        }
    }

    func release(_ lease: Lease) {
        guard active == lease else { return }
        active = nil
        timeout?.cancel()
        player.engine.onPrivateAuditionProgressUpdated = previousProgress
        previousProgress = nil
        player.engine.stopListening()
        let callback = onLoss
        onLoss = nil
        callback?()
        guard player.containsAudition(lease.token) else { return }
        player.stopPrivateAuditionAudio()
        restoring = Task { [player] in
            await player.endPrivateAudition(token: lease.token)
        }
    }

    func cancel() { if let active { release(active) } }
    func waitForRestoration() async { await restoring?.value }
}
