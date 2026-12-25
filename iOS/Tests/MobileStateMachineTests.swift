import AVFoundation
import XCTest
@testable import SonoKeep
@testable import SonoKeepAudio
@testable import SonoKeepCore

/// Presses the buttons of the iPhone and iPad player and listens to every sample that comes out.
@MainActor
final class MobileStateMachineTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepPhonePlayer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func songs(_ lengths: [Int], albums: Int = 1) throws -> [MarkedSong] {
        try lengths.enumerated().map {
            try MarkedSong(number: $0.offset + 1, frames: $0.element, album: "Album \($0.offset / max(1, albums))", in: folder)
        }
    }

    private func report(_ player: OfflinePhone, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        for problem in player.problems.prefix(5) { XCTFail("\(label): \(problem)", file: file, line: line) }
    }

    /// The simple case first: an album from start to end is its files, one after the other.
    func testAnAlbumIsHeardSampleBySample() async throws {
        let songs = try songs([60_000, 48_000, 100_001, 30_011, 70_000], albums: 9)
        let player = try await OfflinePhone(songs: songs, in: folder)
        defer { player.close() }
        await player.listen(400_000)
        XCTAssertEqual(player.controller.playbackStatus, .stopped)
        let runs = player.runs()
        XCTAssertEqual(runs.map(\.song), [1, 2, 3, 4, 5])
        XCTAssertEqual(runs.dropFirst().map(\.frame), [0, 0, 0, 0])
        XCTAssertEqual(runs.dropFirst().map(\.count), [48_000, 100_001, 30_011, 70_000])
        player.checkEverySample()
        report(player, "album")
    }

    /// The second press comes before the first one's fade has reached the speaker. Removing the playing song and undoing do
    /// the same: they stop and start at once.
    func testTwoPressesInARowDoNotClick() async throws {
        let songs = try songs([120_000, 120_000, 120_000], albums: 9)
        for name in ["stop and play", "pause and next", "pause and seek", "remove the playing song"] {
            let player = try await OfflinePhone(songs: songs, in: folder)
            defer { player.close() }
            let controller = player.controller
            controller.pauseFadeMilliseconds = 120
            await player.listen(22_000)
            await player.letReaderCatchUp()
            switch name {
            case "stop and play":
                controller.stopPlayback()
                await controller.playQueueIndex(1)
            case "pause and next":
                controller.pausePlayback()
                await controller.nextTrack()
            case "pause and seek":
                controller.pausePlayback()
                controller.seek(to: 1.013)
                try await Task.sleep(for: .milliseconds(30))
                controller.resumePlayback()
            default:
                controller.removeQueueItem(at: [0])
                try await Task.sleep(for: .milliseconds(30))
            }
            await player.settle()
            await player.listen(20_000)
            player.checkSteps(below: 0.02)
            XCTAssertGreaterThan(player.left.suffix(4_800).max() ?? 0, 0.4, "\(name): nothing is heard")
            report(player, name)
        }
    }

    /// The next song is decoded two to three seconds ahead, so it is heard although Repeat One has been switched on.
    func testRepeatOneInTheLastSecondsKeepsTheQueueAtTheSongThatIsHeard() async throws {
        let songs = try songs([60_000, 60_000, 60_000], albums: 9)
        let player = try await OfflinePhone(songs: songs, in: folder)
        defer { player.close() }
        let controller = player.controller
        for _ in 0..<2_000 where controller.engine.decoderStream?.currentTrack.id != songs[1].track.id {
            try await Task.sleep(for: .milliseconds(1))
        }
        controller.repeatMode = .one
        await player.listen(80_000)
        await player.checkWhatIsShown()
        report(player, "repeat one")
        XCTAssertEqual(controller.currentTrack?.id, songs[1].track.id)
        XCTAssertEqual(controller.currentQueueIndex, 1)
    }

    /// The first piece after a jump or skip lasts less than a tenth of a second. The rest has to be there by then, also when
    /// the device takes large blocks as it does with a locked screen.
    func testNoHoleFollowsAJumpOrSkip() async throws {
        let songs = try songs([130_000, 130_000, 130_000], albums: 9)
        let player = try await OfflinePhone(songs: songs, in: folder)
        defer { player.close() }
        player.blockFrames = 4_096
        for name in ["seek", "next", "seek again"] {
            await player.listen(30_000)
            try await Task.sleep(for: .milliseconds(250)) // The buffer is full.
            if name == "next" {
                await player.controller.nextTrack()
            } else {
                player.controller.seek(to: 0.3)
            }
            for _ in 0..<2_000 where player.controller.engine.renderContext?.isPlayingFlag.load(ordering: .acquiring) != true {
                try await Task.sleep(for: .milliseconds(1))
            }
            try await Task.sleep(for: .milliseconds(40))
            // Two blocks as fast as a phone takes them.
            let start = player.left.count
            for _ in 0..<2 {
                player.takeBlock()
                try await Task.sleep(for: .milliseconds(40))
            }
            let silent = player.right[(start + 480)...].filter { $0 == 0 }.count
            XCTAssertEqual(silent, 0, "\(name): frames of silence in the middle of the music")
        }
        player.checkSteps(below: 0.02)
        report(player, "jump")
    }

    /// Any change of the queue, and switching crossfade off, reaches the decoder while two songs are already mixed.
    func testAFadeThatHasBegunIsFinished() throws {
        let songs = try songs([96_000, 96_000])
        for change in ["nothing", "crossfade off", "next song opened again", "no next song", "stop at the end"] {
            let stream = MobileGaplessDecoderStream(
                track: songs[0].track, decoder: try AudioDecoderFactory.open(track: songs[0].track), outputSampleRate: 48_000,
                crossfadeEnabled: true, crossfadeDurationSeconds: 0.5
            )
            defer { stream.close() }
            var other = songs[1].track
            other.album = "Another album"
            stream.setPreloadedNext(track: other, decoder: try AudioDecoderFactory.open(track: other))
            var left: [Float] = []
            var l = [Float](repeating: 0, count: 4_000), r = l
            while true {
                let block = try stream.readStereoFrames(left: &l, right: &r, maxFrames: 4_000)
                left += l.prefix(block.frames)
                if left.count == 84_000 {
                    switch change {
                    case "crossfade off": stream.updateCrossfade(enabled: false, durationSeconds: 0.5)
                    case "next song opened again": stream.setPreloadedNext(track: other, decoder: try AudioDecoderFactory.open(track: other))
                    case "no next song": stream.clearPreloadedNext()
                    case "stop at the end": stream.setStopAtEndOfCurrentTrack(true, fadeOutSeconds: 0)
                    default: break
                    }
                }
                if block.reachedEOF || block.frames == 0 { break }
            }
            XCTAssertEqual(left.count, 2 * 96_000 - 24_000, change)
            let step = zip(left, left.dropFirst()).map { abs($1 - $0) }.max() ?? 1
            XCTAssertLessThan(step, 0.02, "\(change): a click")
            XCTAssertTrue(left.suffix(72_000).elementsEqual(songs[1].left.suffix(72_000)), "\(change): the next song is not heard as it is")
        }
    }
}

