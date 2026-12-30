import AVFoundation
import Combine
import Foundation
import SwiftUI
import SonoKeepAudio
import SonoKeepCore
import SonoKeepIntegrations

/// Native mobile Lossless Internet Radio tuner wrapping shared `InternetRadioPlayer` (100% Free).
/// Strictly zero network traffic at launch — connects to a stream ONLY when the user taps Play on a station.
@MainActor
public final class MobileRadioStore: ObservableObject {
    private enum DefaultsKey {
        static let stations = "audio.sonokeep.mobile.radio.stations.v1"
        static let discoveryBookmarks = "audio.sonokeep.mobile.radio.bookmarks.v1"
    }

    @Published public private(set) var stations: [InternetRadioStation] = []
    @Published public private(set) var discoveryBookmarks: [RadioDiscoveryBookmark] = []
    @Published public private(set) var activeStation: InternetRadioStation? = nil
    @Published public private(set) var isPlaying: Bool = false
    @Published public private(set) var isBuffering: Bool = false
    @Published public private(set) var liveArtist: String = ""
    @Published public private(set) var liveTitle: String = ""
    @Published public private(set) var lastError: String? = nil

    public let player: InternetRadioPlayer
    private let userDefaults: UserDefaults
    private var cancellables: Set<AnyCancellable> = []
    private var playbackStateObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private weak var playback: MobilePlaybackController?
    private var wasInterrupted = false
    private var isInterrupted = false
    private var outputLeftDuringInterruption = false
    internal var isBuiltInSpeakerRoute: () -> Bool = {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
    }
    private var isUpdateScheduled = false
    private(set) var timeToConnect: MobileBackgroundTime?

    public init(
        userDefaults: UserDefaults = .standard,
        player: InternetRadioPlayer? = nil
    ) {
        self.userDefaults = userDefaults
        self.player = player ?? InternetRadioPlayer()
        loadPersistedState()
        bindPlayerState()
    }

    deinit {
        if let playbackStateObserver {
            NotificationCenter.default.removeObserver(playbackStateObserver)
        }
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
        if let routeChangeObserver {
            NotificationCenter.default.removeObserver(routeChangeObserver)
        }
    }

    public var favoriteStations: [InternetRadioStation] {
        stations.filter(\.isFavorite)
    }

    public var losslessStations: [InternetRadioStation] {
        stations.filter(\.isLossless)
    }

    // MARK: - Playback Control (Mutual Exclusion With Local Playback)

    public func play(station: InternetRadioStation, pausingLocalPlayback playback: MobilePlaybackController? = nil) {
        wasInterrupted = false
        isInterrupted = false
        outputLeftDuringInterruption = false
        if let playback, playback.isPlaying {
            playback.pausePlayback()
        }
        self.playback?.beginMusicRequest()
        activateAudioSession()
        player.play(station: station)
    }

