import Combine
import Foundation
import SonoKeepAudio
import SonoKeepCore

/// Shuffle, repeat, the volume, mute and the chosen output outlive Quit. They belong to the app and not to one library.
extension AppState {
    /// One write after the other, so that an older state never replaces a newer one.
    private static let keptPlayerSettingsWriter = DispatchQueue(label: "audio.sonokeep.kept-player-settings", qos: .userInitiated)

    private var keptPlayerSettingsURL: URL {
        appDataDirectory.appendingPathComponent(KeptPlayerSettings.fileName)
    }

    /// At the very start, before anything can be played: until then a song would sound at full level.
    func takeKeptPlayerSettings() {
        if let kept = KeptPlayerSettings.read(from: keptPlayerSettingsURL) {
            keptPlayerSettings = kept
            writtenPlayerSettings = kept
            repeatMode = kept.repeatMode
            shuffleMode = kept.shuffleMode
            isMuted = kept.isMuted
            // The chosen output is looked for a moment later. Until then the Mac's own is used.
            takeKeptVolume(atOutput: playbackEngine.activeOutputDevice?.uid)
        }
        let changes: [AnyPublisher<Void, Never>] = [
            $volume.map { _ in () }.eraseToAnyPublisher(),
            $isMuted.map { _ in () }.eraseToAnyPublisher(),
            $shuffleMode.map { _ in () }.eraseToAnyPublisher(),
            $repeatMode.map { _ in () }.eraseToAnyPublisher(),
            $activeOutputDevice.map { _ in () }.eraseToAnyPublisher(),
            $playbackStatus.map { _ in () }.eraseToAnyPublisher()
        ]
        Publishers.MergeMany(changes)
            .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.keepPlayerSettings() }
            .store(in: &cancellables)
    }

    /// Chooses the output of the last session again. This opens nothing and takes no exclusive access; Play does that.
    /// While it is not connected, the Mac's output is used without a word.
    func takeKeptOutput() async {
        guard let wanted = keptPlayerSettings.chosenOutputUID else { return }
        let deviceManager = playbackEngine.deviceManager
        let connected = await Task.detached(priority: .userInitiated) {
            deviceManager.enumerateOutputDevices().map(\.uid)
        }.value
        // Another one was picked meanwhile.
        guard keptPlayerSettings.chosenOutputUID == wanted, playbackEngine.chosenOutputDeviceUID == nil else { return }
        if let uid = keptPlayerSettings.output(among: connected) {
            // First the volume, then the output: a song that plays already must not reach it too loud.
            takeKeptVolume(atOutput: uid, onlyLower: playbackStatus != .stopped || internetRadioPlayer.isOn)
            let settings = preferences.perDeviceAudioSettings[uid] ?? PerDeviceAudioSettings(deviceUID: uid)
            if (try? playbackEngine.selectOutputDevice(uid: uid, settings: settings)) != nil {
                syncRadioOutputDevice()
                return
            }
            takeKeptVolume(atOutput: playbackEngine.activeOutputDevice?.uid, onlyLower: true)
        }
        outputToComeBack = wanted
        playbackEngine.waitForOutputDevice(uid: wanted)
    }

    /// Another output is used. The one that was away at the start must not get the level of the one that stood in for it. And
    /// until the listener sets the volume, an output heard before has its own level, as at the start: a DAC that is switched
    /// on later stayed at half the slider, and so was not bit-perfect after any start.
    func noteOutputChange(to uid: String?) {
        // `$activeOutputDevice` reports before the engine's own value has changed.
        guard let uid, uid != playbackEngine.activeOutputDevice?.uid else { return }
        let comesBack = uid == outputToComeBack
        if comesBack { outputToComeBack = nil }
        guard comesBack || (isVolumeFromLastTime && keptPlayerSettings.volumesByOutput[uid] != nil) else { return }
        // What is heard at this moment still comes from the output before, so it does not get louder.
        takeKeptVolume(atOutput: uid, onlyLower: playbackEngine.status == .playing || internetRadioPlayer.isOn)
    }

    /// Picking the output that the Mac uses anyway means following the Mac again at the next start. There is no other way
    /// back to that in the list of outputs.
    func noteChosenOutput(_ device: AudioDeviceInfo) {
        outputToComeBack = nil
        keptPlayerSettings.chosenOutputUID = device.isDefault ? nil : device.uid
    }

    /// The listener has set the volume, for the output that is used now.
    func noteVolumeSet() {
        guard !isTakingKeptVolume else { return }
        isVolumeFromLastTime = false
        keptPlayerSettings.volume = volume
        if let uid = playbackEngine.activeOutputDevice?.uid { keptPlayerSettings.volumesByOutput[uid] = volume }
    }

    private func takeKeptVolume(atOutput uid: String?, onlyLower: Bool = false) {
        let kept = keptPlayerSettings.startVolume(atOutput: uid)
        isTakingKeptVolume = true
        volume = onlyLower ? min(volume, kept) : kept
        isTakingKeptVolume = false
        isVolumeFromLastTime = true
    }

    /// Writes what has changed. At Quit it waits until that is done.
    public func keepPlayerSettings(atQuit: Bool = false) {
        guard primaryState == nil else { return }
        // An output counts as heard at this volume only while music plays there. A level nobody has set since the start says
        // nothing new about an output that was heard before.
        if playbackStatus == .playing, let uid = playbackEngine.activeOutputDevice?.uid,
           !isVolumeFromLastTime || keptPlayerSettings.volumesByOutput[uid] == nil {
            keptPlayerSettings.volumesByOutput[uid] = volume
        }
        keptPlayerSettings.isMuted = isMuted
        if let session = activeAlbumSessionTracker?.restoredPlaybackState {
            // An Album Session switches both off for a while. The listener's own choice is kept.
            keptPlayerSettings.shuffleMode = session.shuffleEnabled ? (activeAlbumSessionSavedShuffleMode ?? .tracks) : .off
            keptPlayerSettings.repeatMode = RepeatMode(rawValue: session.repeatMode) ?? .off
        } else {
            keptPlayerSettings.shuffleMode = shuffleMode
            keptPlayerSettings.repeatMode = repeatMode
        }
        let written = DispatchSemaphore(value: 0)
        if keptPlayerSettings != writtenPlayerSettings {
            writtenPlayerSettings = keptPlayerSettings
            let settings = keptPlayerSettings
            let url = keptPlayerSettingsURL
            Self.keptPlayerSettingsWriter.async {
                if let data = try? settings.encoded() { try? data.write(to: url, options: .atomic) }
            }
        }
        guard atQuit else { return }
        Self.keptPlayerSettingsWriter.async { written.signal() }
        _ = written.wait(timeout: .now() + .milliseconds(500))
    }
}
