import AppKit
import AVFoundation
import CryptoKit
import Observation
import SonoKeepAudio
import SonoKeepCore

/// Measured source time stays on A. Align B once before scheduling any sound.
struct FlightPCM: Sendable {
    let a: [Float]
    let b: [Float]
    var frames: Int { a.count / 2 }

    static func decode(_ flight: ListeningFlight, index: Int, album: Bool) throws -> FlightPCM {
        func samples(_ track: Track) throws -> [Float] {
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: track.filePath))
            guard file.processingFormat.sampleRate == 44100, file.processingFormat.channelCount == 2,
                  file.length > 0, file.length <= 44100 * 30,
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
            else { throw MusicWorkspaceError.unavailable }
            try file.read(into: buffer)
            guard let channels = buffer.floatChannelData, buffer.frameLength == file.length else { throw MusicWorkspaceError.unavailable }
            var pcm = [Float]()
            pcm.reserveCapacity(Int(file.length)*2)
            for i in 0..<Int(buffer.frameLength) { pcm.append(channels[0][i]); pcm.append(channels[1][i]) }
            return pcm
        }
        let tracks = flight.tracks
        guard tracks.indices.contains(index) else { throw MusicWorkspaceError.unavailable }
        if album {
            var result = [Float]()
            for track in tracks where track.album == tracks[index].album { result += try samples(track) }
            return FlightPCM(a: result,b: [])
        }
        if index != 0 && index != 4 { return FlightPCM(a: try samples(tracks[index]),b: []) }
        let match = LevelMatch(gainForB: flight.diff.loudnessMatchGainDbForB)
        let trimA = Float(pow(10,match.trimADb/20))
        let a = try samples(tracks[0]).map { $0*trimA }
        let raw = try samples(tracks[4])
        let trim = Float(pow(10,match.trimBDb/20))
        var b = [Float](repeating: 0,count: a.count)
        for i in 0..<a.count/2 {
            let t = Double(i)/44100
            let mapped = flight.alignment.isReliable ? flight.alignment.mappedPositionInB(fromA: t) : t
            let j = Int((mapped*44100).rounded())*2
            if j >= 0, j+1 < raw.count { b[2*i] = raw[j]*trim; b[2*i+1] = raw[j+1]*trim }
        }
        return FlightPCM(a: a,b: b)
    }

    func mix(start: Int, count: Int, weight: inout Float, target: Float, repeating: Bool) -> [Float] {
        var samples = [Float](repeating: 0,count: count*2)
        guard frames > 0 else { return samples }
        for i in 0..<count {
            if !repeating && start+i >= frames { break }
            let n = (start+i)%frames
            let fade = min(1,Float(min(n,frames-1-n))/441)
            weight += min(1/221,max(-1/221,target-weight))
            for ch in 0..<2 {
                let j = n*2+ch
                let value = b.isEmpty ? a[j] : a[j]*(1-weight) + b[j]*weight
                samples[i*2+ch] = value*fade
            }
        }
        return samples
    }
}

/// A single player node with short, contiguous buffers. UI time comes from
/// playerTime, never from the timer used to replenish the scheduling window.
@MainActor
private final class FlightOutput {
    let graph = AVAudioEngine()
    let node = AVAudioPlayerNode()
    let eq = AVAudioUnitEQ(numberOfBands: 1)
    let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
    let pcm: FlightPCM
    let origin: Int
    var scheduled = 0
    var weight: Float
    var lastFrame = 0

    init(_ pcm: FlightPCM, at seconds: Double, remaster: Bool, state: AppState) throws {
        self.pcm = pcm
        origin = min(max(0,Int(seconds*44100)),max(0,pcm.frames-1))
        weight = remaster ? 1 : 0
        if let device = state.playbackEngine.activeOutputDevice {
            try graph.outputNode.auAudioUnit.setDeviceID(device.deviceID)
        }
        graph.attach(node)
        graph.attach(eq)
        graph.connect(node,to: eq,format: format)
        graph.connect(eq,to: graph.mainMixerNode,format: format)
        node.volume = state.isMuted ? 0 : AudioPlaybackEngine.perceptualVolumeToLinear(state.volume)
        let band = eq.bands[0]
        band.filterType = .parametric
        band.frequency = 1000
        band.bandwidth = 1.3885
        band.bypass = false
        graph.prepare()
        try graph.start()
    }