    private func activateAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            lastError = MobileAudioEngine.outputProblem([error])
        }
    }

    // MARK: - Lock Screen, Headphones, Siri & Sleep Timer

    /// Lets the Lock Screen, headphone buttons, Siri and the sleep timer reach the radio while it is on.
    public func attach(playback: MobilePlaybackController) {
        self.playback = playback
        playback.liveRadio = self
    }

    /// True while a station can be heard or is being connected to.
    public var isOn: Bool { player.isOn }

    /// Carries out a press outside the app. Returns false when no station is on or paused, so the press is meant for a song.
    @discardableResult
    public func answer(_ button: InternetRadioPlayer.SystemButton) -> Bool {
        guard player.systemStation != nil else { return false }
        let isStarting = button == .play || (button == .toggle && !player.isOn)
        let isPausing = button == .pause || (button == .toggle && player.isOn)
        if isStarting || button == .stop {
            wasInterrupted = false
            isInterrupted = false
            outputLeftDuringInterruption = false
        } else if isPausing {
            wasInterrupted = false
        }
        if !player.isOn, button == .play || button == .toggle { activateAudioSession() }
        return player.answer(button)
    }

    internal func handleInterruption(type: UInt?, options: UInt?) {
        switch type.flatMap(AVAudioSession.InterruptionType.init(rawValue:)) {
        case .began:
            if !isInterrupted {
                outputLeftDuringInterruption = false
            }
            isInterrupted = true
            wasInterrupted = wasInterrupted || player.isOn || player.wasJustStoppedBySystem
            if player.activeStation != nil {
                // Disconnect the live stream during an interruption so a stalled socket cannot auto-reconnect mid-call.
                player.pause()
            }
        case .ended:
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: options ?? 0).contains(.shouldResume)
            let isOnSpeakerNow = outputLeftDuringInterruption && isBuiltInSpeakerRoute()
            let shouldRestart = wasInterrupted && shouldResume && !isOnSpeakerNow && !player.isOn
            wasInterrupted = false
            isInterrupted = false
            outputLeftDuringInterruption = false
            if shouldRestart { answer(.play) }
        default:
            break
        }
    }

    internal func handleRouteChange(reasonRaw: UInt?) {
        guard reasonRaw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:)) == .oldDeviceUnavailable else {
            return
        }
        if wasInterrupted || isInterrupted {
            outputLeftDuringInterruption = true
        }
        if player.isOn || player.wasJustStoppedBySystem || player.activeStation != nil {
            // Tear down the live stream on headphone unplug while preserving pausedStation for manual resume.
            player.pause()
        }
    }

    /// Nothing can be heard while a station is connected again, for example when the phone leaves the Wi-Fi at home.
    /// iOS would put an app on the Lock Screen to sleep then, before the next attempt.
    private func holdTimeToConnect(_ isConnecting: Bool) {
        if isConnecting {
            if timeToConnect == nil { timeToConnect = MobileBackgroundTime("Radio connection") }
        } else {
            timeToConnect?.end()
            timeToConnect = nil
        }
    }

    /// Several values change at once when a station starts or stops. One update afterwards is enough.
    private func scheduleUpdate() {
        guard playback != nil, !isUpdateScheduled else { return }
        isUpdateScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isUpdateScheduled = false
            self.playback?.liveRadioDidChange()
        }
    }

    public func stop() {
        wasInterrupted = false
        isInterrupted = false
        outputLeftDuringInterruption = false
        player.stop()
    }

    public func togglePlay(station: InternetRadioStation, pausingLocalPlayback playback: MobilePlaybackController? = nil) {
        if activeStation?.id == station.id && (isPlaying || isBuffering) {
            stop()
        } else {
            play(station: station, pausingLocalPlayback: playback)
        }
    }

    // MARK: - Station & Discovery Bookmark Management

    @discardableResult
    public func addCustomStation(
        name: String,
        streamURL: String,
        genre: String = "Radio",
        codecBadge: String = "STREAM",
        isLossless: Bool = false
    ) -> Bool {
        let trimmedURL = streamURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard InternetRadioParser.isValidStreamURL(trimmedURL) else {
            lastError = String(localized: "Enter a valid http:// or https:// stream URL.")
            return false
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? (URL(string: trimmedURL)?.host ?? String(localized: "Custom Station")) : trimmedName
        let inferredLossless = isLossless || trimmedURL.lowercased().contains("flac")
        let badge = inferredLossless ? "FLAC" : codecBadge
        let station = InternetRadioStation(
            name: resolvedName,
            streamURL: trimmedURL,
            genre: genre.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Radio" : genre,
            codecBadge: badge,
            bitrateKbps: inferredLossless ? 900 : 192,
            isLossless: inferredLossless,
            isFavorite: true,
            isBuiltIn: false
        )
        stations.insert(station, at: 0)
        lastError = nil
        persistStations()
        return true
    }

    public func importPlaylistText(_ rawText: String) -> Int {
        let parsed = InternetRadioParser.parseStationPlaylist(rawText)
        guard !parsed.isEmpty else {
            lastError = String(localized: "No valid radio stream URLs were found in that playlist.")
            return 0
        }
        let existingURLs = Set(stations.map { $0.streamURL.lowercased() })
        var added = 0
        for station in parsed where !existingURLs.contains(station.streamURL.lowercased()) {
            stations.insert(station, at: 0)
            added += 1
        }
        if added > 0 {
            persistStations()
        }
        lastError = nil
        return added
    }

    public func toggleFavorite(_ stationID: UUID) {
        guard let idx = stations.firstIndex(where: { $0.id == stationID }) else { return }
        stations[idx].isFavorite.toggle()
        persistStations()
    }

    public func deleteStation(_ stationID: UUID) {
        // Also one that is only paused: the next press of Play on the Lock Screen would start it.
        if player.systemStation?.id == stationID {
            stop()
        }
        stations.removeAll { $0.id == stationID }
        persistStations()
    }

    public func resetToCuratedDefaults() {
        stations = InternetRadioStation.curatedDefaults
        persistStations()
    }

    @discardableResult
    public func bookmarkCurrentTrack() -> RadioDiscoveryBookmark? {
        guard let station = activeStation else { return nil }
        let title = liveTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let item = RadioDiscoveryBookmark(
            artist: liveArtist.trimmingCharacters(in: .whitespacesAndNewlines),
            title: title,
            stationName: station.name
        )
        discoveryBookmarks.insert(item, at: 0)
        persistBookmarks()
        return item
    }

    /// True when the song on air was the last one put on the Heard List.
    var isAnnouncedSongSaved: Bool {
        guard let last = discoveryBookmarks.first, let station = activeStation else { return false }
        return last.title == liveTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            && last.artist == liveArtist.trimmingCharacters(in: .whitespacesAndNewlines)
            && last.stationName == station.name
    }

    public func deleteBookmark(_ id: UUID) {
        discoveryBookmarks.removeAll { $0.id == id }
        persistBookmarks()
    }

    public func clearError() {
        lastError = nil
    }

    // MARK: - Private Wiring & Persistence

    private func bindPlayerState() {
        player.$activeStation.sink { [weak self] in self?.activeStation = $0 }.store(in: &cancellables)
        player.$isPlaying.sink { [weak self] in self?.isPlaying = $0 }.store(in: &cancellables)
        Publishers.Merge4(
            player.$activeStation.map { _ in () }, player.$pausedStation.map { _ in () },
            player.$isPlaying.map { _ in () }, player.$liveTitle.map { _ in () }
        )
        .sink { [weak self] in self?.scheduleUpdate() }
        .store(in: &cancellables)
        player.$isBuffering.sink { [weak self] in
            self?.isBuffering = $0
            self?.holdTimeToConnect($0)
        }.store(in: &cancellables)
        player.$liveArtist.sink { [weak self] in self?.liveArtist = $0 }.store(in: &cancellables)
        player.$liveTitle.sink { [weak self] in self?.liveTitle = $0 }.store(in: &cancellables)
        player.$lastError.sink { [weak self] in self?.lastError = $0 }.store(in: &cancellables)

        // Automatically stop live radio if the user starts playing a local track.
        playbackStateObserver = NotificationCenter.default.addObserver(
            forName: .sonoKeepMobilePlaybackStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let playback = note.object as? MobilePlaybackController else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if playback.isPlaying && self.player.systemStation != nil {
                    self.stop()
                }
            }
        }

        // A phone call or alarm silences the station. It comes back afterwards, as songs do.
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor [weak self] in self?.handleInterruption(type: type, options: options) }
        }

        // Unplugging headphones disconnects the live stream cleanly so it never reconnects on its own.
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let reasonRaw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in self?.handleRouteChange(reasonRaw: reasonRaw) }
        }
    }

    /// For a start before the first unlock of the device, when nothing saved could be read.
    func readSavedAgain() { loadPersistedState() }

    private func loadPersistedState() {
        if let data = userDefaults.data(forKey: DefaultsKey.stations),
           let decoded = try? JSONDecoder().decode([InternetRadioStation].self, from: data),
           !decoded.isEmpty {
            stations = decoded
        } else {
            stations = InternetRadioStation.curatedDefaults
        }
        if let data = userDefaults.data(forKey: DefaultsKey.discoveryBookmarks),
           let decoded = try? JSONDecoder().decode([RadioDiscoveryBookmark].self, from: data) {
            discoveryBookmarks = decoded
        }
    }

    private func persistStations() {
        if let data = try? JSONEncoder().encode(stations) {
            userDefaults.set(data, forKey: DefaultsKey.stations)
        }
    }

    private func persistBookmarks() {
        if let data = try? JSONEncoder().encode(discoveryBookmarks) {
            userDefaults.set(data, forKey: DefaultsKey.discoveryBookmarks)
        }
    }
}

private struct MobileRadioStoreKey: EnvironmentKey {
    static let defaultValue: MobileRadioStore? = nil
}

public extension EnvironmentValues {
    var mobileRadioStore: MobileRadioStore? {
        get { self[MobileRadioStoreKey.self] }
        set { self[MobileRadioStoreKey.self] = newValue }
    }
}
