import UIKit

public enum MobileHapticsPolicy: String, CaseIterable, Sendable {
    case system, reduced, off

    public static let defaultsKey = "audio.sonokeep.mobile.hapticsPolicy.v1"
}

/// Tactile feedback is independent of the user's preference for less visual motion.
@MainActor
public enum MobileHaptics {
    /// Global switch allowing tests or future user settings to mute haptics.
    public static var isEnabled: Bool = true

    private static var cachedPolicy: MobileHapticsPolicy?
    private static var defaultsObserverToken: NSObjectProtocol?

    private static let softImpactGenerator = UIImpactFeedbackGenerator(style: .soft)
    private static let lightImpactGenerator = UIImpactFeedbackGenerator(style: .light)
    private static let mediumImpactGenerator = UIImpactFeedbackGenerator(style: .medium)
    private static let heavyImpactGenerator = UIImpactFeedbackGenerator(style: .heavy)
    private static let rigidImpactGenerator = UIImpactFeedbackGenerator(style: .rigid)
    private static let notificationGenerator = UINotificationFeedbackGenerator()
    private static let selectionGenerator = UISelectionFeedbackGenerator()

    private static func installDefaultsObserverIfNeeded() {
        guard defaultsObserverToken == nil else { return }
        defaultsObserverToken = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                cachedPolicy = nil
            }
        }
    }

    public static var policy: MobileHapticsPolicy {
        get {
            if let cachedPolicy { return cachedPolicy }
            installDefaultsObserverIfNeeded()
            let resolved = UserDefaults.standard.string(forKey: MobileHapticsPolicy.defaultsKey)
                .flatMap(MobileHapticsPolicy.init(rawValue:)) ?? .system
            cachedPolicy = resolved
            return resolved
        }
        set {
            installDefaultsObserverIfNeeded()
            cachedPolicy = newValue
            UserDefaults.standard.set(newValue.rawValue, forKey: MobileHapticsPolicy.defaultsKey)
        }
    }

    public static func shouldPlay(reduceMotion: Bool? = nil) -> Bool {
        isEnabled && policy != .off
    }

    private static func impactGenerator(for style: UIImpactFeedbackGenerator.FeedbackStyle) -> UIImpactFeedbackGenerator {
        switch style {
        case .soft: return softImpactGenerator
        case .light: return lightImpactGenerator
        case .medium: return mediumImpactGenerator
        case .heavy: return heavyImpactGenerator
        case .rigid: return rigidImpactGenerator
        @unknown default: return lightImpactGenerator
        }
    }

    private static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle, intensity: CGFloat) {
        let reduced = policy == .reduced
        let generator = impactGenerator(for: reduced ? .soft : style)
        generator.impactOccurred(intensity: reduced ? 0.25 : intensity)
    }

    /// Subtle confirmation when toggling a track's loved state.
    public static func loveToggled(isLoved: Bool, reduceMotion: Bool? = nil) {
        guard shouldPlay(reduceMotion: reduceMotion) else { return }
        impact(isLoved ? .light : .soft, intensity: isLoved ? 0.75 : 0.55)
    }

    /// Subtle confirmation when adding one or more tracks to the playback queue.
    public static func queueAdded(reduceMotion: Bool? = nil) {
        guard shouldPlay(reduceMotion: reduceMotion) else { return }
        impact(.light, intensity: 0.65)
    }

    /// Confirmation when Mac pairing completes successfully.
    public static func pairingSucceeded(reduceMotion: Bool? = nil) {
        guard shouldPlay(reduceMotion: reduceMotion) else { return }
        if policy == .reduced { return impact(.soft, intensity: 0.25) }
        notificationGenerator.notificationOccurred(.success)
    }

    /// Confirmation when a sleep timer duration or End of Song is set.
    public static func sleepTimerSet(reduceMotion: Bool? = nil) {
        guard shouldPlay(reduceMotion: reduceMotion) else { return }
        impact(.soft, intensity: 0.7)
    }

    /// Confirmation when an error occurs (playback failure, pairing failure, storage full).
    public static func error(reduceMotion: Bool? = nil) {
        guard shouldPlay(reduceMotion: reduceMotion) else { return }
        if policy == .reduced { return impact(.soft, intensity: 0.25) }
        notificationGenerator.notificationOccurred(.error)
    }

    /// Subtle confirmation when a drag-and-drop transfer lands on a library or playlist target.
    public static func dropAccepted(reduceMotion: Bool? = nil) {
        guard shouldPlay(reduceMotion: reduceMotion) else { return }
        impact(.medium, intensity: 0.7)
    }

    /// Subtle confirmation for discrete settings selections (accent, theme, app icon).
    public static func selectionConfirmed(reduceMotion: Bool? = nil) {
        guard shouldPlay(reduceMotion: reduceMotion) else { return }
        if policy == .reduced { return impact(.soft, intensity: 0.25) }
        selectionGenerator.selectionChanged()
    }
}
