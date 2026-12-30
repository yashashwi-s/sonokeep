import AVFoundation
import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

/// Repeatable random numbers.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) {
        state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678
        state = next() // Neighbouring seeds would otherwise give the same numbers, only shifted by one.
    }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func below(_ limit: Int) -> Int { limit <= 0 ? 0 : Int(next() % UInt64(limit)) }
    mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
    mutating func pick<T>(_ items: [T]) -> T { items[below(items.count)] }
}

/// A song that says of every sample which song it belongs to and where in it.
/// Left: a tone that starts and ends at zero, so that a cut shows as a jump. Right: song number and frame number.
struct CountedSong {
    static let frameBits = 17
    static let scale = Float(1 << 23)

    let number: Int
    var track: Track
    let left: [Float]
    var frames: Int { left.count }

    static func right(song: Int, frame: Int) -> Float { Float(song << frameBits | frame) / scale }

    init(number: Int, frames: Int, album: String, sampleRate: Int = 44_100, in folder: URL) throws {
        precondition(number >= 1 && frames < 1 << Self.frameBits)
        self.number = number
        let cycles = max(1, (Double(60 + number * 3) * Double(frames) / Double(sampleRate)).rounded())
        let step = 2 * Double.pi * cycles / Double(frames)
        let tone = (0..<frames).map { Float(0.5 * sin(step * Double($0))) }
        left = tone
        var samples = [Float](repeating: 0, count: frames * 2)
        for frame in 0..<frames {
            samples[frame * 2] = tone[frame]
            samples[frame * 2 + 1] = Self.right(song: number, frame: frame)
        }
        let url = folder.appendingPathComponent("song-\(number).wav")
        try Self.floatWAV(samples, channels: 2, sampleRate: sampleRate).write(to: url)
        track = Track(
            filePath: url.path, format: .wav, sampleRate: sampleRate, bitDepth: 32, channels: 2,
            durationSeconds: Double(frames) / Double(sampleRate), isLossless: true,
            title: "Song \(number)", artists: ["Artist"], album: album, albumArtists: ["Artist"], trackNumber: number
        )
    }

    static func floatWAV(_ samples: [Float], channels: Int, sampleRate: Int) -> Data {
        func little(_ value: Int, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
        let audio = samples.withUnsafeBytes { Data($0) }
        var file = Data("RIFF".utf8)
        file += little(36 + audio.count, 4)
        file += Data("WAVEfmt ".utf8)
        file += little(16, 4) + little(3, 2) + little(channels, 2) + little(sampleRate, 4)
        file += little(sampleRate * channels * 4, 4) + little(channels * 4, 2) + little(32, 2)
        file += Data("data".utf8)
        file += little(audio.count, 4)
        return file + audio
    }
}

/// Ends the tests with a crash report, which shows where every thread is, when the main thread stands still for two minutes.
/// On 25 December 2026 a run hung for an hour in one of the player tests and nothing said where.
private final class StandstillWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var last = ContinuousClock.now
    private var isOver = false

    init() {
        let thread = Thread { [self] in
            while true {
                Thread.sleep(forTimeInterval: 1)
                let (last, isOver) = lock.withLock { (self.last, self.isOver) }
                if isOver { return }
                if .now - last > .seconds(120) { fatalError("The main thread has stood still for two minutes in a player test.") }
            }
        }
        thread.name = "Standstill watch"
        thread.start()
    }

    func tick() { lock.withLock { last = .now } }
    func end() { lock.withLock { isOver = true } }
}

/// The real player with a queue, playing into memory several times faster than time passes. Nothing reaches a speaker.
@MainActor
final class OfflinePlayer {
    let engine = AudioPlaybackEngine()
    let queue = PlayQueueManager()
    let songs: [CountedSong]
    private var songsByID: [UUID: CountedSong] = [:]

