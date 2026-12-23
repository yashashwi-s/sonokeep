import AVFoundation
import Combine
import Foundation
import SwiftUI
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
    }

    public var favoriteStations: [InternetRadioStation] {
        stations.filter(\.isFavorite)
    }

    public var losslessStations: [InternetRadioStation] {
        stations.filter(\.isLossless)
    }

    // MARK: - Playback Control (Mutual Exclusion With Local Playback)

    public func play(station: InternetRadioStation, pausingLocalPlayback playback: MobilePlaybackController? = nil) {
        if let playback, playback.isPlaying {
            playback.pausePlayback()
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            lastError = String(localized: "Couldn't activate playback audio session: \(error.localizedDescription)")
        }
        player.play(station: station)
    }

    public func stop() {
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
        if activeStation?.id == stationID {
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
        player.$isBuffering.sink { [weak self] in self?.isBuffering = $0 }.store(in: &cancellables)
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
                if playback.isPlaying && (self.isPlaying || self.isBuffering) {
                    self.stop()
                }
            }
        }
    }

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