    func feed(remaster: Bool, repeating: Bool, gain: Float) throws -> Double? {
        eq.bands[0].gain = gain
        if let time = node.lastRenderTime, let clock = node.playerTime(forNodeTime: time) {
            lastFrame = max(lastFrame,Int(clock.sampleTime))
        }
        guard repeating || origin+lastFrame < pcm.frames else { return nil }
        while scheduled < lastFrame+3072 {
            let start = origin+scheduled
            let count = repeating ? 512 : min(512,pcm.frames-start)
            if count <= 0 { break }
            let block = pcm.mix(start: start,count: count,weight: &weight,target: remaster ? 1 : 0,repeating: repeating)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format,frameCapacity: AVAudioFrameCount(count)),
                  let data = buffer.floatChannelData else { throw MusicWorkspaceError.unavailable }
            buffer.frameLength = AVAudioFrameCount(count)
            for n in 0..<count { data[0][n] = block[n*2]; data[1][n] = block[n*2+1] }
            node.scheduleBuffer(buffer)
            scheduled += count
        }
        return Double((origin+lastFrame)%pcm.frames)/44100
    }

    func stop() { node.stop(); graph.stop() }
}

@MainActor @Observable
final class MacListeningFlightCoordinator {
    enum Phase { case idle, preparing, ready, listening, keeping, kept, failed }
    @ObservationIgnored weak var state: AppState?
    private let owner = UUID()
    private var generation = 0
    private var output: FlightOutput?
    @ObservationIgnored private var clock: Task<Void,Never>?
    private var pair: FlightPCM?
    var starting = false
    @ObservationIgnored var startTask: Task<Void,Never>?
    @ObservationIgnored private var job: Task<Void,Never>?
    var phase = Phase.idle
    var flight: ListeningFlight?
    var images: [String:NSImage] = [:]
    var message: String?
    var index = 0
    var seconds = 0.0
    var repeating = true
    var album = false
    var gain: Float = 0
    var instrument = 0
    var bypass = false
    var receipt: FlightReceipt?
    var playing: Bool { phase == .listening }
    var comparing: Bool { !album && (index == 0 || index == 4) }
    var active: Track? { flight?.tracks[index] }
    var duration: Double {
        guard let flight, let active else { return 0 }
        return album ? flight.tracks.filter { $0.album == active.album }.reduce(0) { $0+$1.durationSeconds } : active.durationSeconds
    }

    init(state: AppState) { self.state = state }

    deinit {
        startTask?.cancel()
        clock?.cancel()
        job?.cancel()
    }

    func prepare() async {
        guard phase == .idle || phase == .failed else { return }
        generation += 1
        let version = generation
        phase = .preparing
        message = nil
        do {
            let pack = try await ListeningFlightPack.load()
            let pcm = try await Task.detached { try FlightPCM.decode(pack,index: 0,album: false) }.value
            guard generation == version, !Task.isCancelled else { return }
            images = pack.artwork.compactMapValues { NSImage(data: $0) }
            pair = pcm
            flight = pack
            phase = .ready
        } catch {
            if generation == version { phase = .failed; message = error.plainText }
        }
    }

    private func scheduleStart() {
        startTask?.cancel()
        startTask = Task { [weak self] in
            await self?.start()
        }
    }

    func select(_ track: Int, play: Bool = false, album: Bool = false) {
        guard let flight, flight.tracks.indices.contains(track), phase != .keeping else { return }
        if comparing && !album && (track == 0 || track == 4) {
            index = track
            if play && !playing && !starting { scheduleStart() }
            return
        }
        let resume = playing || play
        pause()
        index = track
        self.album = album
        seconds = 0
        if resume { scheduleStart() }
    }

    func seek(_ seconds: Double) {
        let resume = playing
        pause()
        self.seconds = max(0,min(seconds,max(0,duration-0.01)))
        if resume { scheduleStart() }
    }

    func start() async {
        guard let flight, !starting, !Task.isCancelled, phase == .ready || phase == .kept else { return }
        guard let initialState = state else { return }
        starting = true
        generation += 1
        let version = generation
        message = nil
        let lease = initialState.musicRoot.privateListen
        let selected = index, full = album
        do {
            let pcm: FlightPCM
            if comparing, let pair { pcm = pair }
            else { pcm = try await Task.detached { try FlightPCM.decode(flight,index: selected,album: full) }.value }
            guard version == generation, !Task.isCancelled else {
                if version == generation { starting = false }
                return
            }
            guard let liveRoot = self.state?.musicRoot else {
                if version == generation { starting = false }
                return
            }
            let token = try await lease.acquire(liveRoot,owner: owner) { [weak self] in self?.stopOutput() }
            guard version == generation, !Task.isCancelled, let activeRoot = self.state?.musicRoot else {
                lease.finish(token,resume: false)
                if version == generation { starting = false }
                return
            }
            do {
                let player = try FlightOutput(pcm,at: seconds,remaster: index == 4,state: activeRoot)
                output = player
                try tick(player)
                // A change of the output stops the engine, and starting a player on a stopped one ends the app.
                guard player.graph.isRunning else { throw MusicWorkspaceError.unavailable }
                player.node.play()
                phase = .listening
                starting = false
                clock = Task { [weak self, weak player] in
                    while !Task.isCancelled, let self, let player, self.generation == version {
                        do {
                            guard player.graph.isRunning, player.node.isPlaying else { throw MusicWorkspaceError.unavailable }
                            try self.tick(player)
                        } catch {
                            self.message = error.plainText
                            self.pause()
                            break
                        }
                        try? await Task.sleep(for: .milliseconds(12))
                    }
                }
            } catch {
                lease.finish(token,resume: false)
                throw error
            }
        } catch is CancellationError {
            if version == generation { starting = false }
        } catch {
            if version == generation { message = error.plainText; starting = false }
        }
    }