    /// Everything the device has played.
    private(set) var left: [Float] = []
    private(set) var right: [Float] = []
    private(set) var finished: [(song: Int, at: Int)] = []
    private(set) var commands: [(name: String, at: Int)] = []
    private(set) var problems: [String] = []
    /// Set false for a device that plays silence when the reader is late, as real ones do.
    var waitsForTheReader = true
    var preloadsNext = true
    /// What the app says about songs beside others of their album.
    var playsInAlbum: [Int: Bool] = [:]
    var speed: Double
    private var device: Task<Void, Never>?
    private var starvedSince: ContinuousClock.Instant?
    /// Blocks played without music, because the test machine held up the reader before a button was pressed.
    private var lateReader: [Range<Int>] = []
    /// What the engine was doing, noted whenever it changes.
    private(set) var states: [(name: String, at: Int)] = []
    private var pending = 0
    private var rate = 44_100.0
    private(set) var blockFrames = 512

    init(songs: [CountedSong], outputRate: Double = 0, speed: Double = 8) {
        self.songs = songs
        self.speed = speed
        for song in songs { songsByID[song.track.id] = song }
        engine.offlineOutputRateForTesting = outputRate
        engine.volume = 1
        engine.replayGainSettings.mode = .off // It would lower songs without loudness tags.
        engine.onTrackFinished = { [weak self] track in
            guard let self, let song = self.songsByID[track.id] else { return }
            self.finished.append((song.number, self.left.count))
            self.run { await self.songEnded(track) }
        }
        let watch = StandstillWatch()
        device = Task { @MainActor [weak self] in
            defer { watch.end() }
            while !Task.isCancelled {
                watch.tick()
                guard let self else { return }
                let rate = self.renderBlock()
                try? await Task.sleep(for: .microseconds(Int(Double(self.blockFrames) / rate / self.speed * 1_000_000)))
            }
        }
    }

    func close() {
        device?.cancel()
        engine.stop()
    }

    func problem(_ text: String) { problems.append("\(text) [at \(left.count), after \(commands.suffix(4).map(\.name))]") }
    func command(_ name: String) { commands.append((name, left.count)) }

    // MARK: - The device

    private func renderBlock() -> Double {
        let state = engine.renderState
        let doing = "\(engine.status) \(shownSong)\(state.isEndMarked ? ", end marked" : "")" + (state.ringBuffer.availableToRead < blockFrames ? " short" : "")
        if states.last?.name != doing { states.append((doing, left.count)) }
        // After a jump the buffer still counts as full until the device takes its next block, which is a silent one. Waiting for
        // the reader here would be waiting for each other: the reader needs room for four of its chunks.
        let holdsUpTheReader = state.ringBuffer.isFlushPending
            && state.ringBuffer.availableToWrite < (rate >= 176_400 ? 16_384 : 8_192)
        if waitsForTheReader, !holdsUpTheReader, engine.status == .playing, !state.isEndMarked, state.ringBuffer.availableToRead < blockFrames {
            let since = starvedSince ?? .now
            starvedSince = since
            if .now - since > .seconds(10) {
                problem("no sound for ten seconds while playing \(shownSong)")
                starvedSince = .now
            }
            return rate
        }
        if !state.isEndMarked, !state.ringBuffer.isFlushPending, state.ringBuffer.availableToRead < blockFrames {
            // The reader is late and Pause, Next or Stop was pressed. The device waits no longer then, so the music stops before
            // the fade is over. A real device plays eight times slower than this one and never gets there.
            // With an equalizer on, the limiter puts the end of that silence a little later.
            lateReader.append(left.count..<(left.count + blockFrames + 1 + TruePeakLookahead.delay))
        }
        starvedSince = nil
        guard let buffer = engine.renderOfflineForTesting(frameCount: blockFrames), let data = buffer.floatChannelData else {
            return rate
        }
        left.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
        right.append(contentsOf: UnsafeBufferPointer(start: data[1], count: Int(buffer.frameLength)))
        rate = max(8_000, buffer.format.sampleRate)
        engine.pollRenderEvents()
        return rate
    }

    func setBlock(_ frames: Int) { blockFrames = max(16, min(4_096, frames)) }