struct RepeatableRandom: RandomNumberGenerator {
    private var state: UInt64
    init(_ seed: UInt64) {
        state = seed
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
struct MarkedSong {
    static let frameBits = 17
    static let scale = Float(1 << 23)
    static let sampleRate = 48_000

    let number: Int
    let track: Track
    let left: [Float]
    var frames: Int { left.count }

    static func right(song: Int, frame: Int) -> Float { Float(song << frameBits | frame) / scale }

    /// - Parameter promised: the length the file claims, if it is another one.
    init(number: Int, frames: Int, album: String, promised: Int? = nil, in folder: URL) throws {
        precondition(number >= 1 && frames < 1 << Self.frameBits)
        self.number = number
        let cycles = max(1, (Double(60 + number * 3) * Double(frames) / Double(Self.sampleRate)).rounded())
        let step = 2 * Double.pi * cycles / Double(frames)
        left = (0..<frames).map { Float(0.5 * sin(step * Double($0))) }
        var samples = [Float](repeating: 0, count: frames * 2)
        for frame in 0..<frames {
            samples[frame * 2] = left[frame]
            samples[frame * 2 + 1] = Self.right(song: number, frame: frame)
        }
        func little(_ value: Int, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
        let claimed = (promised ?? frames) * 8
        var file = Data("RIFF".utf8)
        file += little(36 + claimed, 4)
        file += Data("WAVEfmt ".utf8)
        file += little(16, 4) + little(3, 2) + little(2, 2) + little(Self.sampleRate, 4)
        file += little(Self.sampleRate * 8, 4) + little(8, 2) + little(32, 2)
        file += Data("data".utf8)
        file += little(claimed, 4)
        file += samples.withUnsafeBytes { Data($0) }
        let url = folder.appendingPathComponent("song-\(number).wav")
        try file.write(to: url)
        track = Track(
            filePath: url.path, format: .wav, codecName: "WAV", sampleRate: Self.sampleRate, bitDepth: 32, channels: 2,
            durationSeconds: Double(promised ?? frames) / Double(Self.sampleRate), isLossless: true,
            title: "Song \(number)", artists: ["Artist"], album: album, albumArtists: ["Artist"], trackNumber: number
        )
    }
}

/// The real engine and controller of the phone, playing into memory several times faster than time passes.
/// Nothing reaches a speaker: `AVAudioEngine` is set to manual rendering and never asked for a block.
@MainActor
final class OfflinePhone {
    let controller: MobilePlaybackController
    let songs: [MarkedSong]
    private var songsByID: [UUID: MarkedSong] = [:]
    private var output: AVAudioEngine?

    private(set) var left: [Float] = []
    private(set) var right: [Float] = []
    private(set) var presses: [(name: String, at: Int)] = []
    private(set) var problems: [String] = []
    var blockFrames = 512
    /// Frames between two looks of the app at the engine: a tenth of a second, or three quarters with a locked screen.
    var pollsEvery = 4_800
    private var sincePoll = 0
    private var endsOfMusic: [ClosedRange<Int>] = []
    private var wasOver = false
    private var open = 0
    private var later: [(at: Int, work: @MainActor () -> Void)] = []
    private var shownIndex = 0
    private var isStuck = false

    init(songs: [MarkedSong], in folder: URL, startAt index: Int = 0) async throws {
        self.songs = songs
        for song in songs { songsByID[song.track.id] = song }
        let name = "SonoKeepPhonePlayer-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        controller = MobilePlaybackController(
            database: try LibraryDatabase.inMemory(), engine: MobileAudioEngine(enableAudioSession: false), musicDirectoryURL: folder,
            userDefaults: defaults, enableSystemIntegration: false
        )
        controller.replayGainSettings.mode = .off // It would lower songs without loudness tags.
        await controller.play(tracks: songs.map(\.track), startingAt: index, sourceLabel: nil, elapsedSeconds: 0, startPaused: true)
        let mirrored = Mirror(reflecting: controller.engine).children.first { $0.label == "audioEngine" }?.value
        let output = try XCTUnwrap(mirrored as? AVAudioEngine)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Double(MarkedSong.sampleRate), channels: 2))
        try output.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
        self.output = output
        press("play") { [controller] in controller.resumePlayback() }
        await settle()
    }

