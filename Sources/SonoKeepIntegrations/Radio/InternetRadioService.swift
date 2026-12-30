import AVFoundation
import Foundation
import Network
import SonoKeepCore

// MARK: - Wave 7A: Native Internet Radio & Curated Lossless Stream Tuner (Zero Network Until Explicit Tap)

/// Represents one Internet Radio stream station (Icecast/Shoutcast/HLS/FLAC).
public struct InternetRadioStation: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public var name: String
    public var streamURL: String
    public var genre: String
    public var codecBadge: String
    public var bitrateKbps: Int
    public var isLossless: Bool
    public var country: String
    public var homepageURL: String
    public var isFavorite: Bool
    public var isBuiltIn: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        streamURL: String,
        genre: String = "Eclectic",
        codecBadge: String = "AAC",
        bitrateKbps: Int = 128,
        isLossless: Bool = false,
        country: String = "",
        homepageURL: String = "",
        isFavorite: Bool = false,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.streamURL = streamURL
        self.genre = genre
        self.codecBadge = codecBadge
        self.bitrateKbps = bitrateKbps
        self.isLossless = isLossless
        self.country = country
        self.homepageURL = homepageURL
        self.isFavorite = isFavorite
        self.isBuiltIn = isBuiltIn
    }

    /// Format and bitrate as far as they are known. A station somebody added comes without a bitrate, so none is shown.
    public var qualityLabel: String? {
        if isBuiltIn { return "\(codecBadge) · \(bitrateKbps) kbps" }
        return isLossless ? "FLAC" : (codecBadge == "STREAM" ? nil : codecBadge)
    }

    /// Editable audiophile & independent curated stations (zero network traffic until user explicitly taps Play).
    public static let curatedDefaults: [InternetRadioStation] = [
        InternetRadioStation(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000001")!,
            name: "Radio Paradise — Main Mix",
            streamURL: "https://stream.radioparadise.com/aac-320",
            genre: "Eclectic / Rock / Indie",
            codecBadge: "AAC",
            bitrateKbps: 320,
            isLossless: false,
            country: "US",
            homepageURL: "https://radioparadise.com",
            isFavorite: true,
            isBuiltIn: true
        ),
        InternetRadioStation(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000002")!,
            name: "Radio Paradise — Mellow Mix",
            streamURL: "https://stream.radioparadise.com/mellow-320",
            genre: "Acoustic / Chill / Folk",
            codecBadge: "AAC",
            bitrateKbps: 320,
            isLossless: false,
            country: "US",
            homepageURL: "https://radioparadise.com",
            isBuiltIn: true
        ),
        InternetRadioStation(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000003")!,
            name: "Radio Paradise — Global Mix",
            streamURL: "https://stream.radioparadise.com/global-320",
            genre: "World / Jazz / Fusion",
            codecBadge: "AAC",
            bitrateKbps: 320,
            isLossless: false,
            country: "US",
            homepageURL: "https://radioparadise.com",
            isBuiltIn: true
        ),
        InternetRadioStation(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000004")!,
            name: "SomaFM — Groove Salad",
            streamURL: "https://ice2.somafm.com/groovesalad-256-mp3",
            genre: "Ambient / Downtempo",
            codecBadge: "MP3",
            bitrateKbps: 256,
            isLossless: false,
            country: "US",
            homepageURL: "https://somafm.com",
            isBuiltIn: true
        ),
        InternetRadioStation(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000005")!,
            name: "SomaFM — Drone Zone",
            streamURL: "https://ice2.somafm.com/dronezone-256-mp3",
            genre: "Atmospheric / Deep Ambient",
            codecBadge: "MP3",
            bitrateKbps: 256,
            isLossless: false,
            country: "US",
            homepageURL: "https://somafm.com",
            isBuiltIn: true
        ),
        InternetRadioStation(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000007")!,
            name: "Classical KING FM 98.1",
            streamURL: "https://classicalking.streamguys1.com/king-fm-aac-128k",
            genre: "Classical / Orchestral",
            codecBadge: "AAC",
            bitrateKbps: 128,
            isLossless: false,
            country: "US",
            homepageURL: "https://king.org",
            isBuiltIn: true
        ),
        InternetRadioStation(
            id: UUID(uuidString: "A1000001-0000-4000-8000-000000000008")!,
            name: "NTS Radio 1 (London)",
            streamURL: "https://stream-relay-geo.ntslive.net/stream",
            genre: "Underground / Electronic / Jazz",
            codecBadge: "MP3",
            bitrateKbps: 256,
            isLossless: false,
            country: "UK",
            homepageURL: "https://nts.live",
            isBuiltIn: true
        )
    ]

    /// Earlier versions listed Radio Paradise's Ogg FLAC streams, which macOS cannot open. Points saved copies of
    /// those built-in stations at the streams that play, and keeps the user's favorites.
    public static func replacingUnplayableBuiltIns(in saved: [InternetRadioStation]) -> [InternetRadioStation] {
        let unplayable: Set<String> = [
            "https://stream.radioparadise.com/flac",
            "https://stream.radioparadise.com/mellow-flac",
            "https://stream.radioparadise.com/global-flac"
        ]
        return saved.map { station in
            guard station.isBuiltIn, unplayable.contains(station.streamURL),
                  var current = curatedDefaults.first(where: { $0.id == station.id }) else { return station }
            current.isFavorite = station.isFavorite
            return current
        }
    }
}