    /// Lets the device play `frames` more, or as long as anything can still be playing.
    func listen(_ frames: Int) async {
        let target = left.count + frames
        var idle = 0
        var moved = ContinuousClock.now
        while left.count < target {
            if .now - moved > .seconds(45) {
                problem("silent for 45 seconds: \(engine.status), \(shownSong), \(pending) commands open, "
                    + "\(engine.renderState.ringBuffer.availableToRead) frames buffered, end marked \(engine.renderState.isEndMarked)")
                return
            }
            let before = left.count
            try? await Task.sleep(for: .milliseconds(2))
            if left.count != before { moved = .now }
            idle = left.count == before && engine.status != .loading && pending == 0 ? idle + 1 : 0
            if engine.status != .playing, idle > 20 { return }
        }
    }

    /// Waits until everything asked for has been done.
    func settle() async {
        let deadline = ContinuousClock.now + .seconds(20)
        while pending > 0 || engine.status == .loading {
            if .now > deadline {
                problem("still \(engine.status) with \(pending) commands open after twenty seconds")
                return
            }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    func run(_ work: @escaping @MainActor () async -> Void) {
        pending += 1
        Task { @MainActor in
            await work()
            pending -= 1
        }
    }

    // MARK: - The part the app does

    var shownSong: String { engine.currentTrack.flatMap { songsByID[$0.id] }.map { "song \($0.number)" } ?? "nothing" }

    func play(_ songs: [CountedSong], startAt index: Int = 0) async {
        queue.replaceQueue(songs.map(\.track.id), startAt: index)
        await playCurrent()
    }

    func playCurrent(at seconds: Double = 0) async {
        guard let id = queue.currentTrackID, let song = songsByID[id] else { return }
        do {
            try await engine.play(track: song.track, startAt: seconds, playsInAlbum: playsInAlbum[song.number])
            preload()
        } catch {
            problem("song \(song.number) does not play: \(error)")
        }
    }

    func next() async {
        if queue.nextTrack(manual: true) != nil { await playCurrent() } else { engine.stop() }
    }

    func previous() async {
        if queue.previousTrack() != nil { await playCurrent() }
    }

    func preload() {
        guard preloadsNext, let id = queue.trackIDWhenSongEnds, let song = songsByID[id] else {
            engine.preloadNext(track: nil)
            return
        }
        engine.preloadNext(track: song.track, playsInAlbum: playsInAlbum[song.number])
    }

    private func songEnded(_ track: Track) async {
        guard engine.status == .stopped else {
            // The engine has gone on by itself.
            guard let now = engine.currentTrack else { return }
            guard queue.currentTrackID == track.id || queue.trackIDWhenSongEnds == now.id else { return }
            let nextID = queue.nextTrack()
            if nextID == nil {
                engine.stop()
            } else if nextID != now.id {
                command("queue changed")
                await playCurrent()
            } else {
                preload()
            }
            return
        }
        guard queue.currentTrackID == track.id || queue.playingIndex == nil else { return }
        if queue.nextTrack() != nil { await playCurrent() }
    }

    // MARK: - What was heard

    struct Run { var song: Int; var frame: Int; var at: Int; var count: Int
        var end: Int { at + count }
        var lastFrame: Int { frame + count - 1 }
    }

    private lazy var frameCounts: [Int: Int] = Dictionary(uniqueKeysWithValues: songs.map { ($0.number, $0.frames) })
    private lazy var tones: [Int: [Float]] = Dictionary(uniqueKeysWithValues: songs.map { ($0.number, $0.left) })

    /// Song and frame of a sample that reached the device unchanged.
    func place(of index: Int) -> (song: Int, frame: Int)? {
        let value = Double(right[index]) * Double(CountedSong.scale)
        let whole = value.rounded()
        guard whole >= Double(1 << CountedSong.frameBits), whole < 8_388_608, abs(value - whole) < 0.02 else { return nil }
        let number = Int(whole)
        let song = number >> CountedSong.frameBits
        let frame = number & (1 << CountedSong.frameBits - 1)
        guard let frames = frameCounts[song], frame < frames, abs(tones[song]![frame] - left[index]) < 1e-6 else { return nil }
        return (song, frame)
    }

    /// Stretches of one song that reached the device unchanged, sample after sample.
    func runs() -> [Run] {
        var runs: [Run] = []
        var index = 0
        while index < left.count {
            guard let start = place(of: index) else { index += 1; continue }
            var run = Run(song: start.song, frame: start.frame, at: index, count: 1)
            left.withUnsafeBufferPointer { l in
                right.withUnsafeBufferPointer { r in
                    tones[start.song]!.withUnsafeBufferPointer { tone in
                        let limit = min(l.count - index, tone.count - start.frame)
                        while run.count < limit, abs(l[index + run.count] - tone[start.frame + run.count]) < 1e-6,
                              abs(r[index + run.count] - CountedSong.right(song: start.song, frame: start.frame + run.count)) < 1e-9 {
                            run.count += 1
                        }
                    }
                }
            }
            runs.append(run)
            index += run.count
        }
        return runs
    }

    /// The largest jump between two neighbouring samples, and where it is.
    func biggestStep(from start: Int = 0) -> (step: Float, at: Int) {
        var best: (Float, Int) = (0, 0)
        guard left.count > start + 1 else { return best }
        for index in (start + 1)..<left.count {
            let step = abs(left[index] - left[index - 1])
            if step > best.0, lateReader.contains(where: { $0.contains(index) }) { continue }
            if step > best.0 || !step.isFinite { best = (step, index) }
        }
        return best
    }

    /// Checks sample by sample that nothing was lost, repeated or cut hard.
    func checkEverySample(crossfades: Bool = false) {
        let runs = runs()
        func isAtEnd(_ run: Run) -> Bool { run.lastFrame == frameCounts[run.song]! - 1 }
        func name(_ run: Run, _ frame: Int) -> String { "song \(run.song) frame \(frame)" }
        for (before, here) in zip(runs, runs.dropFirst()) {
            if here.at == before.end {
                if !(isAtEnd(before) && here.frame == 0) {
                    problems.append("\(name(before, before.lastFrame)) is followed by \(name(here, here.frame)) at \(here.at)")
                }
            } else if !isAtEnd(before) && !crossfades {
                // Something was faded here. There has to be a reason for it.
                if !commands.contains(where: { $0.at >= before.end - 2 * 4_096 && $0.at <= here.at }) {
                    problems.append("""
                        the sound changes at \(before.end) after \(name(before, before.lastFrame)), until \(name(here, here.frame)) \
                        at \(here.at), and nobody asked
                        """)
                }
            }
        }
        // A song that was heard to its end has ended once, soon after.
        guard !crossfades else { return }
        let late = 4 * 4_096
        let ends = runs.filter(isAtEnd)
        for end in ends {
            let calls = finished.filter { $0.song == end.song && $0.at >= end.end && $0.at <= end.end + late }.count
            let interrupted = commands.contains { $0.at >= end.end - late && $0.at <= end.end + late }
            if calls != 1 && !interrupted {
                problems.append("song \(end.song) was heard to its end at \(end.end) and reported \(calls) times")
            }
        }
        for call in finished {
            let heard = ends.contains { $0.song == call.song && $0.end <= call.at && $0.end >= call.at - late }
            let interrupted = commands.contains { $0.at >= call.at - late && $0.at <= call.at }
            if !heard && !interrupted {
                problems.append("song \(call.song) was reported finished at \(call.at), but its end was never heard")
            }
        }
    }

    /// While music plays, the song on screen is the one that sounds and the position is right.
    func checkWhatIsShown() async {
        await settle()
        guard engine.status == .playing, engine.effectivePlaybackSpeedRate == 1 else { return }
        // At a join the screen may be one block behind.
        for attempt in 0..<40 {
            await listen(blockFrames)
            guard engine.status == .playing else { return }
            guard let here = left.isEmpty ? nil : place(of: left.count - 1), let shown = engine.currentTrack.flatMap({ songsByID[$0.id] }) else { continue }
            let rate = Double(shown.track.sampleRate)
            let position = engine.liveCurrentTimeSeconds * rate
            let off = position - Double(here.frame + 1)
            let queued = queue.currentTrackID.flatMap { songsByID[$0] }?.number
            let agrees = shown.number == here.song && abs(off) <= 2 && (queued == shown.number || queue.playingIndex == nil)
            if agrees { return }
            if attempt == 39 {
                problem("song \(here.song) frame \(here.frame) sounds, \(shownSong) at \(Int(position)) is shown, song \(queued ?? 0) is current in the queue")
            }
        }
    }
}
