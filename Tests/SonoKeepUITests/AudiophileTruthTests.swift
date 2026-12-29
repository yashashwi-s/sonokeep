import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

/// Checks that what the audio screens say matches what the app really does.
@MainActor
final class AudiophileTruthTests: XCTestCase {

    // MARK: - Helpers

    private func makeState() async throws -> (state: AppState, dir: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepTruth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(
            appDataDirectory: dir,
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        return (state, dir)
    }

    private func makeTrack(
        _ path: String,
        sampleRate: Int = 44_100,
        bitDepth: Int = 16,
        duration: Double = 200,
        cueStart: Double? = nil,
        title: String = "Track",
        album: String = "Album",
        number: Int? = nil,
        disc: Int? = nil,
        bpm: Int? = nil,
        key: String? = nil
    ) -> Track {
        Track(
            filePath: path,
            format: .flac,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            channels: 2,
            durationSeconds: duration,
            isLossless: true,
            cueStartSeconds: cueStart,
            title: title,
            artists: ["Artist"],
            album: album,
            albumArtists: ["Artist"],
            trackNumber: number,
            discNumber: disc,
            bpm: bpm,
            musicalKey: key
        )
    }

    // MARK: - AccurateRip

    func testAccurateRipTallyCountsEveryResultSeparately() {
        var tally = RipVerificationTally()
        tally.add(.accurate(confidence: 12))
        tally.add(.accurate(confidence: 3))
        tally.add(.mismatch(tracks: [2]))
        tally.add(.notInDatabase)
        tally.add(nil)
        XCTAssertEqual(tally.accurate, 2)
        XCTAssertEqual(tally.summary, "AccurateRip: 2 accurate, 1 mismatched, 1 not in database, 1 failed.")

        var offline = RipVerificationTally()
        offline.add(.localChecksumsOnly)
        XCTAssertEqual(offline.accurate, 0, "A local checksum is not a verified rip")
        XCTAssertTrue(offline.summary.contains("1 not checked online"))
    }

    func testAccurateRipCandidatesAreCDQualityOneDiscEachAndSkipDiscImages() {
        let tracks = [
            makeTrack("/m/box/1-01.flac", album: "Box", number: 1, disc: 1),
            makeTrack("/m/box/1-02.flac", album: "Box", number: 2, disc: 1),
            makeTrack("/m/box/2-01.flac", album: "Box", number: 1, disc: 2),
            makeTrack("/m/single/01.flac", album: "Single", number: 1),
            makeTrack("/m/deep/01.flac", bitDepth: 24, album: "Deep", number: 1),
            makeTrack("/m/image/disc.flac", cueStart: 0, album: "Image", number: 1),
            makeTrack("/m/image/disc.flac", cueStart: 200, album: "Image", number: 2)
        ]
        let scan = RipVerificationTabView.scanLosslessAlbumCandidates(from: tracks)
        XCTAssertEqual(scan.albums.map(\.album), ["Box", "Box", "Single"])
        XCTAssertEqual(scan.albums.map(\.discNumber), [1, 2, nil])
        XCTAssertEqual(scan.albums.map(\.trackURLs.count), [2, 1, 1])
        XCTAssertEqual(Set(scan.albums.map(\.id)).count, 3, "Each disc needs its own row identity")
        XCTAssertEqual(scan.skippedDiscImageCount, 1)
    }

    func testRipLogWithUncheckedTracksDoesNotReadAsFullyAccurate() {
        func log(_ states: [RipLogTrackAccurateRipState]) -> ParsedRipLog {
            ParsedRipLog(
                tool: .eac,
                tracks: states.enumerated().map { RipLogTrackEntry(trackNumber: $0.offset + 1, accurateRipState: $0.element) },
                outcome: .accurate(confidence: 5),
                hasNoErrorsFooter: true
            )
        }
        XCTAssertEqual(
            RipVerificationPresentation.partialLogText(for: log([.accurate(confidence: 5, version: 2), .notInDatabase])),
            "1 of 2 tracks accurate"
        )
        XCTAssertNil(RipVerificationPresentation.partialLogText(for: log([.accurate(confidence: 5, version: 2)])))
    }

    // MARK: - Vault Ledger

    func testVaultScanStartsWithTheLeastRecentlyCheckedTracks() {
        let tracks = (1...4).map { makeTrack("/m/\($0).flac") }
        let old = VaultLedgerEntry(trackID: tracks[0].id, filePath: tracks[0].filePath, verifiedAt: Date(timeIntervalSince1970: 100))
        let recent = VaultLedgerEntry(trackID: tracks[1].id, filePath: tracks[1].filePath, verifiedAt: Date(timeIntervalSince1970: 900))
        let batch = AppState.vaultScanBatch(from: tracks, previousChecks: [recent, old], limit: 3)
        XCTAssertEqual(batch.map(\.id), [tracks[2].id, tracks[3].id, tracks[0].id])
    }

    func testVaultComparisonIgnoresTagEditsAndReportsChangedAudio() throws {
        let good = VaultLedgerEntry(
            trackID: UUID(), filePath: "/m/a.flac", sha256Hex: "file1", decodedPCMSHA256: "pcm1", status: .verified
        )
        func compare(path: String = "/m/a.flac", file: String?, pcm: String?) -> VaultVerificationStatus? {
            AppState.compareWithLastGoodCheck(filePath: path, fileSHA256: file, decodedPCMSHA256: pcm, lastGood: good)?.status
        }
        XCTAssertEqual(compare(file: "file1", pcm: "pcm1"), .verified)
        XCTAssertEqual(compare(file: "file2", pcm: "pcm1"), .verified, "Editing tags does not change the audio")
        XCTAssertEqual(compare(file: "file2", pcm: "pcm2"), .mismatch)
        XCTAssertEqual(compare(file: "file2", pcm: nil), .mismatch)
        XCTAssertNil(compare(path: "/m/other.flac", file: "file2", pcm: "pcm2"), "Another file is a first check")
        XCTAssertNil(AppState.compareWithLastGoodCheck(
            filePath: "/m/a.flac", fileSHA256: "file1", decodedPCMSHA256: "pcm1", lastGood: nil
        ))
    }

    func testVaultScanFlagsReplacedAudioUntilAccepted() async throws {
        let (state, dir) = try await makeState()
        let url = dir.appendingPathComponent("tone.wav")
        try TestFixtures.buildRawWAVData(sampleRate: 44_100, frameCount: 22_050, sineHz: 440).write(to: url)
        let track = Track(
            filePath: url.path, format: .wav, sampleRate: 44_100, bitDepth: 16, channels: 2,
            durationSeconds: 0.5, isLossless: true, title: "Tone"
        )

        let first = await state.runVaultIntegrityScan(tracks: [track], limit: 1)
        XCTAssertEqual(first.first?.status, .verified, first.first?.detail ?? "no entry")

        try TestFixtures.buildRawWAVData(sampleRate: 44_100, frameCount: 22_050, sineHz: 880).write(to: url)
        for _ in 0..<2 {
            let changed = await state.runVaultIntegrityScan(tracks: [track], limit: 1)
            let entry = try XCTUnwrap(changed.first)
            XCTAssertEqual(entry.status, .mismatch, "A second check must not quietly clear the warning")
            XCTAssertTrue(AppState.isVaultChange(entry))
        }
        XCTAssertEqual(state.vaultLedgerEntries.count, 1, "The ledger lists tracks, not every past check")

        _ = await state.runVaultIntegrityScan(tracks: [track], limit: 1, acceptingCurrentFiles: true)
        let after = await state.runVaultIntegrityScan(tracks: [track], limit: 1)
        XCTAssertEqual(after.first?.status, .verified)
    }

    // MARK: - Blind Test

    func testBlindTestBlocksSkippingAndIsNotSetByEditionCompare() async throws {
        let (state, _) = try await makeState()
        let tracks = [makeTrack("/m/1.flac"), makeTrack("/m/2.flac")]
        let map = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        state.queueManager.replaceQueue(tracks.map(\.id), startAt: 0, tracksByID: map)

        state.isABXBlindSessionActive = true
        XCTAssertTrue(state.isBlindTestRunning)
        await state.nextTrack()
        XCTAssertEqual(state.queueManager.currentTrackID, tracks[0].id, "Skipping would end the test")
        XCTAssertEqual(state.toast?.title, "Blind Test Running")

        state.editionCompareState.isAuditioning = true
        XCTAssertFalse(state.isBlindTestRunning, "Edition Compare names what it plays")
        state.editionCompareState.isAuditioning = false
        state.isABXBlindSessionActive = false
    }

    func testABXStartPointIsSharedAndRateChangesAreDisclosed() {
        let a = makeTrack("/m/a.flac", duration: 200)
        let b = makeTrack("/m/b.flac", duration: 200)
        // The first 3 s of A do not exist in B, so both must start at 3 s of A.
        let late = ABXSessionConfig(trackA: a, trackB: b, alignmentOffsetSeconds: -3)
        XCTAssertEqual(late.sharedStartInA(requested: 0), 3, accuracy: 1e-9)
        XCTAssertEqual(late.sharedStartInA(requested: 60), 60, accuracy: 1e-9)
        // B runs out at 195 s of A, so a later request goes back to the start.
        let early = ABXSessionConfig(trackA: a, trackB: b, alignmentOffsetSeconds: 5)
        XCTAssertEqual(early.sharedStartInA(requested: 195), 0, accuracy: 1e-9)

        XCTAssertNil(ABXComparatorView.formatSwitchWarning(early))
        let hiRes = makeTrack("/m/c.flac", sampleRate: 96_000)
        XCTAssertNotNil(ABXComparatorView.formatSwitchWarning(ABXSessionConfig(trackA: a, trackB: hiRes)))
    }

    // MARK: - Settings

    func testAlbumSessionSavesTheListenersOwnCrossfadeAndSkipSilence() async throws {
        let (state, _) = try await makeState()
        state.preferences.crossfadeSeconds = 0
        state.preferences.transitionIntelligence.skipSilenceEnabled = false
        state.activeAlbumSessionSavedCrossfadeSeconds = 6
        state.activeAlbumSessionTracker = AlbumSessionTracker(
            albumKey: "album",
            plan: AlbumSessionPlanner.plan(tracks: [makeTrack("/m/1.flac")], medium: .vinylLP12),
            startedAt: Date(),
            previousPlaybackState: AlbumSessionPlaybackState(
                shuffleEnabled: false, crossfadeEnabled: true, skipSilenceEnabled: true, repeatMode: "off"
            )
        )
        let saved = state.makeDiskSafePreferences(state.preferences)
        XCTAssertEqual(saved.crossfadeSeconds, 6, accuracy: 1e-9)
        XCTAssertTrue(saved.transitionIntelligence.skipSilenceEnabled)
        XCTAssertEqual(state.preferences.crossfadeSeconds, 0, accuracy: 1e-9, "The running session stays gapless")
        state.activeAlbumSessionTracker = nil
    }

    func testPickingAPresetChangesTheRuleThatIsPlaying() async throws {
        let (state, _) = try await makeState()
        func preset(_ id: String) -> EQPreset {
            EQPreset(id: id, name: id, preampDb: 0, graphicGainsDb: Array(repeating: 0, count: 10), isBuiltIn: false)
        }
        state.saveEQPreset(preset("truth-genre"))
        state.saveEQPreset(preset("truth-manual"))
        state.setManualFallbackEQ(presetID: "truth-manual", enabled: true)
        state.addGenreEQRule(genreName: "Jazz", presetID: "truth-genre")
        state.currentTrack = Track(filePath: "/m/jazz.flac", format: .flac, title: "Blue", genres: ["Jazz"])
        state.recomputeAutoEQRouting()
        XCTAssertEqual(state.activeAutoEQRoute.effectivePresetID, "truth-genre")

        state.saveEQPreset(preset("truth-new"))
        XCTAssertEqual(state.activeAutoEQRoute.effectivePresetID, "truth-new", "The chosen preset must be the one you hear")
        XCTAssertEqual(state.preferences.autoEQRouting.manualFallbackPresetID, "truth-manual")
    }

    func testOutputSilencedByMacOSIsNamedOnceAndAgainWhenPicked() async throws {
        let (state, _) = try await makeState()
        let speakers = AudioDeviceInfo(deviceID: 0, uid: "speakers", name: "MacBook Speakers", transportType: .builtIn)
        state.activeOutputDevice = speakers
        state.systemOutputSilence = .muted
        state.warnIfOutputIsSilent()
        XCTAssertNil(state.toast, "Nothing is playing, so nothing is missing")

        state.playbackStatus = .playing
        state.warnIfOutputIsSilent()
        XCTAssertEqual(state.toast?.title, "“MacBook Speakers” is muted in macOS")
        XCTAssertEqual(state.toast?.actionTitle, "Unmute")

        state.toast = nil
        state.warnIfOutputIsSilent()
        XCTAssertNil(state.toast, "Every pause and resume would repeat it")
        state.playbackStatus = .stopped
    }

    func testRadioPlaysOnThePickedOutput() async throws {
        let (state, _) = try await makeState()
        let devices = state.playbackEngine.deviceManager.enumerateOutputDevices()
        guard let device = devices.first(where: { !$0.isDefault }) ?? devices.first else {
            throw XCTSkip("This Mac has no audio output")
        }
        XCTAssertNil(state.internetRadioPlayer.outputDeviceUID, "Follows the Mac until an output is picked")
        state.selectOutputDevice(device)
        XCTAssertEqual(state.internetRadioPlayer.outputDeviceUID, device.uid)
    }

    func testHearingDoseCountsTheWholeLoudnessOfATrack() async throws {
        let (state, _) = try await makeState()
        state.setFineDigitalTrimDb(0)
        state.volume = 1.0
        var track = makeTrack("/m/a.flac")
        track.replayGainTrackDb = -4 // -14 LUFS, the loudness the Reference Level stands for
        state.currentTrack = track
        XCTAssertEqual(state.hearingDoseLevelDb, state.nightContourSettings.referenceSPLdB, accuracy: 0.01)
        track.replayGainTrackDb = -10 // 6 dB louder
        state.currentTrack = track
        XCTAssertEqual(state.hearingDoseLevelDb, state.nightContourSettings.referenceSPLdB + 6, accuracy: 0.01)
        track.channels = 6 // measured on all channels, and the mix of them to stereo is 7.7 dB quieter
        state.currentTrack = track
        XCTAssertEqual(state.hearingDoseLevelDb, state.nightContourSettings.referenceSPLdB + 6 - 7.655, accuracy: 0.01)
    }

    func testBitPerfectTextSaysWhenExclusiveModeIsMissing() {
        var settings = PerDeviceAudioSettings(deviceUID: "dac")
        settings.bitPerfectEnabled = true
        let dac = AudioDeviceInfo(deviceID: 0, uid: "dac", name: "DAC", transportType: .usb, supportsHogMode: true)
        XCTAssertTrue(AudioOutputWording.bitPerfect(device: dac, settings: settings).contains("Works together with Exclusive Mode"))
        settings.exclusiveModeEnabled = true
        XCTAssertTrue(AudioOutputWording.bitPerfect(device: dac, settings: settings).contains("unchanged"))
        let speakers = AudioDeviceInfo(deviceID: 0, uid: "s", name: "Speakers", transportType: .builtIn, supportsHogMode: false)
        XCTAssertTrue(AudioOutputWording.bitPerfect(device: speakers, settings: settings).contains("no Exclusive Mode"))
    }

    func testHearingLevelFollowsVolumeWhileNightContourIsOff() async throws {
        let (state, _) = try await makeState()
        state.nightContourSettings.isEnabled = false
        state.setFineDigitalTrimDb(0)
        state.volume = 1.0
        let loud = state.liveNightContourSettings.estimatedSPLdB
        state.volume = 0.5
        let quiet = state.liveNightContourSettings.estimatedSPLdB
        XCTAssertEqual(loud - quiet, 30, accuracy: 0.1)
        state.volume = 1.0
    }

    func testToneConsoleResetReturnsToThePreampFromBefore() {
        func base(current: Double, tone: Bool, other: Bool, pair: [Double]?) -> Double {
            AppState.preampBeforeToneConsole(
                currentPreampDb: current, hasToneBands: tone, hasOtherBands: other, rememberedPair: pair
            )
        }
        XCTAssertEqual(base(current: -2, tone: false, other: true, pair: nil), -2)
        XCTAssertEqual(base(current: -6, tone: true, other: true, pair: [-2, -6]), -2)
        XCTAssertEqual(base(current: -4, tone: true, other: true, pair: [-2, -6]), -4, "A preamp set by hand stays")
        XCTAssertEqual(base(current: -6, tone: true, other: false, pair: nil), 0)
    }

    /// The Tone Console promises that its boosts do not distort, but only counted its own: on top of Bass Boost it even raised
    /// the level from -7.2 to -6 dB. Reference: scipy, the highest point of both curves together.
    func testToneConsoleLeavesRoomForTheOwnEqualizerToo() throws {
        let tone = ToneConsoleSettings(isEnabled: true, subBass: 10)
        let toneBands = ToneConsoleMapper.parametricBands(for: tone)
        let toneAlone = ToneConsoleMapper.recommendedPreampDb(for: tone)
        func preamp(_ base: Double, _ graphic: [Double], _ bands: [EQBand]) -> Double {
            AppState.preampWithToneConsole(
                basePreampDb: base, tonePreampDb: toneAlone, graphicGainsDb: graphic, otherBands: bands, toneBands: toneBands
            )
        }
        let flat = [Double](repeating: 0, count: 10)
        XCTAssertEqual(preamp(0, flat, []), toneAlone, accuracy: 1e-9)
        let bass = try XCTUnwrap(EQPreset.builtIns.first { $0.id == "bass_boost" })
        XCTAssertEqual(preamp(bass.preampDb, bass.graphicGainsDb, []), -12.5, accuracy: 0.01)
        let own = [EQBand(frequencyHz: 40, gainDb: 6, q: 0.7, filterType: .peaking)]
        XCTAssertEqual(preamp(-6, flat, own), -11.0, accuracy: 0.01)
        XCTAssertEqual(preamp(-20, flat, own), -20, accuracy: 0.01, "A lower level set by hand stays")
    }

    func testPrivateListeningExplainsProtectedOutput() async throws {
        let (state, _) = try await makeState()
        state.playbackEngine.setDoPActiveForTesting(true)
        defer { state.playbackEngine.setDoPActiveForTesting(false) }
        do {
            _ = try await state.privateListen.acquire(state, owner: UUID())
            XCTFail("Private listening cannot run on a protected output")
        } catch MusicWorkspaceError.protectedOutput {}
    }

    // MARK: - Measurements

    func testWeakKeyMeasurementNeverReplacesTheTag() throws {
        let tagged = makeTrack("/m/a.flac", bpm: 120, key: "8A")
        let untagged = makeTrack("/m/b.flac")
        let measuredKey = try XCTUnwrap(HarmonicKey.parse("3B"))
        func analysis(_ confidence: Double) -> TrackHarmonicAnalysis {
            TrackHarmonicAnalysis(
                trackID: tagged.id, key: measuredKey, confidence: confidence, bpm: 90, bpmConfidence: confidence
            )
        }
        let weak = AppState.effectiveHarmonics(for: tagged, analysis: analysis(0.2))
        XCTAssertEqual(weak.key, HarmonicKey.parse("8A"))
        XCTAssertTrue(weak.isKeyFromTag)
        XCTAssertEqual(weak.bpm, 120)

        let strong = AppState.effectiveHarmonics(for: tagged, analysis: analysis(0.8))
        XCTAssertEqual(strong.key, measuredKey)
        XCTAssertFalse(strong.isKeyFromTag)
        XCTAssertEqual(strong.bpm, 90)

        XCTAssertEqual(AppState.effectiveHarmonics(for: untagged, analysis: analysis(0.2)).key, measuredKey)
    }

    /// Drum patterns above 160 BPM measure as half their tempo, and nothing in the measurement tells the two apart.
    func testTagSettlesHalfAndDoubleTempo() {
        func shown(tag: Int?, measured: Double) -> Double? {
            let track = makeTrack("/m/tempo.flac", bpm: tag)
            let analysis = TrackHarmonicAnalysis(
                trackID: track.id, key: nil, confidence: 0, bpm: measured, bpmConfidence: 0.8
            )
            return AppState.effectiveHarmonics(for: track, analysis: analysis).bpm
        }
        XCTAssertEqual(shown(tag: 174, measured: 87.1), 174)
        XCTAssertEqual(shown(tag: 170, measured: 84), 170)
        XCTAssertEqual(shown(tag: 76, measured: 152.4), 76)
        XCTAssertEqual(shown(tag: 128, measured: 127.4), 127.4, "Both agree: the measurement is finer")
        XCTAssertEqual(shown(tag: 140, measured: 93), 93, "Neither half nor double")
        XCTAssertEqual(shown(tag: nil, measured: 87), 87)
    }

    func testSpectrogramMapsPictureToRealTrackTime() {
        let map = SpectrogramTimeMap(excerpts: [10...12, 50...52], durationSeconds: 100)
        XCTAssertEqual(map.seconds(atXFraction: 0.25), 11, accuracy: 1e-9)
        XCTAssertEqual(map.seconds(atXFraction: 0.75), 51, accuracy: 1e-9)
        let inside = map.position(atSeconds: 51)
        XCTAssertEqual(inside.xFraction, 0.75, accuracy: 1e-9)
        XCTAssertTrue(inside.isInsideExcerpt)
        let between = map.position(atSeconds: 30)
        XCTAssertEqual(between.xFraction, 0.5, accuracy: 1e-9)
        XCTAssertFalse(between.isInsideExcerpt)
        XCTAssertTrue(map.caption.contains("2 short excerpts"))

        let whole = SpectrogramTimeMap(excerpts: [], durationSeconds: 100)
        XCTAssertEqual(whole.seconds(atXFraction: 0.5), 50, accuracy: 1e-9)
        XCTAssertTrue(whole.caption.contains("whole track"))
    }

    func testSpectralBadgesNeverClaimProof() {
        for verdict in SpectralVerdict.allCases {
            let label = SKIntegrityLabel(verdict: verdict, sampleRateHz: 96_000, cutoffHz: 21_000, confidence: 0.99)
            for text in [label.displayText, label.helpText] {
                XCTAssertFalse(text.lowercased().contains("verified"), "\(verdict): \(text)")
            }
        }
        XCTAssertEqual(SKIntegrityLabel(verdict: .upsampled44to48).displayText, "UPSAMPLED?")
    }

    func testExportedEQSoundsTheSameWhenImported() async throws {
        let (state, _) = try await makeState()
        let equalizer = state.playbackEngine.equalizer
        equalizer.isEnabled = true
        equalizer.preampDb = -5
        equalizer.graphicGainsDb = [5, 4, 2, 0, -1, -2, 0, 2, 3.5, 4]
        equalizer.parametricBands = [
            EQBand(frequencyHz: 105, gainDb: 3.5, q: 0.71, filterType: .lowShelf, isEnabled: true),
            EQBand(frequencyHz: 7_450, gainDb: -4, q: 6, filterType: .peaking, isEnabled: true)
        ]
        let frequencies = stride(from: 20.0, through: 20_000.0, by: 45).map { $0 }
        let before = frequencies.map { equalizer.combinedMagnitudeResponseDb(atFrequencyHz: $0) }

        let text = state.exportActiveEQAsEqualizerAPOText()
        equalizer.graphicGainsDb = Array(repeating: 0, count: 10)
        equalizer.parametricBands = []
        equalizer.preampDb = 0
        _ = state.importEqualizerAPOText(text)

        for (index, frequency) in frequencies.enumerated() {
            XCTAssertEqual(
                equalizer.combinedMagnitudeResponseDb(atFrequencyHz: frequency), before[index],
                accuracy: 0.05, "\(frequency) Hz"
            )
        }
        XCTAssertEqual(equalizer.preampDb, -5, accuracy: 0.01)
    }
}