    private func tick(_ player: FlightOutput) throws {
        guard let state else {
            pause()
            return
        }
        player.node.volume = state.isMuted ? 0 : AudioPlaybackEngine.perceptualVolumeToLinear(state.volume)
        let value = try player.feed(remaster: index == 4,repeating: !album && repeating,
                                    gain: instrument == 2 && !bypass ? gain : 0)
        if let value { seconds = value } else { seconds = 0; pause() }
    }

    private func stopOutput() {
        clock?.cancel()
        clock = nil
        output?.stop()
        output = nil
        starting = false
        if playing { phase = .ready }
    }

    func pause() {
        startTask?.cancel()
        startTask = nil
        guard starting || playing else { return }
        generation += 1
        state?.musicRoot.privateListen.stop(owner: owner,resume: false)
        stopOutput()
    }

    func cancel() {
        pause()
        startTask?.cancel()
        startTask = nil
        job?.cancel()
        job = nil
        generation += 1
        phase = .idle
        flight = nil
        images = [:]
        pair = nil
        seconds = 0; index = 0; gain = 0; instrument = 0
        album = false; repeating = true; bypass = false
        message = nil; receipt = nil
    }

    func requestKeep(completion: @escaping @MainActor () -> Void) {
        guard phase != .keeping else { return }
        job = Task { [weak self] in
            guard let self else { return }
            if await self.keep() { completion() }
        }
    }

    func keep() async -> Bool {
        guard let root = state?.musicRoot else { return false }
        guard let flight, phase != .keeping, root.databaseOpenError == nil,
              root.beginWriteOperation() else { message = MusicWorkspaceError.unavailable.localizedDescription; return false }
        defer { root.endWriteOperation() }
        pause()
        phase = .keeping
        let version = generation
        let db = root.database
        let directory = root.appDataDirectory.appendingPathComponent("DemoLibrary/Flight-v\(flight.revision)")
        do {
            let kept = try await FlightImport.commit(flight,db: db,root: directory)
            let sources = try? await db.fetchSources()
            if let sources { root.sources = sources }
            await root.reloadTracksFromDatabase()
            guard generation == version, !Task.isCancelled else { return false }
            receipt = kept
            phase = .kept
            return true
        } catch {
            if generation == version { phase = .ready; message = error.plainText }
            return false
        }
    }
}

enum FlightImport {
    static let packID = "audio.sonokeep.listening-room"
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x",$0) }.joined() }

    private static func isPathStrictlyUnder(_ url: URL, root: URL) -> Bool {
        let std = url.standardizedFileURL
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
        var cursor = std
        var tail: [String] = []
        let fm = FileManager.default
        while !fm.fileExists(atPath: cursor.path) {
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            tail.append(cursor.lastPathComponent)
            cursor = parent
        }
        var resolved = cursor.resolvingSymlinksInPath()
        for component in tail.reversed() {
            guard component != "..", component != "." else { return false }
            resolved.appendPathComponent(component)
        }
        return resolved.standardizedFileURL.path.hasPrefix(prefix)
    }

