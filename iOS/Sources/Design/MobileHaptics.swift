import UIKit

/// Subtle tactile feedback confirming intentional user actions on iPhone and iPad.
/// Respects Reduce Motion so motion-sensitive users never receive unwanted haptics.
@MainActor
public enum MobileHaptics {
    /// Global switch allowing tests or future user settings to mute haptics.
    public static var isEnabled: Bool = true

    /// Returns true when haptics are permitted under current accessibility settings.
    public static func shouldPlay(reduceMotion: Bool? = nil) -> Bool {
        guard isEnabled else { return false }
        let reduceMotionActive = reduceMotion ?? UIAccessibility.isReduceMotionEnabled
        return !reduceMotionActive
    }

    /// Subtle confirmation when toggling a track's loved state.
    public static func loveToggled(isLoved: Bool, reduceMotion: Bool? = nil) {
        guard shouldPlay(reduceMotion: reduceMotion) else { return }
        let generator = UIImpactFeedbackGenerator(style: isLoved ? .light : .soft)
        generator.prepare()
        generator.impactOccurred(intensity: isLoved ? 0.75 : 0.55)
    }

    /// Subtle confirmation when adding one or more tracks to the playback queue.
    public static func queueAdded(reduceMotion: Bool? = nil) {
        guard shouldPlay(reduceMotion: reduceMotion) else { return }
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.prepare()
        generator.impactOccurred(intensity: 0.65)
    }

    /// Confirmation when Mac pairing completes successfully.
    public static func pairingSucceeded(reduceMotion: Bool? = nil) {
        guard shouldPlay(reduceMotion: reduceMotion) else { return }
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.success)
    }

    /// Confirmation when a sleep timer duration or End of Song is set.
    public static func sleepTimerSet(reduceMotion: Bool? = nil) {
        guard shouldPlay(reduceMotion: reduceMotion) else { return }
        let generator = UIImpactFeedbackGenerator(style: .soft)
        generator.prepare()
        generator.impactOccurred(intensity: 0.7)
    }

    /// Confirmation when an error occurs (playback failure, pairing failure, storage full).
    public static func error(reduceMotion: Bool? = nil) {
        guard shouldPlay(reduceMotion: reduceMotion) else { return }
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.error)
    }

    /// Subtle confirmation when a drag-and-drop transfer lands on a library or playlist target.
    public static func dropAccepted(reduceMotion: Bool? = nil) {
        guard shouldPlay(reduceMotion: reduceMotion) else { return }
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.prepare()
        generator.impactOccurred(intensity: 0.7)
    }

    /// Subtle confirmation for discrete settings selections (accent, theme, app icon).
    public static func selectionConfirmed(reduceMotion: Bool? = nil) {
        guard shouldPlay(reduceMotion: reduceMotion) else { return }
        let generator = UISelectionFeedbackGenerator()
        generator.prepare()
        generator.selectionChanged()
    }
}