/// Bookmarked track heard on a live Internet Radio stream.
public struct RadioDiscoveryBookmark: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public let artist: String
    public let title: String
    public let stationName: String
    public let heardAt: Date

    public init(id: UUID = UUID(), artist: String, title: String, stationName: String, heardAt: Date = Date()) {
        self.id = id
        self.artist = artist
        self.title = title
        self.stationName = stationName
        self.heardAt = heardAt
    }
}

/// Pure parsers for `.pls` / `.m3u` / `.m3u8` radio playlists and Icecast/Shoutcast `StreamTitle` strings.
public enum InternetRadioParser {

    /// Parses `.pls` or `.m3u` / `.m3u8` station files into `InternetRadioStation` records.
    public static func parseStationPlaylist(_ rawText: String, defaultGenre: String = "Radio") -> [InternetRadioStation] {
        let normalized = rawText.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if normalized.lowercased().contains("[playlist]") {
            return parsePLS(normalized, defaultGenre: defaultGenre)
        }
        return parseM3U(normalized, defaultGenre: defaultGenre)
    }

    private static func parsePLS(_ text: String, defaultGenre: String) -> [InternetRadioStation] {
        var files: [Int: String] = [:]
        var titles: [Int: String] = [:]
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces).lowercased()
            let val = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if key.hasPrefix("file"), let idx = Int(key.dropFirst(4)) {
                files[idx] = val
            } else if key.hasPrefix("title"), let idx = Int(key.dropFirst(5)) {
                titles[idx] = val
            }
        }
        return files.keys.sorted().compactMap { idx in
            guard let url = files[idx], isValidStreamURL(url) else { return nil }
            let name = titles[idx]?.isEmpty == false ? titles[idx]! : URL(string: url)?.host ?? String(localized: "Radio Station \(idx)")
            let isFLAC = url.lowercased().contains("flac")
            return InternetRadioStation(
                name: name,
                streamURL: url,
                genre: defaultGenre,
                codecBadge: isFLAC ? "FLAC" : "STREAM",
                bitrateKbps: isFLAC ? 900 : 128,
                isLossless: isFLAC
            )
        }
    }

    private static func parseM3U(_ text: String, defaultGenre: String) -> [InternetRadioStation] {
        var stations: [InternetRadioStation] = []
        var pendingTitle: String? = nil
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#EXTINF:") {
                if let comma = line.firstIndex(of: ",") {
                    pendingTitle = String(line[line.index(after: comma)...]).trimmingCharacters(in: .whitespaces)
                }
            } else if line.hasPrefix("#") {
                continue
            } else if isValidStreamURL(line) {
                let name = (pendingTitle?.isEmpty == false ? pendingTitle! : nil)
                    ?? URL(string: line)?.host
                    ?? String(localized: "Imported Stream")
                let isFLAC = line.lowercased().contains("flac")
                stations.append(InternetRadioStation(
                    name: name,
                    streamURL: line,
                    genre: defaultGenre,
                    codecBadge: isFLAC ? "FLAC" : "STREAM",
                    bitrateKbps: isFLAC ? 900 : 128,
                    isLossless: isFLAC
                ))
                pendingTitle = nil
            }
        }
        return stations
    }

    public static func isValidStreamURL(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return false
        }
        return url.host?.isEmpty == false
    }

    /// Shown for stations the system will not let the app open.
    public static var blockedStreamMessage: String {
        #if os(macOS)
        String(localized: "macOS blocks stations that use http://. Use the station's https:// address if it has one.")
        #else
        String(localized: "iPhone and iPad block stations that use http://. Use the station’s https:// address if it has one.")
        #endif
    }

    /// The system refuses unencrypted `http://` streams in apps, so such a station could never play.
    public static func isBlockedStreamURL(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString), url.scheme?.lowercased() == "http" else { return false }
        #if os(macOS)
        return true
        #else
        // Addresses on the own network are allowed: a plain IP address, a ".local" name or a name without dots.
        guard let host = url.host(percentEncoded: false)?.lowercased() else { return true }
        let isAddress = IPv4Address(host) != nil || IPv6Address(host) != nil
        return !isAddress && host.contains(".") && !host.hasSuffix(".local")
        #endif
    }

    /// Splits an Icecast/Shoutcast `StreamTitle` string (e.g. `"Miles Davis - So What"`) into `(artist, title)`.
    public static func parseICYStreamTitle(_ raw: String) -> (artist: String, title: String) {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return ("", "") }
        if let range = cleaned.range(of: " - ") {
            let artist = String(cleaned[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            let title = String(cleaned[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            return (artist, title)
        }
        return ("", cleaned)
    }
}

/// Native live-stream player powered by `AVPlayer` + timed ICY metadata observation.
/// Strictly zero network requests until `play(station:)` is explicitly invoked by the user.
/// Plays without SonoKeep's EQ and effects, on the output picked in the app or else on the Mac's default output.
@MainActor
public final class InternetRadioPlayer: NSObject, ObservableObject, AVPlayerItemMetadataOutputPushDelegate {
    @Published public private(set) var activeStation: InternetRadioStation? = nil
    @Published public private(set) var isPlaying: Bool = false
    @Published public private(set) var isBuffering: Bool = false
    @Published public private(set) var liveArtist: String = ""
    @Published public private(set) var liveTitle: String = ""
    @Published public private(set) var lastError: String? = nil
    /// The station paused with the system's buttons. It plays again with the next press, unless a song is started first.
    @Published public private(set) var pausedStation: InternetRadioStation? = nil
    @Published public var volume: Float = 0.85 {
        didSet { player?.volume = loudness }
    }
    /// The volume of the whole app, 0 when it is muted. `volume` is how loud the station is within that.
    public var appVolume: Float = 1 {
        didSet { if oldValue != appVolume { player?.volume = loudness } }
    }
    /// What the station plays at.
    var loudness: Float { max(0, min(1, volume)) * max(0, min(1, appVolume)) }
    /// The CoreAudio UID of the output to play on. `nil` follows the Mac's default output.
    public var outputDeviceUID: String? {
        didSet {
            #if os(macOS)
            if oldValue != outputDeviceUID { player?.audioOutputDeviceUniqueID = outputDeviceUID }
            #endif
        }
    }

    private var player: AVPlayer?
    private var metadataOutput: AVPlayerItemMetadataOutput?
    private var itemStatusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var failedToEndObserver: NSObjectProtocol?
    private var endedObserver: NSObjectProtocol?
    private var playbackGeneration: UInt64 = 0
    private var fadeTask: Task<Void, Never>?
    /// The fade that runs now ends in Stop. A station that drops out meanwhile must not be connected again.
    private var stopsAfterFade = false
    private var stoppedBySystemAt: Date?

    /// How long to wait before each new attempt, in seconds, when a station that was playing goes away.
    nonisolated static let reconnectDelays: [Double] = [1, 2, 4, 8, 15, 30]
    private var reconnectAttempts = 0
    private var reconnectTask: Task<Void, Never>?
    /// Gives up on a station that neither plays nor reports an error.
    private var stallTask: Task<Void, Never>?
    /// When the present connection was first heard. Only a station that has played is connected again.
    private var heardSince: Date?
    private var hasBeenHeard = false

    public override init() {
        super.init()
    }

    // MARK: Buttons outside the app (Lock Screen, Control Center, headphones, keyboard)

    public enum SystemButton: Sendable { case play, pause, toggle, stop }

    /// True while a station can be heard or is being connected to.
    public var isOn: Bool { activeStation != nil && (isPlaying || isBuffering) }

    /// The station the system's buttons and displays are about, also while it is paused.
    public var systemStation: InternetRadioStation? { activeStation ?? pausedStation }

    /// The song the station announced. The station's own name stands in until the first announcement.
    public var announcedSong: (artist: String, title: String)? {
        guard !liveTitle.isEmpty, !liveArtist.isEmpty || liveTitle != activeStation?.name else { return nil }
        return (liveArtist, liveTitle)
    }

    /// True just after the system silenced the station, for example for a phone call.
    public var wasJustStoppedBySystem: Bool {
        stoppedBySystemAt.map { Date().timeIntervalSince($0) < 3 } ?? false
    }

    /// Carries out a press of a system button. Returns false when no station is on or paused, so the press is meant for a song.
    @discardableResult
    public func answer(_ button: SystemButton) -> Bool {
        guard let station = systemStation else { return false }
        switch button {
        case .play: if !isOn { play(station: station) }
        case .pause: pause()
        case .toggle: if isOn { pause() } else { play(station: station) }
        case .stop: stop()
        }
        return true
    }

    /// A live station can't be held, so pausing disconnects it and remembers which one it was.
    public func pause() {
        guard let station = systemStation else { return }
        stop()
        pausedStation = station
    }

    /// Turns the station down over `seconds`. It stays connected unless `stopping` is set.
    public func fadeOut(over seconds: Double, stopping: Bool) {
        fadeTask?.cancel()
        guard isOn, let fading = player else {
            if stopping { stop() }
            return
        }
        stopsAfterFade = stopping
        let start = fading.volume
        let steps = max(1, Int(max(0.1, seconds) * 20))
        fadeTask = Task { [weak self] in
            for step in 1...steps {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, let self, self.player === fading else { return }
                fading.volume = start * Float(steps - step) / Float(steps)
            }
            if stopping { self?.stop() }
        }
    }

    public func cancelFadeOut() {
        guard fadeTask != nil else { return }
        stopsAfterFade = false
        fadeTask?.cancel()
        fadeTask = nil
        player?.volume = loudness
    }

    deinit {
        itemStatusObservation?.invalidate()
        timeControlObservation?.invalidate()
        if let failedToEndObserver {
            NotificationCenter.default.removeObserver(failedToEndObserver)
        }
        if let endedObserver {
            NotificationCenter.default.removeObserver(endedObserver)
        }
        player?.pause()
    }

    public func clearError() {
        lastError = nil
    }

    public func play(station: InternetRadioStation) {
        guard InternetRadioParser.isValidStreamURL(station.streamURL),
              let url = URL(string: station.streamURL) else {
            lastError = String(localized: "Invalid stream URL.")
            return
        }
        guard !InternetRadioParser.isBlockedStreamURL(station.streamURL) else {
            lastError = InternetRadioParser.blockedStreamMessage
            return
        }
        stop()
        lastError = nil
        reconnectAttempts = 0
        hasBeenHeard = false
        activeStation = station
        liveArtist = ""
        liveTitle = station.name
        connect(to: url)
    }

    private func connect(to url: URL) {
        playbackGeneration &+= 1
        let gen = playbackGeneration
        isBuffering = true
        isPlaying = false
        watchForStall(generation: gen)

        let item = AVPlayerItem(url: url)
        let output = AVPlayerItemMetadataOutput(identifiers: nil)
        output.setDelegate(self, queue: .main)
        item.add(output)
        self.metadataOutput = output

        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.volume = loudness
        #if os(macOS)
        avPlayer.audioOutputDeviceUniqueID = outputDeviceUID
        #endif
        self.player = avPlayer

        itemStatusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
            let status = observedItem.status
            let errMsg = observedItem.error.map(Self.message(for:))
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == gen else { return }
                switch status {
                case .failed:
                    self.handleStreamFailure(errMsg ?? String(localized: "Unable to connect to stream."))
                case .readyToPlay:
                    if self.player?.timeControlStatus == .playing { self.noteHeard() }
                case .unknown:
                    break
                @unknown default:
                    break
                }
            }
        }

        timeControlObservation = avPlayer.observe(\.timeControlStatus, options: [.new]) { [weak self] observedPlayer, _ in
            let controlStatus = observedPlayer.timeControlStatus
            let itemStatus = observedPlayer.currentItem?.status
            let itemErr = observedPlayer.currentItem?.error.map(Self.message(for:))
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == gen else { return }
                if itemStatus == .failed {
                    self.handleStreamFailure(itemErr ?? String(localized: "Stream failed to load."))
                    return
                }
                switch controlStatus {
                case .playing:
                    self.noteHeard()
                case .waitingToPlayAtSpecifiedRate:
                    self.isBuffering = true
                    self.isPlaying = false
                    self.watchForStall(generation: gen)
                case .paused:
                    if self.isPlaying { self.stoppedBySystemAt = Date() }
                    self.stallTask?.cancel()
                    self.stallTask = nil
                    self.isBuffering = false
                    self.isPlaying = false
                @unknown default:
                    break
                }
            }
        }

        failedToEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] note in
            let err = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError).map(Self.message(for:))
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == gen else { return }
                self.handleStreamFailure(err ?? String(localized: "Stream disconnected unexpectedly."))
            }
        }

        // A server that closes the connection politely ends the "song". A live station has no end, so this is a drop too.
        endedObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] note in
            let isLive = (note.object as? AVPlayerItem)?.duration.isNumeric != true
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == gen else { return }
                if isLive {
                    self.handleStreamFailure(String(localized: "Stream disconnected unexpectedly."))
                } else {
                    self.stop()
                }
            }
        }

        avPlayer.play()
    }

    private nonisolated static func message(for error: Error) -> String {
        UserFacingErrorFormatter.format(error, fallback: String(localized: "Unable to connect to stream."))
    }

    func noteHeard() {
        stallTask?.cancel()
        stallTask = nil
        isBuffering = false
        isPlaying = true
        hasBeenHeard = true
        if heardSince == nil { heardSince = Date() }
    }

    private func watchForStall(generation: UInt64) {
        guard stallTask == nil else { return }
        stallTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            guard !Task.isCancelled, let self, self.playbackGeneration == generation, !self.isPlaying else { return }
            self.stallTask = nil
            self.handleStreamFailure(self.hasBeenHeard
                ? String(localized: "Stream disconnected unexpectedly.")
                : String(localized: "Unable to connect to stream."))
        }
    }

    /// Connects again when a station that was playing drops out, for example after a change of network.
    private func reconnect() -> Bool {
        guard hasBeenHeard, let station = activeStation, let url = URL(string: station.streamURL) else { return false }
        // A connection that held for a while starts a new series of attempts.
        if let heardSince, Date().timeIntervalSince(heardSince) > 30 { reconnectAttempts = 0 }
        guard reconnectAttempts < Self.reconnectDelays.count else { return false }
        let delay = Self.reconnectDelays[reconnectAttempts]
        reconnectAttempts += 1
        playbackGeneration &+= 1
        let gen = playbackGeneration
        tearDownPlayerOnly()
        isPlaying = false
        isBuffering = true
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.playbackGeneration == gen else { return }
            self.reconnectTask = nil
            self.connect(to: url)
        }
        return true
    }

    func handleStreamFailure(_ message: String) {
        if stopsAfterFade {
            stop()
            return
        }
        if reconnect() { return }
        // After a long tunnel, the next press of Play means the station that was on, not a song.
        let lost = hasBeenHeard ? activeStation : nil
        tearDownPlayerOnly()
        isPlaying = false
        isBuffering = false
        activeStation = nil
        pausedStation = lost
        liveArtist = ""
        liveTitle = ""
        lastError = message
    }

    private func tearDownPlayerOnly() {
        stopsAfterFade = false
        fadeTask?.cancel()
        fadeTask = nil
        stallTask?.cancel()
        stallTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        heardSince = nil
        stoppedBySystemAt = nil
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        if let failedToEndObserver {
            NotificationCenter.default.removeObserver(failedToEndObserver)
            self.failedToEndObserver = nil
        }
        if let endedObserver {
            NotificationCenter.default.removeObserver(endedObserver)
            self.endedObserver = nil
        }
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        metadataOutput = nil
    }

    public func stop() {
        playbackGeneration &+= 1
        tearDownPlayerOnly()
        if pausedStation != nil { pausedStation = nil }
        isPlaying = false
        isBuffering = false
        activeStation = nil
        liveArtist = ""
        liveTitle = ""
    }

    /// A station sends an address beside the title. While the title is empty, for example during the news, the address
    /// would be shown as the song.
    nonisolated static func isAnnouncement(_ item: AVMetadataItem) -> Bool {
        item.identifier != .icyMetadataStreamURL
    }

    public nonisolated func metadataOutput(
        _ output: AVPlayerItemMetadataOutput,
        didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup],
        from track: AVPlayerItemTrack?
    ) {
        let items = groups.flatMap(\.items)
        guard !items.isEmpty else { return }
        Task {
            for item in items where Self.isAnnouncement(item) {
                if let str = try? await item.load(.stringValue), !str.isEmpty {
                    let parsed = InternetRadioParser.parseICYStreamTitle(str)
                    if !parsed.title.isEmpty {
                        await MainActor.run {
                            // Titles of the station just left can still arrive.
                            guard output === self.metadataOutput else { return }
                            self.liveArtist = parsed.artist
                            self.liveTitle = parsed.title
                        }
                        break
                    }
                }
            }
        }
    }
}
