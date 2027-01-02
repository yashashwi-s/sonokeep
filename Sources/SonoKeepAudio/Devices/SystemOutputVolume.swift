import Combine
import Foundation

/// The volume macOS has for the output in use. Apart from the engine, because it changes with every press of a volume key, and only
/// the volume slider has to follow.
@MainActor
public final class SystemOutputVolume: ObservableObject {
    /// 0 to 1, as the keyboard and Control Center show it. `nil` while the output has no volume macOS could set.
    @Published public internal(set) var level: Float?

    public init() {}
}
