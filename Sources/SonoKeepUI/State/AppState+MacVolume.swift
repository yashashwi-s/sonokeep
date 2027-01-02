import Foundation
import SonoKeepAudio

/// Whose volume the slider, the keys and the remote control change: SonoKeep's own, as in a browser's player, or the Mac's.
extension AppState {
    static let usesMacVolumeKey = "sonokeep.volumeSliderMovesMac.v1"

    private var main: AppState { primaryState ?? self }

    var wantsMacVolume: Bool { UserDefaults.standard.bool(forKey: Self.usesMacVolumeKey) }

    /// An output without a volume macOS could set keeps SonoKeep's own.
    var usesMacVolume: Bool { wantsMacVolume && main.playbackEngine.systemOutputVolume.level != nil }

    /// What the slider shows.
    public var shownVolume: Float {
        usesMacVolume ? (main.playbackEngine.systemOutputVolume.level ?? volume) : volume
    }

    /// Up or down by a step. Turning the volume while muted means to hear it.
    public func changeVolume(by step: Float) {
        if isMuted { isMuted = false }
        setVolume(AppVolumeFormatter.stepVolume(shownVolume, delta: step))
    }

    func setWantsMacVolume(_ wanted: Bool) {
        guard wanted != wantsMacVolume else { return }
        UserDefaults.standard.set(wanted, forKey: Self.usesMacVolumeKey)
        objectWillChange.send()
        handVolumeToMacIfNeeded()
    }

    /// With the Mac's volume SonoKeep itself plays at full level, so nothing is turned down twice, and exclusive output stays
    /// bit-perfect. Also asked for after another output was chosen, which had its own level in the app.
    func handVolumeToMacIfNeeded() {
        let main = main
        guard main.usesMacVolume, main.volume < 1, !main.isHandingVolumeToMac else { return }
        main.isHandingVolumeToMac = true
        let output = main.playbackEngine.activeOutputDevice?.uid
        Task { @MainActor in
            await main.playbackEngine.handVolumeToSystem()
            main.isHandingVolumeToMac = false
            // Another output meanwhile: that one was not turned down.
            guard main.playbackEngine.activeOutputDevice?.uid == output else { return main.handVolumeToMacIfNeeded() }
            main.volume = 1
        }
    }
}