    func close() { controller.stopPlayback() }

    func problem(_ text: String) { problems.append("\(text) [at \(left.count), after \(presses.suffix(5).map { "\($0.name)@\($0.at)" })]") }

    // MARK: - The listener

    /// A button is never pressed so soon after another that the reader has not even begun to fill the buffer.
    func letReaderCatchUp() async {
        for _ in 0..<200 {
            guard controller.engine.status == .playing, let context = controller.engine.renderContext,
                  !context.decoderFinishedFlag.load(ordering: .acquiring), context.ringBuffer.availableToRead < 12_000 else { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    func press(_ name: String, _ work: @escaping @MainActor () async -> Void) {
        presses.append((name, left.count))
        open += 1
        Task { @MainActor in
            await letReaderCatchUp()
            await work()
            open -= 1
        }
    }

    /// Something that happens by itself a little later.
    func after(_ frames: Int, _ work: @escaping @MainActor () -> Void) { later.append((left.count + frames, work)) }

    /// Lets the device play `frames` more, or as long as anything can still be playing.
    func listen(_ frames: Int) async {
        let target = left.count + frames
        var idle = 0
        while left.count < target, !isStuck {
            idle = await renderBlock() ? 0 : idle + 1
            if idle > 0 { try? await Task.sleep(for: .milliseconds(1)) }
            if idle > 20, open == 0, later.isEmpty, controller.engine.status != .playing, controller.engine.status != .loading { return }
            if idle > 8_000 {
                isStuck = true
                problem("no sound any more: \(controller.engine.status), \(controller.playbackStatus), \(shownSong), \(open) presses open")
            }
        }
    }

    /// Waits until everything asked for has been done.
    func settle() async {
        for _ in 0..<8_000 where open > 0 || controller.engine.status == .loading { try? await Task.sleep(for: .milliseconds(1)) }
        if open > 0 || controller.engine.status == .loading { problem("still \(controller.engine.status) with \(open) presses open") }
    }

    /// - Returns: whether the device has taken a block.
    private func renderBlock() async -> Bool {
        while let index = later.firstIndex(where: { $0.at <= left.count || output?.isRunning != true }) { later.remove(at: index).work() }
        await Task.yield()
        guard output?.isRunning == true, let context = controller.engine.renderContext else { return false }
        // Faster than time, so the device waits for the reader instead of playing silence.
        if controller.engine.status == .playing, context.isPlayingFlag.load(ordering: .acquiring), !(context.ringBuffer.isFlushPending && context.ringBuffer.availableToWrite < 16_384),
           !context.decoderFinishedFlag.load(ordering: .acquiring), context.ringBuffer.availableToRead < blockFrames + 1_024 { return false }
        takeBlock()
        if !context.isPlayingFlag.load(ordering: .acquiring) || controller.engine.status == .loading {
            // What is heard while a song opens or a place is sought depends on real time.
            try? await Task.sleep(for: .microseconds(blockFrames * 4))
        }
        return true
    }

    /// One block for the device, whether the reader is ready or not.
    func takeBlock() {
        guard let context = controller.engine.renderContext else { return }
        var l = [Float](repeating: 0, count: blockFrames), r = l
        sincePoll += blockFrames
        l.withUnsafeMutableBufferPointer { l in
            r.withUnsafeMutableBufferPointer { r in
                if sincePoll >= pollsEvery, controller.engine.status == .playing {
                    sincePoll = 0
                    controller.engine.renderWaveMTestingBlock(left: l.baseAddress!, right: r.baseAddress!, frameCount: blockFrames)
                } else {
                    context.render(left: l.baseAddress!, right: r.baseAddress!, frameCount: blockFrames)
                }
            }
        }
        // At another speed or with an equalizer the last wave of the music does not end at zero, and the filters remember it.
        let isOver = context.decoderFinishedFlag.load(ordering: .acquiring) && context.ringBuffer.availableToRead == 0
        if isOver || wasOver { endsOfMusic.append(left.count...(left.count + blockFrames)) }
        wasOver = isOver || (wasOver && l.allSatisfy { $0 == 0 })
        left += l
        right += r
    }

    // MARK: - What is shown

    private var shownSong: String { controller.currentTrack.flatMap { songsByID[$0.id] }.map { "song \($0.number)" } ?? "nothing" }

    /// While music plays, the song on screen is the one that sounds, it is the current one of the queue, and the position is right.
    func checkWhatIsShown() async {
        await settle()
        let start = left.count
        while !isStuck {
            await listen(blockFrames)
            guard controller.engine.status == .playing else { return }
            guard let here = left.isEmpty ? nil : place(of: left.count - 1) else { continue }
            let shown = controller.currentTrack.flatMap { songsByID[$0.id] }?.number ?? 0
            let position = controller.engine.currentPlaybackTimeSeconds * Double(MarkedSong.sampleRate)
            let index = controller.currentQueueIndex
            var queued = controller.queue.indices.contains(index) ? songsByID[controller.queue[index].id]?.number ?? 0 : 0
            // A song taken out of the queue in the last seconds before it is in the sound buffer already.
            if !controller.queue.contains(where: { $0.id == controller.currentTrack?.id }) { queued = shown }
            // A start in the first ten milliseconds of a song plays it from the beginning.
            if shown == here.song, abs(position - Double(here.frame + 1)) <= 480, queued == shown { return }
            // The app looks at the engine now and then only, and after a short song once more.
            if left.count > start + 3 * pollsEvery + 20_000 {
                problem("song \(here.song) frame \(here.frame) sounds, song \(shown) at \(Int(position)) is shown, song \(queued) is current in the queue")
                return
            }
        }
    }

    // MARK: - What was heard

    struct Run { var song: Int; var frame: Int; var at: Int; var count: Int
        var end: Int { at + count }
        var lastFrame: Int { frame + count - 1 }
    }

    /// Song and frame of a sample that reached the device unchanged.
    func place(of index: Int) -> (song: Int, frame: Int)? {
        let value = Double(right[index]) * Double(MarkedSong.scale)
        let whole = value.rounded()
        guard whole >= Double(1 << MarkedSong.frameBits), whole < 8_388_608, abs(value - whole) < 0.02 else { return nil }
        let song = Int(whole) >> MarkedSong.frameBits, frame = Int(whole) & (1 << MarkedSong.frameBits - 1)
        guard songs.indices.contains(song - 1), frame < songs[song - 1].frames, songs[song - 1].left[frame] == left[index] else { return nil }
        return (song, frame)
    }

    /// Stretches of one song that reached the device unchanged, sample after sample.
    func runs() -> [Run] {
        var runs: [Run] = []
        var index = 0
        while index < left.count {
            guard let start = place(of: index) else { index += 1; continue }
            var run = Run(song: start.song, frame: start.frame, at: index, count: 1)
            while run.end < left.count, let next = place(of: run.end), next.song == run.song, next.frame == run.lastFrame + 1 { run.count += 1 }
            runs.append(run)
            index = run.end
        }
        return runs
    }

    private func wasPressed(_ from: Int, _ to: Int) -> Bool { presses.contains { $0.at >= from && $0.at <= to } }

    /// Checks sample by sample that nothing was lost, repeated or cut hard.
    func checkEverySample() {
        let runs = runs()
        for (before, here) in zip(runs, runs.dropFirst()) {
            let isAtEnd = before.lastFrame == songs[before.song - 1].frames - 1
            if here.at == before.end {
                if !(isAtEnd && here.frame == 0) {
                    problems.append("song \(before.song) frame \(before.lastFrame) is followed by song \(here.song) frame \(here.frame) at \(here.at)")
                }
            } else if !isAtEnd, !wasPressed(before.end - 40_000, here.at) {
                problems.append("""
                    the sound changes at \(before.end) after song \(before.song) frame \(before.lastFrame), until song \(here.song) \
                    frame \(here.frame) at \(here.at), and nobody asked
                    """)
            }
        }
    }

    /// The largest jump between two neighbouring samples.
    func checkSteps(below limit: Float) {
        var best: (step: Float, at: Int) = (0, 0)
        for index in left.indices.dropFirst() {
            let step = abs(left[index] - left[index - 1])
            if step > limit, left[index] == 0 || left[index - 1] == 0, endsOfMusic.contains(where: { $0.contains(index) }) { continue }
            if step > best.step || !step.isFinite { best = (step, index) }
        }
        guard best.step > limit else { return }
        let near = presses.filter { $0.at > best.at - 40_000 && $0.at < best.at + 5_000 }.map { "\($0.name)@\($0.at)" }
        let around = runs().filter { $0.end > best.at - 12_000 && $0.at < best.at + 8_000 }
            .map { "song \($0.song) \($0.frame)...\($0.lastFrame) at \($0.at)" }
        let samples = left[max(0, best.at - 2)...min(left.count - 1, best.at + 1)].map { String(format: "%.3f", Double($0)) }
        problems.append("a click of \(best.step) at \(best.at), \(samples), heard \(around), near \(near)")
    }
}
