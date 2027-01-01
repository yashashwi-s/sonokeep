import XCTest
import SwiftUI
import AVFoundation
import SonoKeepCore
import SonoKeepIntegrations
import SonoKeepMetadata
@testable import SonoKeepAudio
@testable import SonoKeep

final class MobilePlaybackTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepMobilePlaybackTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Helpers

    /// Generates a real 16-bit stereo PCM WAV file with phase-controlled sine wave.
    private func writePhaseContinuousWAV(
        to url: URL,
        sampleRate: Int = 48_000,
        frameCount: Int,
        frequencyHz: Double = 440.0,
        amplitude: Double = 0.4,
        startingSampleIndex: Int = 0
    ) throws -> [Float] {
        let channels = 2
        let bitDepth = 16
        let bytesPerSample = bitDepth / 8
        let blockAlign = channels * bytesPerSample
        let byteRate = sampleRate * blockAlign
        let dataSize = frameCount * blockAlign

        var data = Data(capacity: 44 + dataSize)
        data.append(contentsOf: "RIFF".utf8)
        appendLE32(&data, UInt32(36 + dataSize))
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLE32(&data, 16)
        appendLE16(&data, 1) // Linear PCM
        appendLE16(&data, UInt16(channels))
        appendLE32(&data, UInt32(sampleRate))
        appendLE32(&data, UInt32(byteRate))
        appendLE16(&data, UInt16(blockAlign))
        appendLE16(&data, UInt16(bitDepth))
        data.append(contentsOf: "data".utf8)
        appendLE32(&data, UInt32(dataSize))

        var expectedLeft = [Float]()
        expectedLeft.reserveCapacity(frameCount)

        let twoPi = 2.0 * Double.pi
        for f in 0..<frameCount {
            let t = Double(startingSampleIndex + f) / Double(sampleRate)
            let sample = amplitude * sin(twoPi * frequencyHz * t)
            let q = Int16(max(-32767.0, min(32767.0, (sample * 32767.0).rounded())))
            appendLE16(&data, UInt16(bitPattern: q))
            appendLE16(&data, UInt16(bitPattern: q))
            expectedLeft.append(Float(q) / 32768.0)
        }

        try data.write(to: url)
        return expectedLeft
    }

    private func appendLE16(_ data: inout Data, _ value: UInt16) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendLE32(_ data: inout Data, _ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func makeIsolatedUserDefaults() -> UserDefaults {
        let suiteName = "audio.sonokeep.tests.mobileplayback.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private func makeTrack(
        url: URL,
        title: String,
        album: String = "Test Album",
        albumArtist: String = "Test Artist",
        trackNumber: Int? = 1,
        discNumber: Int? = 1,
        durationSeconds: Double = 0.5,
        format: AudioFormat = .wav
    ) -> Track {
        Track(
            filePath: url.path,
            format: format,
            codecName: format.displayName,
            sampleRate: 48_000,
            bitDepth: 16,
            channels: 2,
            durationSeconds: durationSeconds,
            isLossless: format.isLossless,
            title: title,
            artists: [albumArtist],
            album: album,
            albumArtists: [albumArtist],
            trackNumber: trackNumber,
            discNumber: discNumber
        )
    }

    private func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        let sumSq = samples.reduce(Float(0)) { $0 + $1 * $1 }
        return sqrt(sumSq / Float(samples.count))
    }

    // MARK: - Local listening reports

    func testMobileHistoryIncludesPlaysBeyondFirst500AndPreviousYear() async throws {
        let database = try LibraryDatabase(url: tempDir.appendingPathComponent("history.sqlite"))
        defer { database.closeSynchronously() }
        let track = makeTrack(url: tempDir.appendingPathComponent("history.wav"), title: "Repeat", durationSeconds: 60)
        try await database.upsertTrack(track)
        let calendar = Calendar.current
        let year = calendar.component(.year, from: Date())
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: 3, day: 8, hour: 12)))
        let previous = try XCTUnwrap(calendar.date(byAdding: .year, value: -1, to: date))
        for index in 0..<602 {
            let event = PlayHistoryEntry(
                trackID: track.id, trackTitle: track.title, artistDisplay: track.artistDisplay, album: track.album,
                playedAt: index == 0 ? previous : date.addingTimeInterval(Double(index) * 60),
                durationPlayedSeconds: 60, completed: index != 601
            )
            try await database.insertPlayHistoryEntry(event)
        }
        let tracks = try await database.fetchAllTracks()
        let history = try await MobileListeningHistory(database: database, tracks: tracks)
        let insights = try await history.insights(.allTime)
        XCTAssertEqual(insights.totalPlays, 601)
        XCTAssertEqual(insights.topTracks.first?.playCount, 601)
        XCTAssertEqual(insights.totalListeningSeconds, 601 * 60)
        XCTAssertTrue(insights.availableYears.contains(year - 1))
        let review = try await history.yearInReview(year)
        XCTAssertEqual(review.totalPlayCount, 600)
        XCTAssertEqual(review.totalListeningHours, 10, accuracy: 0.001)
        XCTAssertEqual(review.previousYearPlayCount, 1)
        XCTAssertEqual(review.monthlyPlayCounts[2], 600)
        XCTAssertEqual(review.topAlbums.first?.playCount, 600)
    }

    func testLocalReviewPNGOnlyChangesWithTrackTitleWhenVisible() throws {
        let date = Date()
        let year = Calendar.current.component(.year, from: date)
        let event = PlayHistoryEntry(trackID: UUID(), trackTitle: "Private Song", artistDisplay: "Artist",
                                     album: "Album", playedAt: date, durationPlayedSeconds: 180)
        func render(_ title: String, hidden: Bool) throws -> Data {
            var play = event
            play.trackTitle = title
            let report = YearInReviewService().computeReport(year: year, playEvents: [play], libraryTracks: [])
            XCTAssertEqual(report.topTracks.first?.title, title)
            let png = try XCTUnwrap(YearInReviewCardRenderer.renderPNGData(
                report: report, options: YearInReviewCardOptions(hideTrackTitles: hidden)
            ))
            XCTAssertEqual(Array(png.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
            return png
        }
        let hidden = try render("Private Song", hidden: true)
        XCTAssertEqual(hidden, try render("Different Song", hidden: true))
        XCTAssertNil(hidden.range(of: Data("Private Song".utf8)))
        let visible = try render("Private Song", hidden: false)
        XCTAssertNotEqual(visible, hidden)
        XCTAssertNotEqual(visible, try render("Different Song", hidden: false))
    }

    // MARK: - Navigation, workspace, and filtered search

    @MainActor
    func testMobileTabConfigurationValidatesAndRestoresOrder() throws {
        XCTAssertEqual(MobileTabConfiguration(tabs: []).tabs, [.home, .library, .search])
        XCTAssertEqual(MobileTabConfiguration(tabs: [.search, .search]).tabs, [.home, .search, .library])
        let crowded = MobileTabConfiguration(tabs: [.songs, .songs, .albums, .folders, .artists, .home, .search])
        XCTAssertEqual(crowded.tabs, [.songs, .albums, .folders, .search, .library])
        let restored = try JSONDecoder().decode(MobileTabConfiguration.self, from: JSONEncoder().encode(crowded))
        XCTAssertEqual(restored, crowded)
        let damaged = try JSONEncoder().encode("artists,unknown,artists,albums,folders,playlists")
        let repaired = try JSONDecoder().decode(MobileTabConfiguration.self, from: damaged)
        XCTAssertEqual(repaired.tabs, [.artists, .albums, .folders, .library, .search])

        let defaults = makeIsolatedUserDefaults()
        func storage() -> AppStorage<MobileTabConfiguration> {
            AppStorage(wrappedValue: MobileTabConfiguration(), MobileTabConfiguration.defaultsKey, store: defaults)
        }
        let preference = storage()
        preference.wrappedValue = crowded
        XCTAssertEqual(storage().wrappedValue, crowded)
        preference.wrappedValue.resetToDefaults()
        XCTAssertEqual(storage().wrappedValue.tabs, [.home, .library, .search])
    }

    @MainActor
    func testMobileSongSwipeActionsPersistIndependently() {
        let defaults = makeIsolatedUserDefaults()
        func leading() -> AppStorage<MobileSongSwipeAction> {
            AppStorage(wrappedValue: MobileSongSwipeAction.defaultLeading, MobileSongSwipeAction.leadingKey, store: defaults)
        }
        func trailing() -> AppStorage<MobileSongSwipeAction> {
            AppStorage(wrappedValue: MobileSongSwipeAction.defaultTrailing, MobileSongSwipeAction.trailingKey, store: defaults)
        }
        XCTAssertEqual(leading().wrappedValue, .playNext)
        XCTAssertEqual(trailing().wrappedValue, .addToQueue)
        let first = leading()
        let second = trailing()
        second.wrappedValue = .none
        for action in MobileSongSwipeAction.allCases {
            first.wrappedValue = action
            XCTAssertEqual(leading().wrappedValue, action)
            XCTAssertEqual(trailing().wrappedValue, .none)
        }
        second.wrappedValue = .editTags
        XCTAssertEqual(trailing().wrappedValue, .editTags)
    }

    @MainActor
    func testInspectorRestoresPracticeAndClampsWidth() {
        let defaults = makeIsolatedUserDefaults()
        func window() -> IPadWorkspacePresentation {
            IPadWorkspacePresentation(preferences: MobileInspectorPreferences(defaults: defaults))
        }
        let workspace = window()
        XCTAssertEqual(workspace.panel, .queue)
        XCTAssertNil(workspace.inspectorWidth)
        workspace.panel = .practice
        workspace.inspectorWidth = 20
        XCTAssertEqual(workspace.inspectorWidth, 280)
        XCTAssertEqual(window().inspectorWidth, 280)
        workspace.inspectorWidth = 1_000
        XCTAssertEqual(window().inspectorWidth, 460)
        workspace.inspectorWidth = 365
        let reopened = window()
        XCTAssertEqual(reopened.panel, .practice)
        XCTAssertEqual(reopened.inspectorWidth, 365)
    }

    @MainActor
    func testMobileSearchFiltersBeforeSongAlbumAndLyricCaps() async throws {
        let db = try LibraryDatabase.inMemory()
        var tracks: [Track] = []
        for index in 0..<300 {
            var track = makeTrack(url: tempDir.appendingPathComponent("ordinary-\(index).wav"),
                                  title: "Overture", album: "Overture \(index)",
                                  albumArtist: "Overture \(index)")
            track.lyricsPlain = "Overture"
            tracks.append(track)
        }
        var rare = makeTrack(url: tempDir.appendingPathComponent("rare.wav"),
                             title: "Overture for strings", album: "Overture for a chamber orchestra",
                             albumArtist: "Overture Chamber Orchestra")
        rare.lyricsPlain = "Overture for strings"
        rare.isLoved = true
        tracks.append(rare)
        try await db.upsertTracks(tracks)
        let store = MobileLibraryStore(database: db, inMemory: true, musicDirectoryURL: tempDir,
                                       userDefaults: makeIsolatedUserDefaults())
        await store.reload()
        let ordinary = await store.search(query: "Overture", limitPerCategory: 1)
        XCTAssertEqual(ordinary.songs.count, 1)
        XCTAssertNotEqual(ordinary.songs.first?.trackID, rare.id)
        let filtered = await store.search(query: "Overture", limitPerCategory: 1, filter: .loved)
        XCTAssertEqual(filtered.songs.map(\.trackID), [rare.id])
        XCTAssertEqual(filtered.lyricsMatches.map(\.trackID), [rare.id])
        XCTAssertEqual(filtered.albums.first?.albumKey, try XCTUnwrap(store.album(containing: rare.id)).id)
        XCTAssertEqual(filtered.artists.map(\.name), ["Overture Chamber Orchestra"])
        let expanded = await store.search(query: "Overture", limitPerCategory: 250, filter: .hasLyrics)
        XCTAssertEqual(expanded.songs.count, 250)
        store.applySurgicalTrackPatches(trackIDs: [rare.id]) { $0.isLoved = false }
        let cleared = await store.search(query: "Overture", limitPerCategory: 1, filter: .loved)
        XCTAssertTrue(cleared.isEmpty)
    }

    // MARK: - 1. Format Support & DSD/WMA Refusal

    @MainActor
    func testSupportedFormatsAndExplicitDSDWMARefusal() async throws {
        let supported: [AudioFormat] = [
            .flac, .alac, .aac, .mp3, .wav, .aiff, .ogg, .opus, .wavpack, .ape, .dsf, .dff
        ]
        for format in supported {
            let url = tempDir.appendingPathComponent("sample.\(format.defaultFileExtension)")
            let decision = MobileAudioEngine.validateFormat(at: url, trackFormat: format)
            XCTAssertTrue(decision.isSupported, "Expected \(format.displayName) to be supported on iOS")
        }

        // Explicitly refused WMA (.wma) while DSD (.dsf, .dff) are supported via pure-Swift PCM decimation
        let dsfTrack = makeTrack(url: tempDir.appendingPathComponent("hi.dsf"), title: "DSF", format: .dsf)
        let dffTrack = makeTrack(url: tempDir.appendingPathComponent("hi.dff"), title: "DFF", format: .dff)
        let wmaTrack = makeTrack(url: tempDir.appendingPathComponent("legacy.wma"), title: "WMA", format: .wma)

        XCTAssertTrue(MobileAudioEngine.validateFormat(for: dsfTrack).isSupported)
        XCTAssertTrue(MobileAudioEngine.validateFormat(for: dffTrack).isSupported)

        let wmaDecision = MobileAudioEngine.validateFormat(for: wmaTrack)
        XCTAssertFalse(wmaDecision.isSupported)
        XCTAssertEqual(wmaDecision.refusalReason, SupportedMobileFormats.wmaRefusalReason)

        // Controller surfaces clear one-line refusal error and refuses WMA playback
        let db = try LibraryDatabase(inMemory: true)
        let controller = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: makeIsolatedUserDefaults(),
            enableSystemIntegration: false
        )

        await controller.play(tracks: [wmaTrack], startingAt: 0)
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.lastPlaybackError, SupportedMobileFormats.wmaRefusalReason)
    }

    /// A DSD64 file with a tone in both channels, made the way a converter makes it.
    private func writeToneDSF(to url: URL, hertz: Double, blocks: Int) throws {
        func little(_ value: Int, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }) }
        let rate = 2_822_400.0
        var bytes = Data(capacity: blocks * 4_096)
        var first = 0.0, second = 0.0, frame = 0.0
        for _ in 0..<(blocks * 4_096) {
            var byte: UInt8 = 0
            for bit in 0..<8 {
                let input = 0.4 * sin(2 * Double.pi * hertz * frame / rate)
                let output = second >= 0 ? 1.0 : -1.0
                first += input - output
                second += first - output
                if output > 0 { byte |= 1 << UInt8(bit) }
                frame += 1
            }
            bytes.append(byte)
        }
        var audio = Data()
        for block in 0..<blocks {
            let part = bytes[(block * 4_096)..<((block + 1) * 4_096)]
            audio += part
            audio += part
        }
        var file = Data("DSD ".utf8)
        for (value, size) in [(28, 8), (28 + 52 + 12 + audio.count, 8), (0, 8)] { file += little(value, size) }
        file += Data("fmt ".utf8)
        // Version, raw DSD, two channels, rate, bits, samples for each channel, block size.
        for (value, size) in [(52, 8), (1, 4), (0, 4), (2, 4), (2, 4), (2_822_400, 4), (1, 4), (bytes.count * 8, 8), (4_096, 4), (0, 4)] {
            file += little(value, size)
        }
        file += Data("data".utf8)
        file += little(12 + audio.count, 8)
        file += audio
        try file.write(to: url)
    }

    /// Every page promises DSD. Only the list of formats was tested, and each file was refused when it should play.
    @MainActor
    func testADSDFileIsReallyPlayed() async throws {
        let url = tempDir.appendingPathComponent("tone.dsf")
        try writeToneDSF(to: url, hertz: 440, blocks: 20)
        let track = makeTrack(url: url, title: "DSD", format: .dsf)
        let engine = MobileAudioEngine(enableAudioSession: false)
        try await engine.play(track: track, startAtSeconds: 0, startPaused: true)
        let context = try XCTUnwrap(engine.renderContext)
        let frames = Int(context.outputSampleRate * 0.15)
        let isDecoded = await eventually { context.ringBuffer.availableToRead >= frames }
        XCTAssertTrue(isDecoded)
        var left = [Float](repeating: 0, count: frames)
        var right = left
        XCTAssertEqual(context.ringBuffer.read(left: &left, right: &right, frameCount: frames), frames)
        // 440 Hz crosses zero 88 times in the last tenth of a second.
        let tail = Array(left.suffix(Int(context.outputSampleRate * 0.1)))
        XCTAssertEqual(Double(zeroCrossings(tail)), 88, accuracy: 4)
        XCTAssertGreaterThan(tail.max() ?? 0, 0.1)
        engine.stop()
    }

    // MARK: - 2. Bounded Ring Buffer Memory & Lock-Free Round Trip

    func testBoundedRingBufferMemoryAndWrapAroundRoundTrip() {
        let cap48 = MobileGaplessRingBuffer.recommendedCapacityFrames(forSampleRate: 48_000.0)
        let ring48 = MobileGaplessRingBuffer(capacityPowerOfTwo: cap48)
        // Must stay bounded around 1-4 MB (far under 50 MB total screen-off budget)
        XCTAssertLessThanOrEqual(ring48.memoryFootprintBytes, 4 * 1024 * 1024)
        XCTAssertGreaterThanOrEqual(cap48, 65_536)

        let cap192 = MobileGaplessRingBuffer.recommendedCapacityFrames(forSampleRate: 192_000.0)
        let ring192 = MobileGaplessRingBuffer(capacityPowerOfTwo: cap192)
        XCTAssertLessThanOrEqual(ring192.memoryFootprintBytes, 4 * 1024 * 1024)

        // Wrap-around bit-exact sample integrity test on a 1024-frame ring
        let ring = MobileGaplessRingBuffer(capacityPowerOfTwo: 1024)
        let totalFrames = 3500
        let srcL = (0..<totalFrames).map { Float($0) * 0.0001 }
        let srcR = (0..<totalFrames).map { -Float($0) * 0.0001 }

        var written = 0
        var outL = [Float](repeating: 0, count: totalFrames)
        var outR = [Float](repeating: 0, count: totalFrames)
        var readTotal = 0

        while readTotal < totalFrames {
            if written < totalFrames {
                let toWrite = min(257, totalFrames - written)
                let w = srcL.withUnsafeBufferPointer { lPtr in
                    srcR.withUnsafeBufferPointer { rPtr in
                        ring.write(
                            left: lPtr.baseAddress!.advanced(by: written),
                            right: rPtr.baseAddress!.advanced(by: written),
                            frameCount: toWrite
                        )
                    }
                }
                written += w
            }
            let toRead = min(193, totalFrames - readTotal)
            let r = outL.withUnsafeMutableBufferPointer { lPtr in
                outR.withUnsafeMutableBufferPointer { rPtr in
                    ring.read(
                        left: lPtr.baseAddress!.advanced(by: readTotal),
                        right: rPtr.baseAddress!.advanced(by: readTotal),
                        frameCount: toRead
                    )
                }
            }
            readTotal += r
        }

        XCTAssertEqual(outL, srcL)
        XCTAssertEqual(outR, srcR)
    }

    // MARK: - 3. True Zero-Sample Gapless Album Transition

    func testTrueGaplessZeroSampleGapAndPhaseContinuity() throws {
        let sr = 48_000
        let framesPerTrack = 12_000 // 0.25 s each
        let url1 = tempDir.appendingPathComponent("01-gapless.wav")
        let url2 = tempDir.appendingPathComponent("02-gapless.wav")

        let expected1 = try writePhaseContinuousWAV(
            to: url1,
            sampleRate: sr,
            frameCount: framesPerTrack,
            frequencyHz: 440.0,
            startingSampleIndex: 0
        )
        let expected2 = try writePhaseContinuousWAV(
            to: url2,
            sampleRate: sr,
            frameCount: framesPerTrack,
            frequencyHz: 440.0,
            startingSampleIndex: framesPerTrack
        )

        let track1 = makeTrack(url: url1, title: "Part 1", album: "Continuous Live", albumArtist: "Ensemble", trackNumber: 1, durationSeconds: 0.25)
        let track2 = makeTrack(url: url2, title: "Part 2", album: "Continuous Live", albumArtist: "Ensemble", trackNumber: 2, durationSeconds: 0.25)

        let dec1 = try AudioDecoderFactory.open(track: track1)
        let dec2 = try AudioDecoderFactory.open(track: track2)
        let stream = MobileGaplessDecoderStream(
            track: track1,
            decoder: dec1,
            outputSampleRate: Double(sr),
            crossfadeEnabled: false
        )
        stream.setPreloadedNext(track: track2, decoder: dec2)

        var renderedL = [Float]()
        var renderedR = [Float]()
        var allTransitions: [(globalOffset: Int, transition: MobileGaplessTransition)] = []

        var chunkL = [Float](repeating: 0, count: 2048)
        var chunkR = [Float](repeating: 0, count: 2048)

        while true {
            let res = try chunkL.withUnsafeMutableBufferPointer { lPtr in
                try chunkR.withUnsafeMutableBufferPointer { rPtr in
                    try stream.readStereoFrames(
                        left: lPtr.baseAddress!,
                        right: rPtr.baseAddress!,
                        maxFrames: 2048
                    )
                }
            }
            for tr in res.transitions {
                allTransitions.append((renderedL.count + tr.frameOffsetInBlock, tr))
            }
            if res.frames > 0 {
                renderedL.append(contentsOf: chunkL.prefix(res.frames))
                renderedR.append(contentsOf: chunkR.prefix(res.frames))
            }
            if res.reachedEOF { break }
        }

        // Exact frame count: zero dropped samples, zero inserted silence
        XCTAssertEqual(renderedL.count, framesPerTrack * 2)
        XCTAssertEqual(allTransitions.count, 1)
        XCTAssertEqual(allTransitions[0].globalOffset, framesPerTrack)
        XCTAssertFalse(allTransitions[0].transition.wasCrossfaded)
        XCTAssertEqual(allTransitions[0].transition.nextTrack.id, track2.id)

        // Verify exact sample continuity right across the track 1 -> track 2 boundary
        let expectedCombined = expected1 + expected2
        for idx in (framesPerTrack - 16)..<(framesPerTrack + 16) {
            XCTAssertEqual(renderedL[idx], expectedCombined[idx], accuracy: 1e-4, "Discontinuity at sample \(idx)")
        }
    }

    // MARK: - 4. Smart Crossfade Policy & Equal-Power Overlap

    @MainActor
    func testSmartCrossfadeOffByDefaultAndRespectsAlbumGaplessFlow() throws {
        let db = try LibraryDatabase(inMemory: true)
        let controller = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: makeIsolatedUserDefaults(),
            enableSystemIntegration: false
        )
        XCTAssertFalse(controller.crossfadeEnabled, "Crossfade must be OFF by default")

        let a1 = makeTrack(url: tempDir.appendingPathComponent("a1.wav"), title: "A1", album: "Kind of Blue", albumArtist: "Miles Davis", trackNumber: 1, discNumber: 1)
        let a2 = makeTrack(url: tempDir.appendingPathComponent("a2.wav"), title: "A2", album: "Kind of Blue", albumArtist: "Miles Davis", trackNumber: 2, discNumber: 1)
        let a5 = makeTrack(url: tempDir.appendingPathComponent("a5.wav"), title: "A5", album: "Kind of Blue", albumArtist: "Miles Davis", trackNumber: 5, discNumber: 1)
        let d2t1 = makeTrack(url: tempDir.appendingPathComponent("d2t1.wav"), title: "D2T1", album: "Kind of Blue", albumArtist: "Miles Davis", trackNumber: 1, discNumber: 2)
        let b1 = makeTrack(url: tempDir.appendingPathComponent("b1.wav"), title: "B1", album: "Time Out", albumArtist: "Dave Brubeck", trackNumber: 1, discNumber: 1)

        // Always false when crossfadeEnabled == false
        XCTAssertFalse(MobileAudioEngine.shouldCrossfade(from: a1, to: b1, crossfadeEnabled: false, crossfadeDurationSeconds: 4.0))

        // When enabled: NEVER crossfade consecutive same-album tracks (same disc or Disc N -> Disc N+1 Track 1)
        XCTAssertFalse(MobileAudioEngine.shouldCrossfade(from: a1, to: a2, crossfadeEnabled: true, crossfadeDurationSeconds: 4.0))
        XCTAssertFalse(MobileAudioEngine.shouldCrossfade(from: a5, to: d2t1, crossfadeEnabled: true, crossfadeDurationSeconds: 4.0))

        // When enabled: crossfade different albums or non-consecutive shuffled album tracks
        XCTAssertTrue(MobileAudioEngine.shouldCrossfade(from: a1, to: b1, crossfadeEnabled: true, crossfadeDurationSeconds: 4.0))
        XCTAssertTrue(MobileAudioEngine.shouldCrossfade(from: a5, to: a2, crossfadeEnabled: true, crossfadeDurationSeconds: 4.0))

        // Verify equal-power crossfade overlap actually blends two different-album WAV tracks cleanly
        let sr = 48_000
        let frames = 48_000 // 1.0 s each
        let u1 = tempDir.appendingPathComponent("xfade1.wav")
        let u2 = tempDir.appendingPathComponent("xfade2.wav")
        _ = try writePhaseContinuousWAV(to: u1, sampleRate: sr, frameCount: frames, frequencyHz: 440.0)
        _ = try writePhaseContinuousWAV(to: u2, sampleRate: sr, frameCount: frames, frequencyHz: 660.0)

        let t1 = makeTrack(url: u1, title: "Song A", album: "Album One", albumArtist: "Artist A", trackNumber: 1, durationSeconds: 1.0)
        let t2 = makeTrack(url: u2, title: "Song B", album: "Album Two", albumArtist: "Artist B", trackNumber: 1, durationSeconds: 1.0)

        let stream = MobileGaplessDecoderStream(
            track: t1,
            decoder: try AudioDecoderFactory.open(track: t1),
            outputSampleRate: Double(sr),
            crossfadeEnabled: true,
            crossfadeDurationSeconds: 0.3
        )
        stream.setPreloadedNext(track: t2, decoder: try AudioDecoderFactory.open(track: t2))

        var outL = [Float]()
        var sawCrossfade = false
        var chunkL = [Float](repeating: 0, count: 2048)
        var chunkR = [Float](repeating: 0, count: 2048)
        while true {
            let res = try chunkL.withUnsafeMutableBufferPointer { lPtr in
                try chunkR.withUnsafeMutableBufferPointer { rPtr in
                    try stream.readStereoFrames(left: lPtr.baseAddress!, right: rPtr.baseAddress!, maxFrames: 2048)
                }
            }
            if res.transitions.contains(where: \.wasCrossfaded) {
                sawCrossfade = true
            }
            if res.frames > 0 {
                outL.append(contentsOf: chunkL.prefix(res.frames))
            }
            if res.reachedEOF { break }
        }

        XCTAssertTrue(sawCrossfade, "Expected crossfade between different albums when enabled")
        // Overlap reduces combined output below 2 * frames
        XCTAssertLessThan(outL.count, frames * 2 - 8_000)
        XCTAssertTrue(outL.allSatisfy { abs($0) <= 1.0001 }, "Crossfade output must never clip")
    }

    // MARK: - 5. Real DSP: 10-Band EQ + ReplayGain + Limiter on PCM Render Path

    @MainActor
    func testRealDSPEqualizerAndReplayGainOnPCMPath() {
        let engine = MobileAudioEngine(enableAudioSession: false)
        let sr = 48_000.0
        let frameCount = 8192

        func make1kHzTone(amplitude: Float) -> ([Float], [Float]) {
            var l = [Float](repeating: 0, count: frameCount)
            var r = [Float](repeating: 0, count: frameCount)
            for i in 0..<frameCount {
                let v = amplitude * sin(Float(2.0 * Double.pi * 1000.0 * Double(i) / sr))
                l[i] = v
                r[i] = v
            }
            return (l, r)
        }

        // Baseline unity
        let (baseL, _) = make1kHzTone(amplitude: 0.25)
        let baseRMS = rms(Array(baseL.suffix(4096)))

        // 1. +6 dB on 1 kHz graphic EQ band (band index 5)
        var eqGains = Array(repeating: 0.0, count: 10)
        eqGains[5] = 6.0
        engine.applyEQSettings(EQSettings(isEnabled: true, presetID: "custom", preampDb: 0.0, graphicGainsDb: eqGains))
        engine.replayGainProcessor.configure(computation: .unity, preventClipping: true, sampleRate: sr, immediate: true)

        var (eqL, eqR) = make1kHzTone(amplitude: 0.25)
        eqL.withUnsafeMutableBufferPointer { lPtr in
            eqR.withUnsafeMutableBufferPointer { rPtr in
                engine.processDSPForTesting(left: lPtr.baseAddress!, right: rPtr.baseAddress!, frameCount: frameCount)
            }
        }
        let boostedRMS = rms(Array(eqL.suffix(4096)))
        let gainDb = 20.0 * log10(Double(boostedRMS / baseRMS))
        XCTAssertEqual(gainDb, 6.0, accuracy: 0.8, "1 kHz band +6 dB boost should increase 1 kHz RMS by ~6 dB")

        // 2. ReplayGain -6.0 dB attenuation with flat EQ
        engine.applyEQSettings(.flat)
        let rgTrack = Track(filePath: "/tmp/rg.wav", replayGainTrackDb: -6.0, replayGainTrackPeak: 0.9)
        let comp = ReplayGainProcessor.compute(
            track: rgTrack,
            settings: ReplayGainSettings(mode: .track, preampDb: 0.0, nonReplayGainPreampDb: 0.0, preventClipping: true),
            isSequentialAlbumPlayback: false
        )
        engine.replayGainProcessor.configure(computation: comp, preventClipping: true, sampleRate: sr, immediate: true)

        var (rgL, rgR) = make1kHzTone(amplitude: 0.5)
        let preRGRMS = rms(Array(rgL.suffix(4096)))
        rgL.withUnsafeMutableBufferPointer { lPtr in
            rgR.withUnsafeMutableBufferPointer { rPtr in
                engine.processDSPForTesting(left: lPtr.baseAddress!, right: rPtr.baseAddress!, frameCount: frameCount)
            }
        }
        let postRGRMS = rms(Array(rgL.suffix(4096)))
        let rgChangeDb = 20.0 * log10(Double(postRGRMS / preRGRMS))
        XCTAssertEqual(rgChangeDb, -6.0, accuracy: 0.3)

        // 3. Limiter safety under heavy boost (+12 dB preamp on 0.8 amplitude input)
        engine.applyEQSettings(EQSettings(isEnabled: true, presetID: "loud", preampDb: 12.0))
        engine.replayGainProcessor.configure(computation: .unity, preventClipping: true, sampleRate: sr, immediate: true)
        var (limL, limR) = make1kHzTone(amplitude: 0.8)
        limL.withUnsafeMutableBufferPointer { lPtr in
            limR.withUnsafeMutableBufferPointer { rPtr in
                engine.processDSPForTesting(left: lPtr.baseAddress!, right: rPtr.baseAddress!, frameCount: frameCount)
            }
        }
        let maxPeak = limL.map { abs($0) }.max() ?? 0
        XCTAssertLessThanOrEqual(maxPeak, 1.0, "Brickwall limiter must prevent digital clipping")
    }

    // MARK: - 6. Per-Output Route Detection, Auto-EQ Switching, Unplug & Interruption

    @MainActor
    func testPerOutputRouteEQSwitchingUnplugAndInterruption() async throws {
        // Route classification checks
        XCTAssertEqual(MobileAudioEngine.classifyPort(portType: .bluetoothA2DP, portName: "Yash's AirPods Pro"), .airPods)
        XCTAssertEqual(MobileAudioEngine.classifyPort(portType: .bluetoothA2DP, portName: "Sony WH-1000XM5"), .bluetooth)
        XCTAssertEqual(MobileAudioEngine.classifyPort(portType: .headphones, portName: "Wired Headphones"), .wiredHeadphones)
        XCTAssertEqual(MobileAudioEngine.classifyPort(portType: .carAudio, portName: "CarPlay"), .carPlay)
        XCTAssertEqual(MobileAudioEngine.classifyPort(portType: .builtInSpeaker, portName: "iPhone Speaker"), .speaker)

        let db = try LibraryDatabase(inMemory: true)
        let engine = MobileAudioEngine(enableAudioSession: false)
        let controller = MobilePlaybackController(
            database: db,
            engine: engine,
            userDefaults: makeIsolatedUserDefaults(),
            enableSystemIntegration: false
        )

        let airPodsEQ = EQSettings(
            isEnabled: true,
            presetID: "bass_boost",
            preampDb: -3.0,
            graphicGainsDb: [4.0, 3.0, 1.5, 0, 0, 0, 0, 0, 0, 0]
        )
        controller.updateEQSettings(airPodsEQ, for: .airPods)
        controller.updateEQSettings(.flat, for: .speaker)

        // Switching route to AirPods automatically applies AirPods EQ and updates telemetry
        engine.applyDetectedRoute(kind: .airPods, name: "AirPods Pro")
        XCTAssertEqual(controller.telemetry.outputRouteKind, .airPods)
        XCTAssertEqual(controller.telemetry.outputRouteName, "AirPods Pro")
        XCTAssertTrue(engine.equalizerDSP.isEnabled)
        XCTAssertEqual(engine.equalizerDSP.graphicGainsDb[0], 4.0, accuracy: 0.01)

        // Switching route back to Speaker automatically loads Speaker EQ (flat / disabled)
        engine.applyDetectedRoute(kind: .speaker, name: "iPhone Speaker")
        XCTAssertEqual(controller.telemetry.outputRouteKind, .speaker)
        XCTAssertFalse(engine.equalizerDSP.isEnabled)

        // Start playback on a real WAV track to verify headphone unplug & interruption handling
        let url = tempDir.appendingPathComponent("session.wav")
        _ = try writePhaseContinuousWAV(to: url, frameCount: 48_000)
        let track = makeTrack(url: url, title: "Session Track", durationSeconds: 1.0)
        await controller.play(tracks: [track], startingAt: 0)
        XCTAssertTrue(controller.isPlaying)

        // Interruption began -> pauses
        engine.handleInterruptionNotification(
            typeRaw: AVAudioSession.InterruptionType.began.rawValue,
            optionsRaw: nil
        )
        XCTAssertFalse(controller.isPlaying)

        // Interruption ended with .shouldResume -> resumes cleanly
        engine.handleInterruptionNotification(
            typeRaw: AVAudioSession.InterruptionType.ended.rawValue,
            optionsRaw: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        )
        XCTAssertTrue(controller.isPlaying)

        // Headphone unplug (.oldDeviceUnavailable) -> pauses cleanly
        engine.handleRouteChangeNotification(
            reasonRaw: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        )
        XCTAssertFalse(controller.isPlaying)
    }

    // MARK: - 7. Obedient Queue & Musicolet-Style Saved Queues

    @MainActor
    func testRepeatedQueueEntriesKeepThePlayingOccurrenceDuringMovesShuffleAndRestore() async throws {
        let db = try LibraryDatabase(inMemory: true)
        let url = tempDir.appendingPathComponent("reprise.wav")
        _ = try writePhaseContinuousWAV(to: url, frameCount: 96_000)
        let song = makeTrack(url: url, title: "Reprise", trackNumber: 1, durationSeconds: 2)
        let otherURL = tempDir.appendingPathComponent("encore.wav")
        _ = try writePhaseContinuousWAV(to: otherURL, frameCount: 96_000)
        let other = makeTrack(url: otherURL, title: "Encore", trackNumber: 2, durationSeconds: 2)
        try await db.upsertTracks([song, other])
        let player = MobilePlaybackController(
            database: db, engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: makeIsolatedUserDefaults(), enableSystemIntegration: false
        )
        defer { player.stopPlayback() }
        await player.play(tracks: [song, other, song, other, song], startingAt: 2)
        player.pausePlayback()
        player.toggleShuffle()
        XCTAssertEqual(player.currentQueueIndex, 2)
        player.enqueueNext([other])
        player.enqueueLast([song])
        player.removeQueueItem(at: [1])
        player.toggleShuffle()
        XCTAssertEqual(player.queue.map(\.id), [song, song, other, other, song, song].map(\.id))
        XCTAssertEqual(player.currentQueueIndex, 1)
        player.moveQueueItem(from: [1, 3], to: 6)
        XCTAssertEqual(player.currentQueueIndex, 4)
        player.moveQueueItem(from: [0], to: 6)
        XCTAssertEqual(player.currentQueueIndex, 3)
        await player.setRatingForCurrentTrack(80)
        XCTAssertTrue(player.queue.filter { $0.id == song.id }.allSatisfy { $0.rating == 80 })
        let savedOrder = player.queue.map(\.id)
        await player.saveCurrentQueue(named: "Reprises")
        let saved = try XCTUnwrap(player.savedQueues.first)
        await player.play(tracks: [song, other], startingAt: 0)
        player.toggleShuffle()
        await player.switchToSavedQueue(saved.id)
        XCTAssertEqual(player.queue.map(\.id), savedOrder)
        XCTAssertEqual(player.currentQueueIndex, 3)
        XCTAssertFalse(player.isShuffleEnabled)
        player.toggleShuffle()
        player.clearQueue()
        XCTAssertFalse(player.isShuffleEnabled)
        XCTAssertTrue(player.queue.isEmpty)
    }

    @MainActor
    func testQueueRestoreSkipsMissingSongsAndPreservesTheLastWorkingQueueOnFailure() async throws {
        let db = try LibraryDatabase.inMemory()
        let file = tempDir.appendingPathComponent("still-here.wav")
        _ = try writePhaseContinuousWAV(to: file, frameCount: 96_000)
        let song = makeTrack(url: file, title: "Still Here", trackNumber: 1, durationSeconds: 2)
        try await db.upsertTracks([song])
        let saved = SavedQueue(name: "Incomplete", trackIDs: [UUID(), song.id, UUID(), song.id],
                               currentIndex: 3, currentPositionSeconds: 0.35)
        let unavailable = SavedQueue(name: "Unavailable", trackIDs: [UUID()])
        try await db.upsertSavedQueue(saved)
        try await db.upsertSavedQueue(unavailable)
        let player = MobilePlaybackController(
            database: db, engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: makeIsolatedUserDefaults(), enableSystemIntegration: false
        )
        defer { player.stopPlayback() }
        await player.switchToSavedQueue(saved.id)
        player.pausePlayback()
        XCTAssertEqual(player.queue.map(\.id), [song.id, song.id])
        XCTAssertEqual(player.currentQueueIndex, 1)
        XCTAssertGreaterThanOrEqual(player.currentTime, 0.30)
        await player.switchToSavedQueue(unavailable.id)
        XCTAssertEqual(player.activeSavedQueueID, saved.id)
        XCTAssertNotNil(player.queueError)
        XCTAssertEqual(player.queue.map(\.id), [song.id, song.id])
        player.clearQueueError()
        player.removeQueueItem(at: [0, 1])
        XCTAssertNil(player.activeSavedQueueID)
        XCTAssertNil(player.currentTrack)
        XCTAssertNil(player.currentArtworkImage)
        XCTAssertNil(player.queueError)
    }

    /// Taking out the last song while it plays ends the queue there; it does not jump back and play the song before.
    @MainActor
    func testRemovingTheLastPlayingSongEndsTheQueue() async throws {
        let db = try LibraryDatabase(inMemory: true)
        var songs: [Track] = []
        for index in 1...3 {
            let url = tempDir.appendingPathComponent("end\(index).wav")
            _ = try writePhaseContinuousWAV(to: url, frameCount: 96_000)
            songs.append(makeTrack(url: url, title: "End \(index)", trackNumber: index, durationSeconds: 2))
        }
        try await db.upsertTracks(songs)
        let player = MobilePlaybackController(
            database: db, engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: makeIsolatedUserDefaults(), enableSystemIntegration: false
        )
        defer { player.stopPlayback() }

        await player.play(tracks: songs, startingAt: 2)
        XCTAssertTrue(player.isPlaying)
        player.removeQueueItem(at: [2])
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.currentQueueIndex, 1)

        await player.play(tracks: songs, startingAt: 2)
        player.repeatMode = .all
        player.removeQueueItem(at: [2])
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.currentQueueIndex, 0)

        await player.play(tracks: songs, startingAt: 1)
        player.removeQueueItem(at: [1])
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.currentTrack?.id, songs[2].id)
    }

    @MainActor
    func testObedientQueueAndPersistedSavedQueuesRestoreIndexAndPosition() async throws {
        let db = try LibraryDatabase(inMemory: true)
        let u1 = tempDir.appendingPathComponent("q1.wav")
        let u2 = tempDir.appendingPathComponent("q2.wav")
        let u3 = tempDir.appendingPathComponent("q3.wav")
        let u4 = tempDir.appendingPathComponent("q4.wav")
        for u in [u1, u2, u3, u4] {
            _ = try writePhaseContinuousWAV(to: u, frameCount: 96_000) // 2.0 s
        }

        let t1 = makeTrack(url: u1, title: "One", trackNumber: 1, durationSeconds: 2.0)
        let t2 = makeTrack(url: u2, title: "Two", trackNumber: 2, durationSeconds: 2.0)
        let t3 = makeTrack(url: u3, title: "Three", trackNumber: 3, durationSeconds: 2.0)
        let t4 = makeTrack(url: u4, title: "Four", trackNumber: 4, durationSeconds: 2.0)
        try await db.upsertTracks([t1, t2, t3, t4])

        let controller = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: makeIsolatedUserDefaults(),
            enableSystemIntegration: false
        )

        // Play [t1, t2] — exact order, zero auto-insertions
        await controller.play(tracks: [t1, t2], startingAt: 0)
        XCTAssertEqual(controller.queue.map(\.id), [t1.id, t2.id])
        XCTAssertEqual(controller.currentQueueIndex, 0)

        // Play Next inserts directly after currentQueueIndex
        controller.enqueueNext([t3])
        XCTAssertEqual(controller.queue.map(\.id), [t1.id, t3.id, t2.id])

        // Play Last appends to end
        controller.enqueueLast([t4])
        XCTAssertEqual(controller.queue.map(\.id), [t1.id, t3.id, t2.id, t4.id])

        // Move item 0 (currently playing t1) to index 3 -> currentQueueIndex follows t1 to index 2!
        controller.moveQueueItem(from: IndexSet(integer: 0), to: 3)
        XCTAssertEqual(controller.queue.map(\.id), [t3.id, t2.id, t1.id, t4.id])
        XCTAssertEqual(controller.currentQueueIndex, 2)
        XCTAssertEqual(controller.queue[controller.currentQueueIndex].id, t1.id)

        // Remove non-playing item before current -> adjusts currentQueueIndex accurately
        controller.removeQueueItem(at: IndexSet(integer: 0))
        XCTAssertEqual(controller.queue.map(\.id), [t2.id, t1.id, t4.id])
        XCTAssertEqual(controller.currentQueueIndex, 1)

        // Seek to 0.75s and save this queue as "Late Night"
        controller.seek(to: 0.75)
        await controller.saveCurrentQueue(named: "Late Night")
        XCTAssertEqual(controller.savedQueues.count, 1)
        let savedID = try XCTUnwrap(controller.savedQueues.first?.id)
        XCTAssertEqual(controller.activeSavedQueueID, savedID)

        // Rename saved queue
        await controller.renameSavedQueue(savedID, to: "Late Night Jazz")
        XCTAssertEqual(controller.savedQueues.first?.name, "Late Night Jazz")

        // Start a completely different queue
        await controller.play(tracks: [t4], startingAt: 0)
        XCTAssertEqual(controller.queue.map(\.id), [t4.id])
        XCTAssertEqual(controller.currentQueueIndex, 0)

        // Switch back to "Late Night Jazz" -> restores exact tracks, exact index 1, and exact position ~0.75s!
        await controller.switchToSavedQueue(savedID)
        XCTAssertEqual(controller.queue.map(\.id), [t2.id, t1.id, t4.id])
        XCTAssertEqual(controller.currentQueueIndex, 1)
        XCTAssertEqual(controller.currentTrack?.id, t1.id)
        XCTAssertEqual(controller.currentTime, 0.75, accuracy: 0.05)

        // Delete saved queue
        await controller.deleteSavedQueue(savedID)
        XCTAssertTrue(controller.savedQueues.isEmpty)
        XCTAssertNil(controller.activeSavedQueueID)
    }

    // MARK: - 8. On-Device Play Threshold (30s or 50%) & Change Log Delta

    @MainActor
    func testPlayThresholdRecordsPlayHistoryPlayCountAndChangeLog() async throws {
        let db = try LibraryDatabase(inMemory: true)
        let u = tempDir.appendingPathComponent("threshold.wav")
        _ = try writePhaseContinuousWAV(to: u, frameCount: 48_000) // 1s audio
        // Declare 10s track duration -> 50% threshold = 5.0 seconds
        let track = makeTrack(url: u, title: "Short Song", durationSeconds: 10.0)
        try await db.upsertTrack(track)

        let controller = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: makeIsolatedUserDefaults(),
            enableSystemIntegration: false
        )
        await controller.play(tracks: [track], startingAt: 0)

        // Below 50% threshold -> must NOT record play yet
        await controller.recordListeningElapsedForTesting(seconds: 0.4)
        let beforeTrack = try await db.fetchTrack(id: track.id)
        XCTAssertEqual(beforeTrack?.playCount, 0)

        // Cross threshold -> records play count + play_history + change_log .playDelta!
        await controller.recordListeningElapsedForTesting(seconds: 35.0)
        let afterTrack = try await db.fetchTrack(id: track.id)
        XCTAssertEqual(afterTrack?.playCount, 1)

        let history = try await db.fetchPlayHistory(from: nil, to: nil, limit: 10)
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history.first?.trackID, track.id)

        let changeLog = try await db.fetchChangeLog(afterSeq: 0, limit: 100)
        XCTAssertTrue(changeLog.contains(where: { $0.entityID == track.id.uuidString && $0.op == .playDelta }))
    }

    // MARK: - 9. Background On-Device Loudness Scanner (Zero Audio File Modification)

    func testBackgroundLoudnessScannerPersistsReplayGainWithoutTouchingFile() async throws {
        let db = try LibraryDatabase(inMemory: true)
        let wavURL = tempDir.appendingPathComponent("loudness.wav")
        _ = try writePhaseContinuousWAV(to: wavURL, sampleRate: 48_000, frameCount: 48_000, frequencyHz: 1000.0, amplitude: 0.5)
        let bytesBefore = try Data(contentsOf: wavURL)

        let track = makeTrack(url: wavURL, title: "Loudness Track", durationSeconds: 1.0)
        XCTAssertNil(track.replayGainTrackDb)
        try await db.upsertTrack(track)

        let scanner = MobileLoudnessBackgroundScanner(database: db)
        let scannedCount = await scanner.scanMissingTracks()
        XCTAssertEqual(scannedCount, 1)

        let updated = try await db.fetchTrack(id: track.id)
        XCTAssertNotNil(updated?.replayGainTrackDb)
        XCTAssertNotNil(updated?.replayGainTrackPeak)
        XCTAssertGreaterThan(updated?.replayGainTrackPeak ?? 0, 0.4)

        // Audio file on disk must be byte-for-byte untouched
        let bytesAfter = try Data(contentsOf: wavURL)
        XCTAssertEqual(bytesBefore, bytesAfter)
    }

    // MARK: - 10. Local Synced Lyrics & Sleep Timer

    @MainActor
    func testLocalSyncedLyricsAndSleepTimerStates() throws {
        let wavURL = tempDir.appendingPathComponent("song.wav")
        _ = try writePhaseContinuousWAV(to: wavURL, frameCount: 24_000)
        let lrcURL = tempDir.appendingPathComponent("song.lrc")
        let lrcContent = """
        [ti:Test Song]
        [00:00.50]First line
        [00:05.00]Second line
        [00:12.25]Third line
        """
        try lrcContent.write(to: lrcURL, atomically: true, encoding: .utf8)

        let loaded = LyricsManager.loadLyrics(for: wavURL)
        let (lines, _) = LyricsManager.parseLRC(loaded.syncedLRC ?? "")
        XCTAssertEqual(lines.count, 3)
        XCTAssertNil(LyricsView.activeLineIndex(in: lines, at: 0.1))
        XCTAssertEqual(LyricsView.activeLineIndex(in: lines, at: 0.6), 0)
        XCTAssertEqual(LyricsView.activeLineIndex(in: lines, at: 6.0), 1)
        XCTAssertEqual(LyricsView.activeLineIndex(in: lines, at: 15.0), 2)

        // Sleep timer states
        let db = try LibraryDatabase(inMemory: true)
        let controller = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: makeIsolatedUserDefaults(),
            enableSystemIntegration: false
        )
        controller.setSleepTimer(minutes: 15)
        XCTAssertFalse(controller.sleepTimerEndOfSong)
        XCTAssertNotNil(controller.sleepTimerRemainingSeconds)
        XCTAssertEqual(controller.sleepTimerRemainingSeconds ?? 0, 900.0, accuracy: 5.0)

        controller.setSleepTimerEndOfSong()
        XCTAssertTrue(controller.sleepTimerEndOfSong)
        XCTAssertNil(controller.sleepTimerRemainingSeconds)

        controller.cancelSleepTimer()
        XCTAssertFalse(controller.sleepTimerEndOfSong)
        XCTAssertNil(controller.sleepTimerRemainingSeconds)
    }

    @MainActor
    func testSleepTimerAndSystemButtonsWorkForTheRadio() async throws {
        let defaults = makeIsolatedUserDefaults()
        let controller = MobilePlaybackController(
            database: try LibraryDatabase(inMemory: true),
            engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: defaults,
            enableSystemIntegration: false
        )
        let radio = MobileRadioStore(userDefaults: defaults)
        radio.attach(playback: controller)
        XCTAssertFalse(radio.answer(.toggle), "Without a station the press is meant for a song")

        radio.player.play(station: InternetRadioStation(name: "Night Radio", streamURL: "https://radio.invalid/live.mp3"))
        controller.setSleepTimer(minutes: 15)
        XCTAssertNotNil(controller.sleepTimerEndDate, "The countdown runs while a station is on")

        XCTAssertTrue(radio.answer(.pause))
        controller.liveRadioDidChange()
        XCTAssertNil(controller.sleepTimerEndDate, "and waits while it is paused")
        XCTAssertTrue(controller.isSleepTimerTimedActive)

        XCTAssertTrue(radio.answer(.toggle))
        controller.liveRadioDidChange()
        XCTAssertNotNil(controller.sleepTimerEndDate)
        radio.stop()
        controller.cancelSleepTimer()
    }

    // MARK: - 11. Container UUID Relocation Healing & Plain-Language Missing File Error

    @MainActor
    func testRelocatedAppContainerPathsHealAndPlayCleanly() async throws {
        let db = try LibraryDatabase(inMemory: true)

        // Simulate a newly relocated iOS sandbox container Music root with a real audio file inside.
        let newContainerRoot = tempDir.appendingPathComponent("Containers/Data/Application/NEW-UUID/Library/Application Support/SonoKeepMobile/Music", isDirectory: true)
        let sampleAlbumDir = newContainerRoot.appendingPathComponent("Sample Music/Quiet Harbor", isDirectory: true)
        try FileManager.default.createDirectory(at: sampleAlbumDir, withIntermediateDirectories: true)

        let relocatedFileURL = sampleAlbumDir.appendingPathComponent("01 Morning Light.wav")
        _ = try writePhaseContinuousWAV(to: relocatedFileURL, sampleRate: 48_000, frameCount: 48_000, frequencyHz: 440.0)

        let oldContainerRoot = tempDir.appendingPathComponent("Containers/Data/Application/OLD-UUID/Library/Application Support/SonoKeepMobile/Music", isDirectory: true)
        let staleAbsolutePath = oldContainerRoot
            .appendingPathComponent("Sample Music/Quiet Harbor/01 Morning Light.wav")
            .path

        let sourceID = UUID()
        let staleSource = LibrarySource(
            id: sourceID,
            name: "On This Device",
            rootPath: oldContainerRoot.path
        )
        try await db.upsertSource(staleSource)

        var staleTrack = makeTrack(
            url: URL(fileURLWithPath: staleAbsolutePath),
            title: "Morning Light",
            album: "Quiet Harbor",
            albumArtist: "SonoKeep Studio Ensemble",
            trackNumber: 1,
            durationSeconds: 1.0
        )
        staleTrack.sourceID = sourceID
        staleTrack.relativePath = "Sample Music/Quiet Harbor/01 Morning Light.wav"
        try await db.upsertTrack(staleTrack)

        // 1. Play-time resolution heals a stale track even before a DB reload runs.
        let controller = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: newContainerRoot,
            userDefaults: makeIsolatedUserDefaults(),
            enableSystemIntegration: false
        )
        await controller.play(tracks: [staleTrack], startingAt: 0)
        XCTAssertNil(controller.lastPlaybackError, "Relocated track must play without error")
        XCTAssertTrue(controller.isPlaying)
        XCTAssertEqual(controller.currentTrack?.filePath, relocatedFileURL.path)
        controller.stopPlayback()
        let healedInLibrary = try await eventually {
            try await db.fetchTrack(id: staleTrack.id)?.filePath == relocatedFileURL.path
        }
        XCTAssertTrue(healedInLibrary, "Playing a relocated track must also save its new path")

        // 2. Launch-time container repair rewrites both the managed source root and track paths in SQLite.
        try await db.upsertTrack(staleTrack)
        let repaired = await MobileTrackPathResolver.repairRelocatedContainerPaths(
            in: db,
            musicDirectoryURL: newContainerRoot
        )
        XCTAssertGreaterThanOrEqual(repaired, 1)
        let updatedSource = try await db.fetchSource(id: sourceID)
        XCTAssertEqual(updatedSource?.rootPath, newContainerRoot.path)
        let updatedTrack = try await db.fetchTrack(id: staleTrack.id)
        XCTAssertEqual(updatedTrack?.filePath, relocatedFileURL.path)

        // 3. Genuinely missing files surface plain-language copy without leaking sandbox paths.
        var missingTrack = makeTrack(
            url: URL(fileURLWithPath: "/Users/example/Library/Developer/CoreSimulator/Devices/1234/missing.flac"),
            title: "Gone Song",
            durationSeconds: 10.0
        )
        missingTrack.relativePath = "Missing/Gone Song.flac"
        await controller.play(tracks: [missingTrack], startingAt: 0)
        XCTAssertEqual(controller.lastPlaybackError, "This song's file can't be found.")
        XCTAssertFalse(controller.lastPlaybackError?.contains("/Users/") ?? false)
        XCTAssertFalse(controller.lastPlaybackError?.contains("CoreSimulator") ?? false)
        XCTAssertFalse(controller.isPlaying)
    }

    @MainActor
    func testWaveM1IntentRouterToggleExecutesExactlyOnceWithoutDoubleToggle() async throws {
        let db = try LibraryDatabase(inMemory: true)
        let wavURL = tempDir.appendingPathComponent("c1-tone.wav")
        // Long enough not to end by itself on a slow machine.
        try writePhaseContinuousWAV(to: wavURL, sampleRate: 44_100, frameCount: 44_100 * 60)
        let track = makeTrack(url: wavURL, title: "Single Toggle", durationSeconds: 60.0)
        try await db.upsertTrack(track)

        let controller = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: tempDir,
            userDefaults: makeIsolatedUserDefaults(),
            enableSystemIntegration: false
        )
        let router = MobileIntentRouter(database: db, registerSystemObservers: false)
        router.attach(playbackController: controller, database: db)

        await controller.play(tracks: [track], startingAt: 0)
        XCTAssertTrue(controller.isPlaying)

        // Calling router.togglePlayPause() must pause ONCE (not pause then resume via duplicate notification).
        await router.togglePlayPause()
        let paused = await eventually {
            !controller.isPlaying
        }
        XCTAssertTrue(paused, "Router toggle should pause playback")
        // Drain pending main-queue and MainActor notification observer turns to ensure no echo flips state back.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        await Task.yield()
        XCTAssertFalse(controller.isPlaying, "Router toggle must not double-execute via notification echo")

        await router.togglePlayPause()
        let resumed = await eventually {
            controller.isPlaying
        }
        XCTAssertTrue(resumed, "Router toggle should resume playback")
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        await Task.yield()
        XCTAssertTrue(controller.isPlaying)
        controller.stopPlayback()
    }

    // MARK: - Wave M2 Tests (USB DAC, Per-Device EQ, Curve Math, Audio Lab, Loop, Bookmarks, Sleep Modes, Signal Path)

    func testWaveM2USBDACAndAirPlayRouteClassificationAndSignalPathVerdicts() {
        XCTAssertEqual(MobileAudioEngine.classifyPort(portType: .usbAudio, portName: "Chord Mojo 2"), .usbDAC)
        XCTAssertEqual(MobileAudioEngine.classifyPort(portType: .airPlay, portName: "Living Room HomePod"), .airPlay)
        XCTAssertEqual(MobileAudioEngine.classifyPort(portType: .bluetoothA2DP, portName: "AirPods Pro"), .airPods)

        // Honest Signal Path Verdicts
        let directUSB = MobilePlaybackTelemetry(
            codecName: "FLAC",
            bitDepth: 24,
            sampleRateHz: 96_000,
            outputRouteName: "Chord Mojo 2",
            outputRouteKind: .usbDAC,
            outputSampleRateHz: 96_000,
            audioSessionSampleRateHz: 96_000,
            isLosslessSource: true,
            activeDSPStages: []
        )
        XCTAssertEqual(directUSB.signalPathVerdict, .losslessDirect)
        XCTAssertEqual(directUSB.signalPathStages.count, 6)

        var processedUSB = directUSB
        processedUSB.activeDSPStages = ["Equalizer"]
        XCTAssertEqual(processedUSB.signalPathVerdict, .losslessProcessed)

        var resampledUSB = directUSB
        resampledUSB.audioSessionSampleRateHz = 48_000
        XCTAssertEqual(resampledUSB.signalPathVerdict, .resampled)

        var dsdUSB = directUSB
        dsdUSB.isDSDSource = true
        dsdUSB.dsdRateLabel = "DSD64"
        dsdUSB.sampleRateHz = 2_822_400
        dsdUSB.outputSampleRateHz = 88_200
        dsdUSB.audioSessionSampleRateHz = 88_200
        XCTAssertEqual(dsdUSB.signalPathVerdict, .dsdToPCM)

        var bluetoothWireless = directUSB
        bluetoothWireless.outputRouteKind = .airPods
        bluetoothWireless.outputRouteName = "AirPods Pro 2"
        XCTAssertEqual(bluetoothWireless.signalPathVerdict, .lossyWireless)
    }

    func testWaveM2EqualizerFrequencyResponseCurveAndClippingAdvisor() {
        let freqs = EqualizerDSP.logarithmicPlotFrequencies(count: 64)
        XCTAssertEqual(freqs.count, 64)
        XCTAssertEqual(freqs.first ?? 0, 20.0, accuracy: 0.1)
        XCTAssertEqual(freqs.last ?? 0, 20_000.0, accuracy: 1.0)

        var eq = EQSettings(isEnabled: true, presetID: "custom", preampDb: 0.0)
        eq.graphicGainsDb[5] = 6.0 // +6 dB @ 1 kHz
        let curve = EqualizerDSP.frequencyResponseCurve(settings: eq, frequenciesHz: [1_000.0], sampleRate: 48_000.0)
        XCTAssertEqual(curve.count, 1)
        XCTAssertEqual(curve[0], 6.0, accuracy: 0.35)

        let (peakBoost, recommendedPreamp) = EqualizerDSP.peakBoostAndRecommendedPreamp(for: eq, sampleRate: 48_000.0)
        XCTAssertGreaterThan(peakBoost, 5.5)
        XCTAssertLessThanOrEqual(recommendedPreamp, -6.0)
    }

    @MainActor
    func testWaveM2PerDeviceEQCompareUndoStereoMatrixBookmarksABLoopAndSleepModes() async throws {
        let db = try LibraryDatabase(inMemory: true)
        let source = LibrarySource(name: "WaveM2", rootPath: tempDir.path)
        try await db.upsertSource(source)

        let wav1 = tempDir.appendingPathComponent("m2_album1_t1.wav")
        let wav2 = tempDir.appendingPathComponent("m2_album2_t1.wav")
        try writePhaseContinuousWAV(to: wav1, sampleRate: 48_000, frameCount: 48_000 * 3)
        try writePhaseContinuousWAV(to: wav2, sampleRate: 48_000, frameCount: 48_000 * 3)

        var t1 = makeTrack(url: wav1, title: "Track One", album: "Album A", albumArtist: "Artist A", trackNumber: 1, durationSeconds: 3.0)
        t1.sourceID = source.id
        var t2 = makeTrack(url: wav2, title: "Track Two", album: "Album B", albumArtist: "Artist B", trackNumber: 1, durationSeconds: 3.0)
        t2.sourceID = source.id
        try await db.upsertTrack(t1)
        try await db.upsertTrack(t2)

        let engine = MobileAudioEngine(enableAudioSession: false)
        let controller = MobilePlaybackController(
            database: db,
            engine: engine,
            musicDirectoryURL: tempDir,
            userDefaults: makeIsolatedUserDefaults(),
            enableSystemIntegration: false
        )

        // 1. Per-device EQ override, Compare A/B bypass, and Undo
        controller.handleRouteChange(kind: .usbDAC, name: "Qudelix-5K")
        XCTAssertFalse(controller.hasDeviceEQOverride(for: "Qudelix-5K"))
        controller.setUseDeviceEQOverride(true, forDeviceName: "Qudelix-5K", fallbackRoute: .usbDAC)
        XCTAssertTrue(controller.hasDeviceEQOverride(for: "Qudelix-5K"))

        var customEQ = EQSettings(isEnabled: true, presetID: "custom", preampDb: -3.0)
        customEQ.graphicGainsDb[0] = 4.5
        controller.updateEQSettings(customEQ, for: .usbDAC, deviceName: "Qudelix-5K")
        XCTAssertEqual(controller.activeEQSettings.graphicGainsDb[0], 4.5, accuracy: 0.01)
        XCTAssertTrue(engine.equalizerDSP.isEffectivelyActive)

        // Compare A/B plays without the curve, as loud as with it (about the -3 dB of the preamp), and keeps the settings
        controller.isEQBypassedForCompare = true
        XCTAssertEqual(engine.equalizerDSP.graphicGainsDb, Array(repeating: 0, count: 10))
        XCTAssertEqual(engine.equalizerDSP.preampDb, -3, accuracy: 0.5)
        XCTAssertEqual(controller.activeEQSettings.graphicGainsDb[0], 4.5, accuracy: 0.01)
        controller.isEQBypassedForCompare = false
        XCTAssertTrue(engine.equalizerDSP.isEffectivelyActive)

        // Reset + Undo restores previous curve cleanly
        controller.resetEQSettings(for: .usbDAC, deviceName: "Qudelix-5K")
        XCTAssertFalse(controller.activeEQSettings.isEnabled)
        XCTAssertTrue(controller.canUndoEQChange)
        controller.undoLastEQChange()
        XCTAssertTrue(controller.activeEQSettings.isEnabled)
        XCTAssertEqual(controller.activeEQSettings.graphicGainsDb[0], 4.5, accuracy: 0.01)

        // 2. Stereo Matrix DSP active in engine & telemetry
        controller.stereoMatrixSettings = StereoMatrixSettings(isEnabled: true, balance: 0.5, monoDownmix: true, stereoWidth: 1.0, headroomDb: -3.0)
        XCTAssertTrue(engine.stereoMatrixDSP.isAudioThreadActive)
        XCTAssertTrue(controller.telemetry.activeDSPStages.contains(where: { $0.contains("Stereo Matrix") }))

        // 3. Playback speed, A-B loop, Track Bookmarks, Lyrics offset, LRC sidecar save
        await controller.play(tracks: [t1, t2], startingAt: 0)
        controller.playbackRate = 1.25
        XCTAssertEqual(engine.playbackRate, 1.25, accuracy: 0.001)

        controller.setABLoopStart(at: 0.5)
        controller.setABLoopEnd(at: 1.5)
        XCTAssertTrue(controller.isABLoopActive)
        controller.clearABLoop()
        XCTAssertFalse(controller.isABLoopActive)

        let bm = await controller.addBookmark(name: "Solo Entry", at: 1.2)
        XCTAssertNotNil(bm)
        XCTAssertEqual(controller.currentTrackBookmarks.count, 1)
        XCTAssertEqual(controller.currentTrackBookmarks.first?.name, "Solo Entry")
        if let bm {
            await controller.deleteBookmark(bm)
        }
        XCTAssertEqual(controller.currentTrackBookmarks.count, 0)

        controller.nudgeLyricsOffset(by: 0.25)
        XCTAssertEqual(controller.lyricsOffsetSeconds, 0.25, accuracy: 0.001)
        try await controller.saveSyncedLRC("[00:00.50]First line\n[00:01.50]Second line\n", for: t1)
        XCTAssertEqual(controller.parsedSyncedLyrics.count, 2)

        // 4. End of Album & End of Queue sleep timers
        controller.setSleepTimerEndOfAlbum()
        XCTAssertEqual(controller.sleepTimerMode, .endOfAlbum)
        controller.setSleepTimerEndOfQueue()
        XCTAssertEqual(controller.sleepTimerMode, .endOfQueue)
        controller.cancelSleepTimer()
        XCTAssertEqual(controller.sleepTimerMode, .off)

        controller.stopPlayback()
    }

    @MainActor
    func testWaveM3MultiQueuePreservesPauseShuffleRepeatMovePreviewAndUndo() async throws {
        let db = try LibraryDatabase(inMemory: true)
        let source = LibrarySource(name: "WaveM3Queue", rootPath: tempDir.path)
        try await db.upsertSource(source)

        var tracks: [Track] = []
        for idx in 1...4 {
            let wav = tempDir.appendingPathComponent("mq_\(idx).wav")
            _ = try writePhaseContinuousWAV(to: wav, sampleRate: 48_000, frameCount: 48_000 * 2)
            var t = makeTrack(url: wav, title: "Queue Song \(idx)", trackNumber: idx, durationSeconds: 2.0)
            t.sourceID = source.id
            tracks.append(t)
        }
        try await db.upsertTracks(tracks)

        let controller = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: tempDir,
            userDefaults: makeIsolatedUserDefaults(),
            enableSystemIntegration: false
        )
        defer { controller.stopPlayback() }

        // Save Queue A with shuffle ON and repeat ALL
        await controller.play(tracks: tracks, startingAt: 0)
        controller.toggleShuffle()
        controller.cycleRepeatMode() // .all
        XCTAssertTrue(controller.isShuffleEnabled)
        XCTAssertEqual(controller.repeatMode, .all)
        await controller.saveCurrentQueue(named: "Evening Mix")
        let queueA = try XCTUnwrap(controller.savedQueues.first(where: { $0.name == "Evening Mix" }))

        // Save Queue B with shuffle OFF and repeat OFF
        await controller.play(tracks: [tracks[0], tracks[1]], startingAt: 0)
        controller.repeatMode = .off
        await controller.saveCurrentQueue(named: "Short Focus")
        let queueB = try XCTUnwrap(controller.savedQueues.first(where: { $0.name == "Short Focus" }))

        // Pause while on Queue B, then switch to Queue A — must stay PAUSED (H11) AND restore shuffle/repeat!
        controller.pausePlayback()
        XCTAssertEqual(controller.playbackStatus, .paused)
        await controller.switchToSavedQueue(queueA.id, preservePauseState: true)
        XCTAssertEqual(controller.activeSavedQueueID, queueA.id)
        XCTAssertEqual(controller.playbackStatus, .paused, "Switching saved queues while paused must not burst audio")
        XCTAssertTrue(controller.isShuffleEnabled, "Saved queue shuffle state must be restored")
        XCTAssertEqual(controller.repeatMode, .all, "Saved queue repeat mode must be restored")

        // Preview Queue B without switching away from Queue A
        let preview = await controller.previewTracks(forSavedQueue: queueB.id)
        XCTAssertEqual(preview.count, 2)
        XCTAssertEqual(controller.activeSavedQueueID, queueA.id)

        // Move a track from Queue A to Queue B, then Undo restores Queue A's track count!
        let countBeforeMove = controller.queue.count
        await controller.moveQueueTrack(at: 1, toSavedQueue: queueB.id)
        XCTAssertEqual(controller.queue.count, countBeforeMove - 1)
        XCTAssertTrue(controller.canUndoQueueMutation)
        let previewAfterMove = await controller.previewTracks(forSavedQueue: queueB.id)
        XCTAssertEqual(previewAfterMove.count, 3)

        controller.undoLastQueueMutation()
        XCTAssertEqual(controller.queue.count, countBeforeMove)
        await controller.waitForPendingQueueWrites()
        let restoredDestination = try await db.fetchSavedQueue(id: queueB.id)
        XCTAssertEqual(restoredDestination?.trackIDs, queueB.trackIDs)
    }

    // MARK: - Seeking and position around a song change

    private func zeroCrossings(_ samples: [Float]) -> Int {
        zip(samples, samples.dropFirst()).filter { ($0 < 0) != ($1 < 0) }.count
    }

    @MainActor
    func testSeekNearTheEndStaysInTheSongThatIsHeard() async throws {
        let sr = 48_000, frames = 48_000
        let u1 = tempDir.appendingPathComponent("seekA.wav")
        let u2 = tempDir.appendingPathComponent("seekB.wav")
        _ = try writePhaseContinuousWAV(to: u1, sampleRate: sr, frameCount: frames, frequencyHz: 440.0)
        _ = try writePhaseContinuousWAV(to: u2, sampleRate: sr, frameCount: frames, frequencyHz: 660.0)
        let a = makeTrack(url: u1, title: "A", album: "One", albumArtist: "X", trackNumber: 1, durationSeconds: 1.0)
        let b = makeTrack(url: u2, title: "B", album: "One", albumArtist: "X", trackNumber: 2, durationSeconds: 1.0)
        let engine = MobileAudioEngine(enableAudioSession: false)
        try await engine.play(track: a, startAtSeconds: 0, startPaused: true)
        let context = try XCTUnwrap(engine.renderContext)
        let isADecoded = await eventually { context.ringBuffer.availableToRead == frames }
        XCTAssertTrue(isADecoded)
        XCTAssertFalse(context.decoderFinishedFlag.load(ordering: .acquiring), "All of song A is still to be heard")
        // One second of song A is less than the decoder reads ahead. Song B is named only now and still follows without a gap.
        engine.preloadNextTrack(b)
        let isInSongB = await eventually { engine.decoderStream?.currentTrack.id == b.id && context.ringBuffer.availableToRead > frames }
        XCTAssertTrue(isInSongB)
        let generation = context.activeGeneration.load(ordering: .acquiring)
        engine.seek(to: 0.25)
        await eventually {
            guard let context = engine.renderContext else { return false }
            return context.activeGeneration.load(ordering: .acquiring) != generation && context.ringBuffer.availableToRead >= 4096
        }
        let ring = try XCTUnwrap(engine.renderContext).ringBuffer
        var l = [Float](repeating: 0, count: 4096)
        var r = l
        XCTAssertEqual(ring.read(left: &l, right: &r, frameCount: 4096), 4096)
        // 440 Hz crosses zero about 75 times in 4096 frames, 660 Hz about 113 times.
        XCTAssertEqual(Double(zeroCrossings(l)), 75, accuracy: 8, "The seek must stay in song A")
        engine.stop()
    }

    /// Says it has `claimed` frames and ends after `real` ones, like an MP3 with a wrong length or a broken download.
    private final class ShortSong: PCMStreamDecoder, @unchecked Sendable {
        let format: DecodedAudioFormat
        let real: Int64
        let level: Float
        private(set) var currentFrame: Int64 = 0
        var isAtEnd: Bool { currentFrame >= real }
        init(claimed: Int64, real: Int64, level: Float) {
            format = DecodedAudioFormat(
                sampleRate: 44_100, channels: 2, bitDepth: 32, totalFrames: claimed, codecName: "Test", decoderName: "Test"
            )
            self.real = real
            self.level = level
        }
        func readFrames(into buffer: UnsafeMutablePointer<Float>, maxFrames: Int) throws -> Int {
            let count = Int(min(Int64(maxFrames), real - currentFrame))
            for index in 0..<(count * 2) { buffer[index] = level }
            currentFrame += Int64(count)
            return count
        }
        func seek(toFrame frame: Int64) throws { currentFrame = frame }
        func close() {}
    }

    func testTheNextSongRisesEvenlyWhenTheLastOneEndsInsideTheCrossfade() throws {
        // The fade begins at 26,460 and the first song ends at 30,000, long before the 44,100 it promised.
        let first = Track(filePath: "/a.mp3", durationSeconds: 1, album: "Album A")
        let second = Track(filePath: "/b.mp3", durationSeconds: 2, album: "Album B")
        let feeder = MobileGaplessDecoderStream(
            track: first, decoder: ShortSong(claimed: 44_100, real: 30_000, level: 0), outputSampleRate: 44_100,
            crossfadeEnabled: true, crossfadeDurationSeconds: 0.4
        )
        feeder.setPreloadedNext(track: second, decoder: ShortSong(claimed: 88_200, real: 88_200, level: 0.5))
        var left = [Float](repeating: 0, count: 2_048)
        var right = left
        var heard: [Float] = []
        var changes = 0
        while heard.count < 80_000 {
            let block = try feeder.readStereoFrames(left: &left, right: &right, maxFrames: 2_048)
            heard += left.prefix(block.frames)
            changes += block.transitions.count
            if block.frames == 0 { break }
        }
        XCTAssertGreaterThan(heard.count, 60_000)
        XCTAssertEqual(changes, 1)
        let largest = zip(heard, heard.dropFirst()).map { abs($0 - $1) }.max() ?? 1
        XCTAssertLessThan(largest, 0.001, "the level of the next song jumps")
        XCTAssertEqual(heard.last ?? 0, 0.5, accuracy: 0.0001)
    }

    @MainActor
    func testTheLastSongIsHeardToItsEndAtAnotherSpeed() async throws {
        let url = tempDir.appendingPathComponent("fastEnd.wav")
        _ = try writePhaseContinuousWAV(to: url, sampleRate: 48_000, frameCount: 12_000, frequencyHz: 440.0)
        let track = makeTrack(url: url, title: "A", album: "One", albumArtist: "X", trackNumber: 1, durationSeconds: 0.25)
        let engine = MobileAudioEngine(enableAudioSession: false)
        engine.setPlaybackRate(1.5)
        try await engine.play(track: track, startAtSeconds: 0, startPaused: true)
        let context = try XCTUnwrap(engine.renderContext)
        let isDecoded = await eventually { context.decoderFinishedFlag.load(ordering: .acquiring) }
        XCTAssertTrue(isDecoded)
        // 12,000 frames at 1.5 times the speed. The last 80 ms were missing.
        XCTAssertGreaterThanOrEqual(context.ringBuffer.availableToRead, 7_900)
        engine.stop()
    }

    /// The decoder can go on to the next song between the moment the engine looks and the moment it seeks.
    func testSeekRefusesASongTheDecoderHasLeft() throws {
        let u1 = tempDir.appendingPathComponent("left1.wav")
        let u2 = tempDir.appendingPathComponent("left2.wav")
        _ = try writePhaseContinuousWAV(to: u1, sampleRate: 48_000, frameCount: 4_800, frequencyHz: 440.0)
        _ = try writePhaseContinuousWAV(to: u2, sampleRate: 48_000, frameCount: 48_000, frequencyHz: 660.0)
        let a = makeTrack(url: u1, title: "A", album: "One", albumArtist: "X", trackNumber: 1, durationSeconds: 0.1)
        let b = makeTrack(url: u2, title: "B", album: "One", albumArtist: "X", trackNumber: 2, durationSeconds: 1.0)
        let stream = MobileGaplessDecoderStream(track: a, decoder: try AudioDecoderFactory.open(track: a), outputSampleRate: 48_000)
        stream.setPreloadedNext(track: b, decoder: try AudioDecoderFactory.open(track: b))
        XCTAssertTrue(try stream.seekPrimary(toSeconds: 0, in: a))
        var l = [Float](repeating: 0, count: 9_600)
        var r = l
        XCTAssertEqual(try stream.readStereoFrames(left: &l, right: &r, maxFrames: 9_600).frames, 9_600)
        XCTAssertEqual(stream.currentTrack.id, b.id)
        XCTAssertFalse(try stream.seekPrimary(toSeconds: 0.05, in: a))
        XCTAssertEqual(try stream.readStereoFrames(left: &l, right: &r, maxFrames: 4_800).frames, 4_800)
        XCTAssertEqual(Double(zeroCrossings(Array(l.prefix(4_800)))), 132, accuracy: 4, "Song B goes on where it was")
        stream.close()
    }

    /// The end of a loop hardly ever fits its start: each repeat was a jump of up to twice the level.
    func testARepeatingSectionDoesNotClick() throws {
        let url = tempDir.appendingPathComponent("loop.wav")
        _ = try writePhaseContinuousWAV(to: url, sampleRate: 48_000, frameCount: 48_000, frequencyHz: 100.0)
        let song = makeTrack(url: url, title: "Loop", album: "One", albumArtist: "X", trackNumber: 1, durationSeconds: 1.0)
        // From one crest of the wave to the opposite one.
        for (start, end) in [(0.1025, 0.3075), (0.1075, 0.3025)] {
            let stream = MobileGaplessDecoderStream(track: song, decoder: try AudioDecoderFactory.open(track: song), outputSampleRate: 48_000)
            stream.setLoopRange(startSeconds: start, endSeconds: end)
            var heard: [Float] = [], repeats = 0
            for count in [100, 2_048, 57, 4_096, 9_999, 2_048, 13_000, 9_600] {
                var l = [Float](repeating: 0, count: count), r = l
                let result = try stream.readStereoFrames(left: &l, right: &r, maxFrames: count)
                heard += l.prefix(result.frames)
                repeats += result.transitions.count
            }
            stream.close()
            let loudest = heard.map(abs).max() ?? 0
            let step = zip(heard, heard.dropFirst()).map { abs($1 - $0) }.max() ?? 9
            XCTAssertGreaterThanOrEqual(repeats, 1)
            XCTAssertGreaterThan(loudest, 0.1)
            XCTAssertLessThan(step, loudest * 0.05)
        }
    }

    func testCrossfadeReportsHowMuchOfTheNewSongWasAlreadyHeard() throws {
        let sr = 48_000, frames = 48_000
        let u1 = tempDir.appendingPathComponent("xpos1.wav")
        let u2 = tempDir.appendingPathComponent("xpos2.wav")
        _ = try writePhaseContinuousWAV(to: u1, sampleRate: sr, frameCount: frames, frequencyHz: 440.0)
        _ = try writePhaseContinuousWAV(to: u2, sampleRate: sr, frameCount: frames, frequencyHz: 660.0)
        let t1 = makeTrack(url: u1, title: "A", album: "One", albumArtist: "X", trackNumber: 1, durationSeconds: 1.0)
        let t2 = makeTrack(url: u2, title: "B", album: "Two", albumArtist: "Y", trackNumber: 1, durationSeconds: 1.0)
        let stream = MobileGaplessDecoderStream(
            track: t1, decoder: try AudioDecoderFactory.open(track: t1), outputSampleRate: Double(sr),
            crossfadeEnabled: true, crossfadeDurationSeconds: 0.3
        )
        stream.setPreloadedNext(track: t2, decoder: try AudioDecoderFactory.open(track: t2))
        var start: Double?
        var l = [Float](repeating: 0, count: 2048)
        var r = l
        while true {
            let result = try stream.readStereoFrames(left: &l, right: &r, maxFrames: 2048)
            if let change = result.transitions.first(where: \.wasCrossfaded) { start = change.nextStartSeconds }
            if result.reachedEOF { break }
        }
        XCTAssertEqual(try XCTUnwrap(start), 0.3, accuracy: 0.01)
    }

    func testTheDecoderKnowsWhenTwoSongsOverlap() throws {
        let sr = 48_000
        let u1 = tempDir.appendingPathComponent("overlap1.wav")
        let u2 = tempDir.appendingPathComponent("overlap2.wav")
        _ = try writePhaseContinuousWAV(to: u1, sampleRate: sr, frameCount: sr, frequencyHz: 440.0)
        _ = try writePhaseContinuousWAV(to: u2, sampleRate: sr, frameCount: sr, frequencyHz: 660.0)
        let t1 = makeTrack(url: u1, title: "A", album: "One", albumArtist: "X", trackNumber: 1, durationSeconds: 1.0)
        let t2 = makeTrack(url: u2, title: "B", album: "Two", albumArtist: "Y", trackNumber: 1, durationSeconds: 1.0)
        let stream = MobileGaplessDecoderStream(
            track: t1, decoder: try AudioDecoderFactory.open(track: t1), outputSampleRate: Double(sr),
            crossfadeEnabled: true, crossfadeDurationSeconds: 0.3
        )
        defer { stream.close() }
        stream.setPreloadedNext(track: t2, decoder: try AudioDecoderFactory.open(track: t2))
        var l = [Float](repeating: 0, count: 1024)
        var r = l
        var overlapping = 0
        while true {
            let result = try stream.readStereoFrames(left: &l, right: &r, maxFrames: 1024)
            if stream.isCrossfading { overlapping += result.frames }
            if result.reachedEOF { break }
        }
        XCTAssertEqual(Double(overlapping) / Double(sr), 0.3, accuracy: 0.05)
        XCTAssertFalse(stream.isCrossfading)
    }

    /// The signal path lists what is changing the sound now, not what is still waiting in the buffer.
    @MainActor
    func testRunningFadesAreListedInTheSignalPath() throws {
        let ring = MobileGaplessRingBuffer(capacityPowerOfTwo: 65_536)
        let context = MobileAudioRenderContext(
            ringBuffer: ring, equalizerDSP: EqualizerDSP(), replayGainProcessor: ReplayGainProcessor(), crossfeedDSP: CrossfeedDSP(),
            stereoMatrixDSP: StereoMatrixDSP(), convolutionEngine: ConvolutionEngine(), outputSampleRate: 48_000
        )
        context.resetForNewStream(generation: 1, originRingFrame: 0, baseSeconds: 0)
        XCTAssertFalse(context.isCrossfadeAudible)
        context.noteCrossfade(isRunning: true, blockStart: 10_000, blockFrames: 1_000)
        context.renderedRingFrame.store(9_999, ordering: .releasing)
        XCTAssertFalse(context.isCrossfadeAudible, "The overlap is decoded, but not heard yet")
        context.renderedRingFrame.store(10_000, ordering: .releasing)
        XCTAssertFalse(context.isCrossfadeAudible, "Everything before the overlap was played, nothing of it yet")
        context.renderedRingFrame.store(10_001, ordering: .releasing)
        XCTAssertTrue(context.isCrossfadeAudible)
        context.noteCrossfade(isRunning: true, blockStart: 11_000, blockFrames: 1_000)
        context.noteCrossfade(isRunning: false, blockStart: 12_000, blockFrames: 1_000)
        context.renderedRingFrame.store(12_999, ordering: .releasing)
        XCTAssertTrue(context.isCrossfadeAudible)
        context.renderedRingFrame.store(13_000, ordering: .releasing)
        XCTAssertFalse(context.isCrossfadeAudible)

        let engine = MobileAudioEngine(enableAudioSession: false)
        let track = Track(filePath: "/x.wav", format: .wav, sampleRate: 48_000, bitDepth: 16, durationSeconds: 60, isLossless: true)
        engine.configureWaveMTestingContext(track: track)
        var changes = 0
        engine.onRunningFadesChanged = { changes += 1 }
        XCTAssertFalse(engine.activeDSPStageLabels().contains("Sleep Timer"))
        engine.beginSleepFadeOut(durationSeconds: 5)
        var left = [Float](repeating: 0, count: 256)
        var right = left
        engine.renderWaveMTestingBlock(left: &left, right: &right, frameCount: 256)
        XCTAssertTrue(engine.currentFormatSnapshot.activeDSPStages.contains("Sleep Timer"))
        engine.cancelSleepFadeOut()
        engine.renderWaveMTestingBlock(left: &left, right: &right, frameCount: 256)
        XCTAssertFalse(engine.currentFormatSnapshot.activeDSPStages.contains("Sleep Timer"))
        XCTAssertEqual(changes, 2)
        engine.stop()
    }

    /// A short song after a long one must not be over while a long crossfade still holds it down.
    func testACrossfadeTakesLessThanHalfOfAShortNextSong() throws {
        let sr = 48_000
        let u1 = tempDir.appendingPathComponent("long.wav")
        let u2 = tempDir.appendingPathComponent("short.wav")
        _ = try writePhaseContinuousWAV(to: u1, sampleRate: sr, frameCount: 3 * sr, frequencyHz: 440.0)
        _ = try writePhaseContinuousWAV(to: u2, sampleRate: sr, frameCount: sr / 2, frequencyHz: 660.0)
        let t1 = makeTrack(url: u1, title: "A", album: "One", albumArtist: "X", trackNumber: 1, durationSeconds: 3.0)
        let t2 = makeTrack(url: u2, title: "B", album: "Two", albumArtist: "Y", trackNumber: 1, durationSeconds: 0.5)
        let stream = MobileGaplessDecoderStream(
            track: t1, decoder: try AudioDecoderFactory.open(track: t1), outputSampleRate: Double(sr),
            crossfadeEnabled: true, crossfadeDurationSeconds: 4
        )
        defer { stream.close() }
        stream.setPreloadedNext(track: t2, decoder: try AudioDecoderFactory.open(track: t2))
        var start: Double?
        var frames = 0
        var l = [Float](repeating: 0, count: 2048)
        var r = l
        while true {
            let result = try stream.readStereoFrames(left: &l, right: &r, maxFrames: 2048)
            frames += result.frames
            if let change = result.transitions.first(where: \.wasCrossfaded) { start = change.nextStartSeconds }
            if result.reachedEOF { break }
        }
        XCTAssertEqual(try XCTUnwrap(start), 0.225, accuracy: 0.01)
        XCTAssertEqual(Double(frames) / Double(sr), 3.275, accuracy: 0.05)
    }

    /// A song that iCloud still has to fetch must not hold up the screen, so this check never opens the file.
    func testFormatCheckBeforePlayingDoesNotTouchTheFile() {
        let missing = URL(fileURLWithPath: "/nowhere/song.flac")
        XCTAssertTrue(MobileAudioEngine.validateFormatWithoutReading(for: makeTrack(url: missing, title: "A", format: .flac)).isSupported)
        let wma = URL(fileURLWithPath: "/nowhere/song.wma")
        XCTAssertFalse(MobileAudioEngine.validateFormatWithoutReading(for: makeTrack(url: wma, title: "B", format: .unknown)).isSupported)
    }

    // MARK: - Wave G1

    @MainActor
    private func sessionPlayer(_ db: LibraryDatabase, defaults: UserDefaults) -> MobilePlaybackController {
        MobilePlaybackController(database: db, engine: MobileAudioEngine(enableAudioSession: false),
                                 musicDirectoryURL: tempDir, userDefaults: defaults, enableSystemIntegration: false)
    }

    private func sessionTracks(_ db: LibraryDatabase) async throws -> [Track] {
        let tracks = try ["Reprise", "Encore"].map { title in
            let url = tempDir.appendingPathComponent("\(title).wav")
            _ = try writePhaseContinuousWAV(to: url, frameCount: 96_000)
            return makeTrack(url: url, title: title, durationSeconds: 2)
        }
        try await db.upsertTracks(tracks)
        return tracks
    }

    @MainActor
    func testImplicitSessionRestoresPausedAtExactOccurrenceAndSkipsMissingIDs() async throws {
        let db = try LibraryDatabase.inMemory()
        let defaults = makeIsolatedUserDefaults()
        let tracks = try await sessionTracks(db)
        let first = sessionPlayer(db, defaults: defaults)
        let missing = makeTrack(url: tempDir.appendingPathComponent("removed.wav"), title: "Removed")
        await first.play(tracks: [tracks[0], missing, tracks[1], tracks[0], tracks[1]], startingAt: 3)
        first.pausePlayback()
        first.seek(to: 0.65)
        first.toggleShuffle()
        first.repeatMode = .all
        await first.saveCurrentQueue(named: "Reprises")
        first.checkpointSession()
        let savedID = try XCTUnwrap(first.activeSavedQueueID)
        let restored = sessionPlayer(db, defaults: defaults)
        defer { first.stopPlayback(); restored.stopPlayback() }
        await restored.restoreLastSessionIfNeeded()
        XCTAssertEqual(restored.queue.map(\.id), [tracks[0].id, tracks[1].id, tracks[0].id, tracks[1].id])
        XCTAssertEqual(restored.currentQueueIndex, 2)
        XCTAssertEqual(restored.currentTime, 0.65, accuracy: 0.03)
        XCTAssertEqual(restored.playbackStatus, .paused)
        XCTAssertFalse(restored.isPlaying)
        XCTAssertTrue(restored.isShuffleEnabled)
        XCTAssertEqual(restored.repeatMode, .all)
        XCTAssertEqual(restored.activeSavedQueueID, savedID)
        XCTAssertEqual(restored.queueSourceLabel, "Reprises")
        restored.clearQueue()
        await restored.restoreLastSessionIfNeeded()
        XCTAssertTrue(restored.queue.isEmpty)
    }

    @MainActor
    func testNewerNotedPositionWinsOnlyForTheSameSong() {
        let defaults = makeIsolatedUserDefaults()
        let song = UUID(), saved = Date(timeIntervalSince1970: 1_000)
        let session = MobileImplicitSessionSnapshot(
            queueTrackIDs: [UUID(), song], currentQueueIndex: 1, elapsedSeconds: 3, isShuffleEnabled: false,
            repeatMode: .off, activeSavedQueueID: nil, queueSourceLabel: nil, updatedAt: saved)
        func note(_ seconds: Double, _ track: UUID, after delay: TimeInterval) -> Double {
            MobilePlaybackController.notePosition(seconds, of: track, at: saved + delay, in: defaults)
            return MobilePlaybackController.elapsedToRestore(session, in: defaults)
        }
        XCTAssertEqual(MobilePlaybackController.elapsedToRestore(session, in: defaults), 3, "nothing noted yet")
        XCTAssertEqual(note(1_800, song, after: 1_797), 1_800, "the app stopped half an hour in")
        XCTAssertEqual(note(40, song, after: -5), 3, "the saved session is newer")
        XCTAssertEqual(note(40, UUID(), after: 60), 3, "another song")
    }

    @MainActor
    func testResumePositionWrittenOnPauseAndClearedOnCompletionAndRestart() async throws {
        let db = try LibraryDatabase.inMemory()
        let song = try await sessionTracks(db)[0]
        let player = sessionPlayer(db, defaults: makeIsolatedUserDefaults())
        defer { player.stopPlayback() }
        await player.play(tracks: [song], startingAt: 0)
        player.pausePlayback()
        // Set the playback clock deterministically without requiring a minute-long fixture.
        player.duration = 60
        player.currentTime = 21
        player.pausePlayback()
        await player.waitForPendingQueueWrites()
        let paused = try await db.fetchTrack(id: song.id)
        XCTAssertEqual(paused?.resumePositionSeconds, 21)
        player.seek(to: 0)
        await player.waitForPendingQueueWrites()
        let restarted = try await db.fetchTrack(id: song.id)
        XCTAssertNil(restarted?.resumePositionSeconds)
        try await db.updateResumePosition(trackID: song.id, seconds: 25)
        await player.handleStreamCompleted()
        await player.waitForPendingQueueWrites()
        let finished = try await db.fetchTrack(id: song.id)
        XCTAssertNil(finished?.resumePositionSeconds)
    }

    /// Previous on the widget, which shows the station, put the song paused for the radio back to its beginning.
    @MainActor
    func testPreviousOnTheWidgetLeavesTheSongPausedForTheRadio() async throws {
        let db = try LibraryDatabase.inMemory()
        let song = try await sessionTracks(db)[0]
        let player = sessionPlayer(db, defaults: makeIsolatedUserDefaults())
        defer { player.stopPlayback() }
        let router = MobileIntentRouter(database: db, registerSystemObservers: false)
        router.attach(playbackController: player, database: db)
        await player.play(tracks: [song], startingAt: 0)
        player.pausePlayback()
        player.duration = 60
        player.currentTime = 21
        let radio = MobileRadioStore(userDefaults: makeIsolatedUserDefaults())
        radio.attach(playback: player)
        radio.player.play(station: InternetRadioStation(name: "Night Radio", streamURL: "https://radio.invalid/live.mp3"))
        await router.previousTrack()
        XCTAssertEqual(player.currentTime, 21)
        radio.stop()
        await router.previousTrack()
        XCTAssertEqual(player.currentTime, 0)
    }

    @MainActor
    func testQueueUndoAcrossClearUpcomingAndReplacementRestoresOccurrenceTimeAndSource() async throws {
        let db = try LibraryDatabase.inMemory()
        let tracks = try await sessionTracks(db)
        let player = sessionPlayer(db, defaults: makeIsolatedUserDefaults())
        defer { player.stopPlayback() }
        let original = [tracks[0], tracks[1], tracks[0], tracks[1]]
        await player.play(tracks: original, startingAt: 2, sourceLabel: "Live set")
        player.pausePlayback()
        player.seek(to: 0.75)
        player.toggleShuffle()
        player.repeatMode = .one
        XCTAssertEqual(player.remainingQueueDurationSeconds, 3.25, accuracy: 0.03)
        player.clearUpcoming()
        XCTAssertEqual(player.queue.count, 3)
        XCTAssertEqual(player.currentQueueIndex, 2)
        await player.play(tracks: [tracks[1]], startingAt: 0, sourceLabel: "New set")
        player.repeatMode = .off
        player.undoLastQueueMutation()
        XCTAssertEqual(player.queue.count, 3)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.queueSourceLabel, "Live set")
        XCTAssertEqual(player.currentQueueIndex, 2)
        XCTAssertEqual(player.currentTime, 0.75, accuracy: 0.03)
        XCTAssertTrue(player.isShuffleEnabled)
        XCTAssertEqual(player.repeatMode, .one)
        player.undoLastQueueMutation()
        XCTAssertEqual(player.queue.map(\.id), original.map(\.id))
        XCTAssertEqual(player.currentQueueIndex, 2)
        XCTAssertEqual(player.currentTime, 0.75, accuracy: 0.03)
        XCTAssertFalse(player.canUndoQueueMutation)
        for _ in 0..<17 { player.enqueueLast([tracks[1]]) }
        for _ in 0..<15 { player.undoLastQueueMutation() }
        XCTAssertEqual(player.queue.count, original.count + 2)
        XCTAssertFalse(player.canUndoQueueMutation)
    }

    @MainActor
    func testContinueListeningExcludesFinishedAndRecentlyPlayedOnlySongs() async throws {
        let db = try LibraryDatabase.inMemory()
        var tracks = try await sessionTracks(db)
        for index in tracks.indices {
            tracks[index].durationSeconds = 60
            tracks[index].lastPlayed = Date()
        }
        tracks[0].resumePositionSeconds = 23
        try await db.upsertTracks(tracks)
        let store = MobileLibraryStore(database: db, inMemory: true, musicDirectoryURL: tempDir,
                                       userDefaults: makeIsolatedUserDefaults())
        await store.reload()
        XCTAssertEqual(store.tracks(forSection: HomeSectionItem(kind: .continueListening)).map(\.id), [tracks[0].id])
        XCTAssertEqual(store.tracks(forSection: HomeSectionItem(kind: .recentlyPlayed)).count, 2)
        try await db.updateResumePosition(trackID: tracks[0].id, seconds: nil)
        await store.reload()
        XCTAssertTrue(store.tracks(forSection: HomeSectionItem(kind: .continueListening)).isEmpty)
    }

    /// After an audiobook went on from Continue Listening, the next one there began anew and its place was gone.
    func testContinueListeningLeavesTheOtherLongRecordingsAlone() {
        let tracks = [7_200.0, 200, 3_600, 240].map { Track(filePath: "/\($0).flac", durationSeconds: $0) }
        let (songs, start) = MobileHomeView.goingOn(with: 2, of: tracks)
        XCTAssertEqual(songs.map(\.id), [tracks[1].id, tracks[2].id, tracks[3].id])
        XCTAssertEqual(start, 1)
        XCTAssertEqual(MobileHomeView.goingOn(with: 0, of: tracks).songs.map(\.id), [tracks[0].id, tracks[1].id, tracks[3].id])
    }

    func testNamedWidgetSnapshotPreservesQueueIdentityAlongsideName() throws {
        let id = UUID()
        let snapshot = WidgetNowPlayingSnapshot(activeSavedQueueName: "Reprises")
        let data = try snapshot.encodedSnapshot(activeSavedQueueID: id)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(payload["activeSavedQueueID"] as? String, id.uuidString)
        XCTAssertEqual(payload["activeSavedQueueName"] as? String, "Reprises")
        XCTAssertEqual(try JSONDecoder().decode(WidgetNowPlayingSnapshot.self, from: data), snapshot)
    }

    @MainActor
    func testNamedWidgetResumeSurvivesColdLaunchAndDeletedQueueDoesNotPlayAnother() async throws {
        let db = try LibraryDatabase.inMemory()
        let tracks = try await sessionTracks(db)
        let target = SavedQueue(name: "Mix", trackIDs: [tracks[1].id, tracks[0].id], currentIndex: 1)
        let other = SavedQueue(name: "Mix", trackIDs: [tracks[1].id])
        try await db.upsertSavedQueue(target)
        try await db.upsertSavedQueue(other)
        let defaults = makeIsolatedUserDefaults()
        let previous = sessionPlayer(db, defaults: defaults)
        await previous.switchToSavedQueue(other.id)
        previous.pausePlayback()
        let player = sessionPlayer(db, defaults: defaults)
        defer { previous.stopPlayback(); player.stopPlayback() }
        let router = MobileIntentRouter(database: db)
        router.attach(playbackController: player, database: db)
        let command = PendingWidgetCommand(kind: .resumeSavedQueue, targetSavedQueueID: target.id)
        let wire = try JSONEncoder().encode(command)
        await router.executeWidgetCommand(try JSONDecoder().decode(PendingWidgetCommand.self, from: wire))
        XCTAssertEqual(player.activeSavedQueueID, target.id)
        XCTAssertEqual(player.currentTrack?.id, tracks[0].id)
        XCTAssertEqual(player.currentQueueIndex, 1)
        XCTAssertTrue(player.isPlaying)
        player.pausePlayback()
        try await db.deleteSavedQueue(id: other.id)
        await router.executeWidgetCommand(PendingWidgetCommand(kind: .resumeSavedQueue, targetSavedQueueID: other.id))
        XCTAssertEqual(player.activeSavedQueueID, target.id)
        XCTAssertFalse(player.isPlaying)
        XCTAssertNotNil(router.lastCommandError)
        XCTAssertEqual(router.queueResumeError, "This saved queue no longer exists.")
    }

    // MARK: - Wave M4 Tests (4-Tier Workstation, Live Activity Timer/Privacy, CarPlay & Intents)

    func testWaveM4LayoutMetrics4TierWorkstationBreakpoints() {
        let slideOver = MobileLayoutMetrics(containerWidth: 390, containerHeight: 844)
        XCTAssertEqual(slideOver.layoutTier, .compact)
        XCTAssertFalse(slideOver.supportsDualPane)
        XCTAssertFalse(slideOver.supportsPersistentInspector)

        let split = MobileLayoutMetrics(containerWidth: 540, containerHeight: 900)
        XCTAssertEqual(split.layoutTier, .split)
        XCTAssertFalse(split.supportsDualPane)
        XCTAssertFalse(split.supportsPersistentInspector)

        let portraitPad = MobileLayoutMetrics(containerWidth: 834, containerHeight: 1194)
        XCTAssertEqual(portraitPad.layoutTier, .dualPane)
        XCTAssertTrue(portraitPad.supportsDualPane)
        XCTAssertFalse(portraitPad.supportsPersistentInspector)

        let workstation = MobileLayoutMetrics(containerWidth: 1366, containerHeight: 1024)
        XCTAssertEqual(workstation.layoutTier, .workstation)
        XCTAssertTrue(workstation.supportsDualPane)
        XCTAssertTrue(workstation.supportsPersistentInspector)
        XCTAssertGreaterThanOrEqual(workstation.idealInspectorWidth, 300)
        XCTAssertLessThanOrEqual(workstation.idealInspectorWidth, 380)
    }

    @MainActor
    func testWaveM4LiveActivityTimerIntervalStaleDateAndLockScreenPrivacy() throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        var track = makeTrack(
            url: URL(fileURLWithPath: "/tmp/m4_live.flac"),
            title: "Kind of Blue",
            trackNumber: 1,
            durationSeconds: 300
        )
        track.artists = ["Miles Davis"]
        track.album = "Kind of Blue"
        track.isLoved = true

        // Playing at 1.5x speed from 60s elapsed -> 240s remaining = 160s wall-clock remaining, staleDate = +220s
        let playing = MobileLiveActivityCoordinator.makeContentState(
            track: track,
            isPlaying: true,
            elapsedSeconds: 60,
            durationSeconds: 300,
            formatBadge: "FLAC · 24/96",
            accentRawValue: "system",
            artworkFilePath: "/tmp/cover.jpg",
            playbackRate: 1.5,
            isLoved: true,
            hideTrackTitleOnLockScreen: false,
            now: now
        )
        let interval = try XCTUnwrap(playing.state.liveTimerInterval)
        XCTAssertEqual(interval.lowerBound.timeIntervalSince(now), -40.0, accuracy: 0.1)
        XCTAssertEqual(interval.upperBound.timeIntervalSince(now), 160.0, accuracy: 0.1)
        XCTAssertEqual(playing.staleDate.timeIntervalSince(interval.upperBound), 60.0, accuracy: 0.1)
        XCTAssertEqual(playing.state.displayTitle, "Kind of Blue")
        XCTAssertEqual(playing.state.artworkFilePath, "/tmp/cover.jpg")
        XCTAssertTrue(playing.state.isLoved)

        // Paused -> nil timerInterval, 30-minute staleDate
        let paused = MobileLiveActivityCoordinator.makeContentState(
            track: track,
            isPlaying: false,
            elapsedSeconds: 60,
            durationSeconds: 300,
            formatBadge: "FLAC · 24/96",
            accentRawValue: "system",
            artworkFilePath: "/tmp/cover.jpg",
            now: now
        )
        XCTAssertNil(paused.state.liveTimerInterval)
        XCTAssertEqual(paused.staleDate.timeIntervalSince(now), 1800.0, accuracy: 0.1)

        // Lock Screen Privacy enabled -> suppresses title, subtitle, and artwork path
        let privateState = MobileLiveActivityCoordinator.makeContentState(
            track: track,
            isPlaying: true,
            elapsedSeconds: 30,
            durationSeconds: 300,
            formatBadge: "FLAC · 24/96",
            accentRawValue: "system",
            artworkFilePath: "/tmp/cover.jpg",
            hideTrackTitleOnLockScreen: true,
            now: now
        )
        XCTAssertEqual(privateState.state.displayTitle, "SonoKeep")
        XCTAssertEqual(privateState.state.displaySubtitle, "Private Listening")
        XCTAssertNil(privateState.state.artworkFilePath)
    }

    @MainActor
    func testWaveM4CarPlayBudgetReallocationAndIntentRouterLoveResume() async throws {
        // Smart playlist budget reallocation must never waste slots when one side has fewer items.
        let mostlyManual = CarPlayTemplateBuilder.allocatePlaylistBudgets(manualCount: 10, smartCount: 1, limit: 12)
        XCTAssertEqual(mostlyManual.manual, 10)
        XCTAssertEqual(mostlyManual.smart, 1)

        let mostlySmart = CarPlayTemplateBuilder.allocatePlaylistBudgets(manualCount: 2, smartCount: 15, limit: 12)
        XCTAssertEqual(mostlySmart.manual, 2)
        XCTAssertEqual(mostlySmart.smart, 10)

        let overflowBoth = CarPlayTemplateBuilder.allocatePlaylistBudgets(manualCount: 14, smartCount: 14, limit: 12)
        XCTAssertEqual(overflowBoth.manual + overflowBoth.smart, 12)
        XCTAssertEqual(overflowBoth.manual, 6)
        XCTAssertEqual(overflowBoth.smart, 6)

        // Backward-compatible decoding of legacy WidgetNowPlayingSnapshot payloads
        let legacyJSON = """
        {"title":"Blue in Green","artist":"Miles Davis","album":"Kind of Blue","isPlaying":true,"formatSummary":"FLAC","accentRawValue":"system","updatedAt":1760000000}
        """
        let decoded = try JSONDecoder().decode(WidgetNowPlayingSnapshot.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.title, "Blue in Green")
        XCTAssertFalse(decoded.isLoved)
        XCTAssertFalse(decoded.hideTrackTitleOnLockScreen)
        XCTAssertEqual(decoded.playbackRate, 1.0)

        // Intent router love + shuffle + repeat + resume saved queue
        let db = try LibraryDatabase(inMemory: true)
        let source = LibrarySource(name: "M4", rootPath: tempDir.path)
        try await db.upsertSource(source)
        // Long enough that a slow test machine is still playing at the end.
        let wav1 = tempDir.appendingPathComponent("m4_router_1.wav")
        let wav2 = tempDir.appendingPathComponent("m4_router_2.wav")
        _ = try writePhaseContinuousWAV(to: wav1, sampleRate: 48_000, frameCount: 48_000 * 30)
        _ = try writePhaseContinuousWAV(to: wav2, sampleRate: 48_000, frameCount: 48_000 * 30)
        var track1 = makeTrack(url: wav1, title: "Router Song 1", trackNumber: 1, durationSeconds: 30.0)
        track1.sourceID = source.id
        var track2 = makeTrack(url: wav2, title: "Router Song 2", trackNumber: 2, durationSeconds: 30.0)
        track2.sourceID = source.id
        try await db.upsertTracks([track1, track2])

        let controller = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: tempDir,
            userDefaults: makeIsolatedUserDefaults(),
            enableSystemIntegration: false
        )
        defer { controller.stopPlayback() }
        let router = MobileIntentRouter(database: db, registerSystemObservers: false)
        router.attach(playbackController: controller, database: db)

        await controller.play(tracks: [track1, track2], startingAt: 0)
        await controller.saveCurrentQueue(named: "Commute Mix")
        let toggledLove = await router.toggleLoveCurrentTrack()
        XCTAssertTrue(toggledLove)
        XCTAssertTrue(router.currentQueueSnapshot().isLoved)

        router.toggleShuffle()
        XCTAssertTrue(router.currentQueueSnapshot().isShuffleEnabled)
        router.cycleRepeatMode()
        XCTAssertNotEqual(router.currentQueueSnapshot().repeatMode, .off)

        controller.pausePlayback()
        let resumed = await router.resumeLastOrFirstSavedQueue()
        XCTAssertTrue(resumed)
        XCTAssertTrue(controller.isPlaying)
    }

    // MARK: - The Listening Room

    @MainActor
    func testListeningRoomPreviewRevertAndEntitlementFallback() {
        for platform in [StudioPlatformScope.iOS, .iPadOS] {
            let studio = MobileAppearanceCoordinator()
            studio.platformScope = platform
            studio.edit { $0.meters = true }
            let original = studio.saved
            XCTAssertNil(studio.preview)
            XCTAssertFalse(original.requiresPass(for: platform))

            studio.listeningChoice(\.meterFace).wrappedValue = .blackLaboratory
            studio.listeningChoice(\.stageStyle).wrappedValue = .reelToReel
            studio.listeningChoice(\.linerTreatment).wrappedValue = .archivePaper
            studio.listeningChoice(\.lyricsTreatment).wrappedValue = .libretto
            XCTAssertTrue(studio.isLockedPreview)
            XCTAssertTrue(studio.value.meters)
            XCTAssertEqual(studio.value.look.meterFace, .blackLaboratory)
            XCTAssertEqual(studio.value.look.stageStyle, .reelToReel)
            XCTAssertEqual(studio.value.look.linerTreatment, .archivePaper)
            XCTAssertEqual(studio.value.look.lyricsTreatment, .libretto)
            let features = studio.value.paidFeatures(for: platform)
            for feature in [StudioPassFeature.stageStyle, .meterFace, .linerTreatment, .lyricsTreatment] {
                XCTAssertTrue(features.contains(feature))
            }
            studio.keepChanges()
            XCTAssertEqual(studio.saved, original)
            studio.revert()
            XCTAssertNil(studio.preview)
            XCTAssertEqual(studio.value, original.free)

            studio.listeningChoice(\.meterFace).wrappedValue = .precisionIvory
            studio.reconcile(true)
            studio.keepChanges()
            studio.reconcile(false)
            XCTAssertEqual(studio.value.look.meterFace, .standard)
            XCTAssertTrue(studio.value.meters)
            studio.edit { $0.meters = false }
            studio.reconcile(true)
            XCTAssertEqual(studio.value.look.meterFace, .precisionIvory)
            XCTAssertFalse(studio.value.meters)
        }
    }

    func testChromaticArchiveOrderAcrossHueSeamAndNeutralTail() {
        func entry(_ id: String, _ hue: Double, _ lightness: Double, neutral: Bool = false) -> ArtworkArchiveSignature {
            .init(artworkHash: id, classification: neutral ? .monochrome : .chromatic,
                  dominantOKLCH: .init(l: lightness, c: neutral ? 0 : 0.18, h: hue),
                  averageLightness: lightness, chromaticCoverage: neutral ? 0 : 1, primaryHex: nil)
        }
        let entries: [ArtworkArchiveSignature] = [
            .missingArtwork(artworkHash: "missing"), entry("last", 24, 0.5),
            entry("black", 0, 0.02, neutral: true), entry("white", 0, 0.98, neutral: true),
            entry("b", 25, 0.3), entry("a", 25, 0.3), entry("light", 27, 0.8),
            entry("down", 30, 0.2), entry("up", 32, 0.9)
        ]
        let sorted = entries.sorted {
            ArtworkArchiveSorter.sortKey(for: $0, albumID: $0.artworkHash)
                < ArtworkArchiveSorter.sortKey(for: $1, albumID: $1.artworkHash)
        }
        XCTAssertEqual(sorted.map(\.artworkHash), ["a", "b", "light", "up", "down", "last", "white", "black", "missing"])
    }

    func testReverseSleevePresentsOnlyLocalVersionsWithMeasuredCoverage() throws {
        var first = makeTrack(url: tempDir.appendingPathComponent("one.wav"), title: "I", album: "Suite")
        var second = makeTrack(url: tempDir.appendingPathComponent("two.wav"), title: "II", album: "Suite", discNumber: 2)
        first.composers = ["A", "B"]
        second.composers = ["A"]
        first.year = 1990
        second.year = 1990
        first.dynamicRangeDR = 12
        first.spectralVerdict = SpectralVerdict.verifiedLossless.rawValue
        var deluxe = makeTrack(url: tempDir.appendingPathComponent("new.wav"), title: "I", album: "Suite (Deluxe Edition)")
        deluxe.year = 2018
        deluxe.catalogNumber = "SK-02"
        let other = makeTrack(url: tempDir.appendingPathComponent("other.wav"), title: "I",
                              album: "Suite", albumArtist: "Different Artist")
        let document = AlbumLinerDocument.build(albumTitle: "Suite", albumArtist: "Test Artist",
            tracks: [second, first], allLibraryTracks: [other, first, second, deluxe])
        XCTAssertEqual(document.discs.compactMap(\.discNumber), [1, 2])
        XCTAssertEqual(document.sharedCredits.composers, ["A"])
        XCTAssertEqual(document.discs.first?.tracks.first?.exceptionCredits.composers, ["B"])
        XCTAssertEqual(document.localVersions.count, 2)
        let original = try XCTUnwrap(document.localVersions.first)
        XCTAssertEqual(original.trackIDs, [first.id, second.id])
        XCTAssertEqual(original.averageDR14, 12)
        XCTAssertEqual(original.analyzedDRCount, 1)
        XCTAssertEqual(original.spectralVerdict, .unscanned)
        let edition = try XCTUnwrap(document.localVersions.last)
        XCTAssertEqual(edition.editionQualifier, "Deluxe Edition")
        XCTAssertEqual(edition.catalogNumber, "SK-02")
        XCTAssertNil(edition.averageDR14)
    }

    // MARK: - Wave G4 Tests (Bespoke Collections, Free Duplication, Platform Paid Evaluator & Named Practice Loops)

    @MainActor
    func testWaveG4CollectionAuditionRevertAndFunctionalPreservation() {
        var initial = MobileStudioSettings()
        initial.oledPureBlackAccessibility = true
        initial.meters = true
        initial.metadataTemplate = StudioTransportMetadataTemplate.forPreset(.audiophile)
        initial.listening.iPadArrangement = .reading
        initial.listening.iPadSplitRatio = 0.56
        initial.showAlphabetIndex = false

        let coordinator = MobileAppearanceCoordinator(initial)
        coordinator.platformScope = .iOS

        // Unentitled audition of After Hours Vinyl enters live in-memory preview without touching saved baseline or functional settings.
        coordinator.applyCollection(.afterHoursVinyl)
        XCTAssertNotNil(coordinator.preview)
        XCTAssertTrue(coordinator.isLockedPreview)
        XCTAssertEqual(coordinator.previewLabel, "After Hours Vinyl")
        XCTAssertEqual(coordinator.value.look.skin, .obsidian)
        XCTAssertEqual(coordinator.value.look.scheme, .dark)
        XCTAssertEqual(coordinator.value.look.accentSource, .preset(.burnishedBrass))
        XCTAssertEqual(coordinator.value.look.stageStyle, .vinylStage)
        XCTAssertEqual(coordinator.value.look.artworkMatching, .fullAtmosphere)
        XCTAssertEqual(coordinator.value.artworkFrame, .recordSleeve)

        // Functional & accessibility preferences stay 100% untouched.
        XCTAssertTrue(coordinator.value.oledPureBlackAccessibility)
        XCTAssertTrue(coordinator.value.meters)
        XCTAssertEqual(coordinator.value.metadataTemplate, StudioTransportMetadataTemplate.forPreset(.audiophile))
        XCTAssertEqual(coordinator.value.listening.iPadArrangement, .reading)
        XCTAssertEqual(coordinator.value.listening.iPadSplitRatio, 0.56, accuracy: 0.001)
        XCTAssertFalse(coordinator.value.showAlphabetIndex)

        // Saved baseline never mutates during locked preview.
        XCTAssertEqual(coordinator.saved.look.skin, .studio)
        XCTAssertEqual(coordinator.saved.artworkFrame, .clean)
        XCTAssertEqual(coordinator.saved.look.stageStyle, .standard)

        // Revert restores full baseline cleanly.
        coordinator.revert()
        XCTAssertNil(coordinator.preview)
        XCTAssertNil(coordinator.previewLabel)
        XCTAssertEqual(coordinator.value.look.skin, .studio)
        XCTAssertEqual(coordinator.value.artworkFrame, .clean)
        XCTAssertEqual(coordinator.value.look.stageStyle, .standard)
        XCTAssertTrue(coordinator.value.oledPureBlackAccessibility)
        XCTAssertTrue(coordinator.value.meters)

        // Entitled audition commits immediately and supports Undo.
        coordinator.reconcile(true)
        coordinator.applyCollection(.anodizedSilver)
        XCTAssertNil(coordinator.preview)
        XCTAssertEqual(coordinator.saved.look.skin, .graphite)
        XCTAssertEqual(coordinator.saved.look.scheme, .light)
        XCTAssertEqual(coordinator.saved.look.accentSource, .preset(.prussianInk))
        XCTAssertEqual(coordinator.saved.artworkFrame, .jewelCase)
        XCTAssertEqual(coordinator.saved.look.artworkMatching, .subtleChromeWash)
        XCTAssertEqual(coordinator.saved.look.stageStyle, .editorialSplit)

        coordinator.undo()
        XCTAssertEqual(coordinator.saved.look.skin, .studio)
        XCTAssertEqual(coordinator.saved.artworkFrame, .clean)
        XCTAssertEqual(coordinator.saved.look.stageStyle, .standard)
    }

    @MainActor
    func testWaveG4FreeProfileDuplicationAndPlatformAccuratePaidFeatures() {
        // Subtle Tint is 100% free across iOS and iPadOS.
        let subtleProfile = StudioProfileDocument(
            name: "Subtle Free",
            sharedAppearance: StudioAppearancePreferences(
                skin: .paper,
                scheme: .light,
                accentSource: .preset(.vermilion),
                artworkMatching: .subtleChromeWash,
                stageStyle: .standard
            ),
            artworkFrame: .clean,
            widgetSkin: .highContrastOLED
        )
        XCTAssertTrue(subtleProfile.paidFeatures(for: .iOS).isEmpty)
        XCTAssertTrue(subtleProfile.paidFeatures(for: .iPadOS).isEmpty)

        // Frame-only (.jewelCase) and stageStyle-only (.vinylStage) profiles accurately report paid features.
        let jewelOnly = StudioProfileDocument(name: "CD Case", artworkFrame: .jewelCase)
        XCTAssertEqual(jewelOnly.paidFeatures(for: .iOS), [.artworkFrame])
        XCTAssertEqual(jewelOnly.paidFeatures(for: .iPadOS), [.artworkFrame])

        let vinylStageOnly = StudioProfileDocument(
            name: "Vinyl Stage",
            sharedAppearance: StudioAppearancePreferences(stageStyle: .vinylStage)
        )
        XCTAssertEqual(vinylStageOnly.paidFeatures(for: .iOS), [.stageStyle])
        XCTAssertEqual(vinylStageOnly.paidFeatures(for: .iPadOS), [.stageStyle])

        // iPhone-only paid override must require Studio Pass on iOS, while applying free on iPadOS.
        let iPhoneOnlyPaid = StudioProfileDocument(
            name: "Mixed Device",
            sharedAppearance: StudioAppearancePreferences(skin: .graphite, scheme: .dark, accentSource: .preset(.forest)),
            artworkFrame: .clean,
            widgetSkin: .standard,
            iPhoneOverride: StudioDeviceOverride(mobilePlayerSkin: .daylightPaper),
            iPadOverride: nil
        )
        XCTAssertTrue(iPhoneOnlyPaid.paidFeatures(for: .iOS).contains(.mobilePlayerStage))
        XCTAssertTrue(iPhoneOnlyPaid.paidFeatures(for: .iPadOS).isEmpty)

        let phoneCoord = MobileAppearanceCoordinator()
        phoneCoord.platformScope = .iOS
        phoneCoord.applyProfile(iPhoneOnlyPaid)
        XCTAssertNotNil(phoneCoord.preview)
        XCTAssertTrue(phoneCoord.isLockedPreview)

        let padCoord = MobileAppearanceCoordinator(MobileStudioSettings(savedProfiles: [iPhoneOnlyPaid]))
        padCoord.platformScope = .iPadOS
        padCoord.applyProfile(iPhoneOnlyPaid)
        XCTAssertNil(padCoord.preview)
        XCTAssertEqual(padCoord.saved.look.skin, .graphite)
        XCTAssertEqual(padCoord.saved.activeProfileID, iPhoneOnlyPaid.id)

        // Free Duplicate Profile works even on a premium profile without activating paid cosmetics or changing active selection.
        var seeded = MobileStudioSettings()
        let baseProfile = StudioProfileDocument(name: "Active Free")
        let premiumProfile = StudioProfileDocument(
            name: "Vinyl Room",
            sharedAppearance: StudioCollectionRecipe.recipe(for: .afterHoursVinyl).appliedAppearance(to: .default),
            artworkFrame: .recordSleeve
        )
        seeded.savedProfiles = [baseProfile, premiumProfile]
        seeded.activeProfileID = baseProfile.id

        let freeCoord = MobileAppearanceCoordinator(seeded)
        freeCoord.platformScope = .iOS

        let copy1 = freeCoord.duplicateProfile(id: premiumProfile.id, originDeviceID: "iphone-g4")
        XCTAssertNotNil(copy1)
        XCTAssertNotEqual(copy1?.id, premiumProfile.id)
        XCTAssertEqual(copy1?.name, "Vinyl Room Copy")
        XCTAssertEqual(copy1?.artworkFrame, .recordSleeve)
        XCTAssertEqual(copy1?.sharedAppearance.stageStyle, .vinylStage)
        XCTAssertEqual(freeCoord.saved.savedProfiles.first?.id, copy1?.id)
        XCTAssertEqual(freeCoord.saved.activeProfileID, baseProfile.id)
        XCTAssertNil(freeCoord.preview, "Duplicating a premium profile must stay free and never enter preview")
        XCTAssertEqual(freeCoord.value.look.skin, .studio)

        let copy2 = freeCoord.duplicateProfile(id: premiumProfile.id, originDeviceID: "iphone-g4")
        XCTAssertEqual(copy2?.name, "Vinyl Room Copy 2")
        XCTAssertEqual(freeCoord.saved.savedProfiles.count, 4)
    }

    @MainActor
    func testWaveG4NamedPracticeLoopsPersistenceAndQuarterSecondNudging() async throws {
        let db = try LibraryDatabase(inMemory: true)
        let source = LibrarySource(name: "Practice", rootPath: tempDir.path)
        try await db.upsertSource(source)

        let wavURL = tempDir.appendingPathComponent("practice_loop_5s.wav")
        _ = try writePhaseContinuousWAV(to: wavURL, sampleRate: 48_000, frameCount: 48_000 * 5)
        var track = makeTrack(url: wavURL, title: "Etude in C", durationSeconds: 5.0)
        track.sourceID = source.id
        try await db.upsertTrack(track)

        let controller = MobilePlaybackController(
            database: db,
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: tempDir,
            userDefaults: makeIsolatedUserDefaults(),
            enableSystemIntegration: false
        )
        defer { controller.stopPlayback() }

        await controller.play(tracks: [track], startingAt: 0)
        controller.pausePlayback()

        // Set A = 1.00, B = 2.00 and test ±0.25s nudges.
        controller.setABLoopStart(at: 1.00)
        controller.setABLoopEnd(at: 2.00)
        XCTAssertTrue(controller.isABLoopActive)
        XCTAssertTrue(controller.canNudgeLoopABackward)
        XCTAssertTrue(controller.canNudgeLoopAForward)
        XCTAssertTrue(controller.canNudgeLoopBBackward)
        XCTAssertTrue(controller.canNudgeLoopBForward)

        XCTAssertEqual(controller.nudgeLoopA(by: 0.25), 1.25)
        XCTAssertEqual(controller.abLoopStartSeconds ?? -1, 1.25, accuracy: 0.001)
        XCTAssertEqual(controller.nudgeLoopB(by: 0.25), 2.25)
        XCTAssertEqual(controller.abLoopEndSeconds ?? -1, 2.25, accuracy: 0.001)
        XCTAssertEqual(controller.nudgeLoopA(by: -0.25), 1.00)
        XCTAssertEqual(controller.nudgeLoopB(by: -0.25), 2.00)

        // Guard against swapping or shrinking to <= 0.25s.
        controller.setABLoopStart(at: 1.00)
        controller.setABLoopEnd(at: 1.50)
        XCTAssertFalse(controller.canNudgeLoopAForward)
        XCTAssertNil(controller.nudgeLoopA(by: 0.25))
        XCTAssertFalse(controller.canNudgeLoopBBackward)
        XCTAssertNil(controller.nudgeLoopB(by: -0.25))

        // Guard against negative A.
        controller.setABLoopStart(at: 0.10)
        XCTAssertFalse(controller.canNudgeLoopABackward)
        XCTAssertNil(controller.nudgeLoopA(by: -0.25))

        // Save default-named & custom-named loops to SQLite.
        controller.setABLoopStart(at: 1.00)
        controller.setABLoopEnd(at: 2.50)
        let firstSaved = await controller.saveCurrentPracticeLoop()
        XCTAssertEqual(firstSaved?.name, "Loop 01")

        controller.setABLoopStart(at: 2.75)
        controller.setABLoopEnd(at: 4.00)
        let secondSaved = await controller.saveCurrentPracticeLoop(name: "Bridge Entrance")
        XCTAssertEqual(secondSaved?.name, "Bridge Entrance")
        XCTAssertEqual(controller.currentTrackPracticeLoops.count, 2)

        // Clearing active loop preserves saved loops.
        controller.clearABLoop()
        XCTAssertNil(controller.abLoopStartSeconds)
        XCTAssertNil(controller.abLoopEndSeconds)
        XCTAssertEqual(controller.currentTrackPracticeLoops.count, 2)

        // Applying a saved loop sets both endpoints atomically and seeks to A.
        let bridge = try XCTUnwrap(controller.currentTrackPracticeLoops.first(where: { $0.name == "Bridge Entrance" }))
        controller.applyPracticeLoop(bridge)
        XCTAssertEqual(controller.abLoopStartSeconds ?? -1, 2.75, accuracy: 0.001)
        XCTAssertEqual(controller.abLoopEndSeconds ?? -1, 4.00, accuracy: 0.001)
        XCTAssertEqual(controller.currentTime, 2.75, accuracy: 0.05)

        // Rename & delete round-trip through SQLite.
        let renamed = await controller.renamePracticeLoop(id: bridge.id, name: "Guitar Solo")
        XCTAssertTrue(renamed)
        await controller.refreshPracticeLoopsForCurrentTrack()
        XCTAssertTrue(controller.currentTrackPracticeLoops.contains(where: { $0.id == bridge.id && $0.name == "Guitar Solo" }))

        await controller.deletePracticeLoop(id: bridge.id)
        await controller.refreshPracticeLoopsForCurrentTrack()
        XCTAssertEqual(controller.currentTrackPracticeLoops.count, 1)
        XCTAssertFalse(controller.currentTrackPracticeLoops.contains(where: { $0.id == bridge.id }))
    }
}
