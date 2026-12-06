import Foundation
import SwiftUI

/// Isolated high-frequency playback timeline state so only seekbars, timestamps,
/// and synced lyrics re-render during playback — never the main library views or track table.
@MainActor
public final class PlaybackProgressState: ObservableObject {
    @Published public var currentTimeSeconds: Double = 0
    @Published public var durationSeconds: Double = 0
    @Published public var currentWaveform: [Float] = []

    public init() {}
}