    static func commit(_ flight: ListeningFlight, db: LibraryDatabase, root: URL) async throws -> FlightReceipt {
        let fm = FileManager.default
        let prior = try await db.fetchFlightReceipt(packID: packID)
        let attempt = root.appendingPathComponent(UUID().uuidString,isDirectory: true)
        let source = LibrarySource(id: prior?.sourceID ?? UUID(), name: musicText("flight.title", "Listening Room"),rootPath: root.path,watchEnabled: false)
        var committed = false
        var created = false
        var repairedFiles = [URL]()
        defer {
            if !committed {
                for url in repairedFiles { try? fm.removeItem(at: url) }
                if created { try? fm.removeItem(at: attempt) }
            }
        }
        var tracks = [Track](), entries = [FlightReceiptEntry]()
        var records = [MapMeasurementRecord](), vectors = [SonicFeaturesRecord]()
        let analyzer = SonicAnalysisEngine()
        for entry in flight.catalogue {
            try Task.checkCancellation()
            guard var track = flight.tracks.first(where: { $0.id == entry.trackID }) else { throw MusicWorkspaceError.unavailable }
            let old = prior?.entries.first { $0.catalogueKey == entry.key }
            if let old, let existing = try await db.fetchTrack(id: old.trackID) {
                guard existing.filePath == old.filePath, old.contentDigest == entry.sha256 else {
                    throw MusicWorkspaceError.unavailable
                }
                let existingURL = URL(fileURLWithPath: old.filePath)
                let isReadableMatching = LocalMapScan.readable(existing)
                    && (try? hash(Data(contentsOf: existingURL))) == entry.sha256
                if !isReadableMatching,
                   old.isOwnedCopy,
                   isPathStrictlyUnder(existingURL, root: root) {
                    let existedBefore = fm.fileExists(atPath: existingURL.path)
                    try fm.createDirectory(at: existingURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let audioName = entry.audioPath
                    guard audioName == (audioName as NSString).lastPathComponent else { throw MusicWorkspaceError.unavailable }
                    let audioData = try Data(contentsOf: flight.directory.appendingPathComponent(audioName))
                    guard hash(audioData) == flight.digests[audioName], hash(audioData) == entry.sha256 else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    try audioData.write(to: existingURL, options: .atomic)
                    if !existedBefore { repairedFiles.append(existingURL) }
                    let lyricsName = entry.lyricsPath
                    if lyricsName == (lyricsName as NSString).lastPathComponent,
                       let lyricsData = try? Data(contentsOf: flight.directory.appendingPathComponent(lyricsName)),
                       hash(lyricsData) == flight.digests[lyricsName] {
                        let lrcURL = existingURL.deletingPathExtension().appendingPathExtension("lrc")
                        let lrcExistedBefore = fm.fileExists(atPath: lrcURL.path)
                        try? lyricsData.write(to: lrcURL, options: .atomic)
                        if !lrcExistedBefore { repairedFiles.append(lrcURL) }
                    }
                }
                guard LocalMapScan.readable(existing),
                      try hash(Data(contentsOf: existingURL)) == entry.sha256 else {
                    throw MusicWorkspaceError.unavailable
                }
                tracks.append(existing); entries.append(old)
                continue
            }
            if let existing = try await db.fetchTrack(contentSHA256: entry.sha256), LocalMapScan.readable(existing),
               try hash(Data(contentsOf: URL(fileURLWithPath: existing.filePath))) == entry.sha256 {
                tracks.append(existing)
                entries.append(.init(catalogueKey: entry.key,trackID: existing.id,filePath: existing.filePath,
                    contentDigest: entry.sha256,isOwnedCopy: false,artworkHash: existing.artworkHash))
                continue
            }
            if !created { try fm.createDirectory(at: attempt,withIntermediateDirectories: true); created = true }
            if try await db.fetchTrack(id: track.id) != nil { track.id = UUID() }
            for name in [entry.audioPath,entry.lyricsPath] {
                guard name == (name as NSString).lastPathComponent else { throw MusicWorkspaceError.unavailable }
                let data = try Data(contentsOf: flight.directory.appendingPathComponent(name))
                guard hash(data) == flight.digests[name] else { throw CocoaError(.fileReadCorruptFile) }
                try data.write(to: attempt.appendingPathComponent(name),options: .withoutOverwriting)
            }
            let url = attempt.appendingPathComponent(entry.audioPath)
            guard try hash(Data(contentsOf: url)) == entry.sha256 else { throw CocoaError(.fileReadCorruptFile) }
            track.filePath = url.path
            track.relativePath = attempt.lastPathComponent + "/" + entry.audioPath
            track.dateModified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? Date()
            track.dateAdded = Date()
            track.sourceID = source.id
            tracks.append(track)
            entries.append(.init(catalogueKey: entry.key,trackID: track.id,filePath: url.path,
                                 contentDigest: entry.sha256,artworkHash: track.artworkHash))
            let measured = try await analyzer.analyze(track: track)
            let fp = flight.fingerprints[entry.trackID].map { MapMeasurementWriter.record(from: $0,for: track) }
            records.append(MapMeasurementWriter.record(from: measured,for: track,existing: fp))
            vectors.append(LocalMapScan.features(measured,id: track.id))
        }
        let art = try flight.artwork.map { key, bytes in
            guard hash(bytes) == key else { throw CocoaError(.fileReadCorruptFile) }
            return CachedArtwork(hash: key,mimeType: "image/png",width: 1200,height: 1200,data: bytes)
        }
        try Task.checkCancellation()
        let receipt = try await db.commitFlight(.init(packID: packID,packRevision: flight.revision,source: source,
            tracks: tracks,artworkRecords: art,entries: entries,mapMeasurements: records,sonicFeatures: vectors))
        committed = true
        return receipt
    }
}
