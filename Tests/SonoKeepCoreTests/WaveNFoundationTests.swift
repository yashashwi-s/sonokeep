import Foundation
import SQLite3
import XCTest
@testable import SonoKeepCore

final class WaveNFoundationTests: XCTestCase {

    // MARK: - Helpers

    private func makeTrack(
        id: UUID = UUID(),
        title: String,
        artist: String = "Miles Davis",
        album: String = "Kind of Blue",
        year: Int? = 1959,
        durationSeconds: Double = 240.0,
        fileSize: Int64 = 25_000_000,
        dateAdded: Date = Date(),
        lastPlayed: Date? = nil,
        skipCount: Int = 0,
        isLossless: Bool = true,
        cueSheetPath: String? = nil,
        cueTrackNumber: Int? = nil
    ) -> Track {
        Track(
            id: id,
            filePath: "/Music/\(artist)/\(album)/\(title).flac",
            fileSize: fileSize,
            dateAdded: dateAdded,
            format: .flac,
            codecName: "FLAC",
            sampleRate: 44_100,
            bitDepth: 16,
            channels: 2,
            bitrateKbps: 900,
            durationSeconds: durationSeconds,
            isLossless: isLossless,
            cueSheetPath: cueSheetPath,
            cueTrackNumber: cueTrackNumber,
            title: title,
            artists: [artist],
            album: album,
            albumArtists: [artist],
            genres: ["Jazz"],
            year: year,
            skipCount: skipCount,
            lastPlayed: lastPlayed
        )
    }

    // MARK: - 1. EQFilterType & EQPlotGeometry (Notch / Band-Pass / All-Pass)

    func testEQPlotGeometryNotchBandPassAllPassResponses() {
        XCTAssertFalse(EQPlotGeometry.supportsGainAdjustment(.notch))
        XCTAssertFalse(EQPlotGeometry.supportsGainAdjustment(.bandPass))
        XCTAssertFalse(EQPlotGeometry.supportsGainAdjustment(.allPass))
        XCTAssertTrue(EQPlotGeometry.supportsGainAdjustment(.peaking))
        XCTAssertTrue(EQPlotGeometry.supportsGainAdjustment(.lowShelf))
        XCTAssertTrue(EQPlotGeometry.supportsGainAdjustment(.highShelf))

        let sr = 48_000.0
        let fc = 1_000.0

        // Notch: 0 dB passband far from fc, deep rejection null at fc
        let notchBand = EQBand(frequencyHz: fc, gainDb: 0.0, q: 4.0, filterType: .notch, isEnabled: true)
        let notchAtDC = EQPlotGeometry.magnitudeDB(for: notchBand, at: 40.0, sampleRate: sr)
        let notchAtFc = EQPlotGeometry.magnitudeDB(for: notchBand, at: fc, sampleRate: sr)
        let notchAtHigh = EQPlotGeometry.magnitudeDB(for: notchBand, at: 15_000.0, sampleRate: sr)
        XCTAssertEqual(notchAtDC, 0.0, accuracy: 0.05)
        XCTAssertLessThan(notchAtFc, -40.0)
        XCTAssertEqual(notchAtHigh, 0.0, accuracy: 0.05)

        // Band-pass (constant 0 dB peak): exact 0.0 dB at fc, rolls off ~6 dB/oct far from fc
        let bpBand = EQBand(frequencyHz: fc, gainDb: 0.0, q: 1.0, filterType: .bandPass, isEnabled: true)
        let bpAtFc = EQPlotGeometry.magnitudeDB(for: bpBand, at: fc, sampleRate: sr)
        let bpAt125 = EQPlotGeometry.magnitudeDB(for: bpBand, at: 125.0, sampleRate: sr)
        let bpAt250 = EQPlotGeometry.magnitudeDB(for: bpBand, at: 250.0, sampleRate: sr)
        let bpAt4000 = EQPlotGeometry.magnitudeDB(for: bpBand, at: 4_000.0, sampleRate: sr)
        let bpAt8000 = EQPlotGeometry.magnitudeDB(for: bpBand, at: 8_000.0, sampleRate: sr)
        XCTAssertEqual(bpAtFc, 0.0, accuracy: 1e-6)
        XCTAssertEqual(bpAt250 - bpAt125, 6.0, accuracy: 0.5, "Band-pass low skirt should rise ~6 dB/octave")
        XCTAssertLessThan(bpAt8000, bpAt4000 - 4.5, "Band-pass high skirt should roll off above fc")

        // All-pass: flat 0.0 dB magnitude across all frequencies
        let apBand = EQBand(frequencyHz: fc, gainDb: 0.0, q: 2.0, filterType: .allPass, isEnabled: true)
        for freq in [20.0, 100.0, 1_000.0, 5_000.0, 18_000.0] {
            XCTAssertEqual(EQPlotGeometry.magnitudeDB(for: apBand, at: freq, sampleRate: sr), 0.0, accuracy: 1e-9)
        }

        // Disabled band contributes 0 dB
        let disabledNotch = EQBand(frequencyHz: fc, gainDb: 0.0, q: 4.0, filterType: .notch, isEnabled: false)
        XCTAssertEqual(EQPlotGeometry.magnitudeDB(for: disabledNotch, at: fc, sampleRate: sr), 0.0, accuracy: 1e-9)
    }

    // MARK: - 2. Smart Playlist `.playlist` Membership & Cycle Detection

    func testSmartPlaylistMembershipAndCycleBreaking() {
        let t1 = makeTrack(title: "So What")
        let t2 = makeTrack(title: "Freddie Freeloader")
        let t3 = makeTrack(title: "Blue in Green")
        let allTracks = [t1, t2, t3]

        let favoritesID = UUID()
        let manualFavorites = ManualPlaylist(
            id: favoritesID,
            name: "Late Night Jazz",
            trackIDs: [t1.id, t3.id]
        )

        let evaluator = SmartPlaylistEvaluator()

        // Match manual playlist by UUID (.equals)
        let byUUID = SmartPlaylist(
            name: "In Favorites By UUID",
            rootGroup: SmartRuleGroup(matchMode: .all, children: [
                .predicate(SmartRulePredicate(field: .playlist, op: .equals, value: favoritesID.uuidString))
            ]),
            sortBy: .title,
            sortAscending: true
        )
        let uuidResult = evaluator.evaluate(byUUID, tracks: allTracks, manualPlaylists: [manualFavorites])
        XCTAssertEqual(Set(uuidResult.map(\.id)), Set([t1.id, t3.id]))

        // Match manual playlist by name (.notEquals and .contains)
        let excludedByName = SmartPlaylist(
            name: "Not In Late Night Jazz",
            rootGroup: SmartRuleGroup(matchMode: .all, children: [
                .predicate(SmartRulePredicate(field: .playlist, op: .notEquals, value: "Late Night Jazz"))
            ])
        )
        let exclResult = evaluator.evaluate(excludedByName, tracks: allTracks, manualPlaylists: [manualFavorites])
        XCTAssertEqual(exclResult.map(\.id), [t2.id])

        let containsName = SmartPlaylist(
            name: "Contains Night",
            rootGroup: SmartRuleGroup(matchMode: .all, children: [
                .predicate(SmartRulePredicate(field: .playlist, op: .contains, value: "night"))
            ])
        )
        let containsResult = evaluator.evaluate(containsName, tracks: allTracks, manualPlaylists: [manualFavorites])
        XCTAssertEqual(Set(containsResult.map(\.id)), Set([t1.id, t3.id]))

        // Nested smart playlist membership (Smart B references Smart A)
        let smartA = SmartPlaylist(
            name: "Smart Base",
            rootGroup: SmartRuleGroup(matchMode: .all, children: [
                .predicate(SmartRulePredicate(field: .title, op: .contains, value: "Blue"))
            ])
        )
        let smartB = SmartPlaylist(
            name: "Smart Child",
            rootGroup: SmartRuleGroup(matchMode: .all, children: [
                .predicate(SmartRulePredicate(field: .playlist, op: .equals, value: smartA.name))
            ])
        )
        let nestedResult = evaluator.evaluate(
            smartB,
            tracks: allTracks,
            manualPlaylists: [manualFavorites],
            smartPlaylists: [smartA, smartB]
        )
        XCTAssertEqual(nestedResult.map(\.id), [t3.id])

        // Direct self-cycle (SelfRef -> SelfRef) terminates safely with empty set
        let selfRefID = UUID()
        let selfRef = SmartPlaylist(
            id: selfRefID,
            name: "Self Cycle",
            rootGroup: SmartRuleGroup(matchMode: .all, children: [
                .predicate(SmartRulePredicate(field: .playlist, op: .equals, value: selfRefID.uuidString))
            ])
        )
        let selfResult = evaluator.evaluate(selfRef, tracks: allTracks, smartPlaylists: [selfRef])
        XCTAssertTrue(selfResult.isEmpty)

        // Mutual cycle (CycleA -> CycleB -> CycleA) terminates safely without stack overflow
        let cycleAID = UUID()
        let cycleBID = UUID()
        let cycleA = SmartPlaylist(
            id: cycleAID,
            name: "Cycle A",
            rootGroup: SmartRuleGroup(matchMode: .all, children: [
                .predicate(SmartRulePredicate(field: .playlist, op: .equals, value: cycleBID.uuidString))
            ])
        )
        let cycleB = SmartPlaylist(
            id: cycleBID,
            name: "Cycle B",
            rootGroup: SmartRuleGroup(matchMode: .all, children: [
                .predicate(SmartRulePredicate(field: .playlist, op: .equals, value: cycleAID.uuidString))
            ])
        )
        let mutualResult = evaluator.evaluate(cycleA, tracks: allTracks, smartPlaylists: [cycleA, cycleB])
        XCTAssertTrue(mutualResult.isEmpty)
        XCTAssertTrue(SmartRuleField.playlist.requiresInMemoryEvaluation)
    }

    // MARK: - 3. SearchQueryParser Relative Dates & Play-State Filters

    func testSearchQueryParserRelativeDateAndPlayStateFilters() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)

        let recentTrack = makeTrack(
            title: "Fresh Addition",
            dateAdded: now.addingTimeInterval(-6 * 3_600),        // 6 hours ago
            lastPlayed: now.addingTimeInterval(-2 * 86_400),      // 2 days ago
            skipCount: 0,
            cueSheetPath: "/Music/Album.cue",
            cueTrackNumber: 1
        )
        let midTrack = makeTrack(
            title: "Week Old",
            dateAdded: now.addingTimeInterval(-5 * 86_400),       // 5 days ago
            lastPlayed: nil,                                       // never played
            skipCount: 3,
            cueSheetPath: nil
        )
        let archiveTrack = makeTrack(
            title: "Archive Gem",
            dateAdded: now.addingTimeInterval(-60 * 86_400),      // 60 days ago
            lastPlayed: now.addingTimeInterval(-120 * 86_400),    // 120 days ago
            skipCount: 0,
            cueSheetPath: nil
        )

        // added:<24h
        let qAdded24h = SearchQueryParser.parse("added:<24h")
        XCTAssertTrue(qAdded24h.matches(track: recentTrack, referenceDate: now))
        XCTAssertFalse(qAdded24h.matches(track: midTrack, referenceDate: now))
        XCTAssertFalse(qAdded24h.matches(track: archiveTrack, referenceDate: now))

        // added:<7d
        let qAdded7d = SearchQueryParser.parse("added:<7d")
        XCTAssertTrue(qAdded7d.matches(track: recentTrack, referenceDate: now))
        XCTAssertTrue(qAdded7d.matches(track: midTrack, referenceDate: now))
        XCTAssertFalse(qAdded7d.matches(track: archiveTrack, referenceDate: now))

        // added:>30d
        let qAdded30d = SearchQueryParser.parse("added:>30d")
        XCTAssertFalse(qAdded30d.matches(track: recentTrack, referenceDate: now))
        XCTAssertFalse(qAdded30d.matches(track: midTrack, referenceDate: now))
        XCTAssertTrue(qAdded30d.matches(track: archiveTrack, referenceDate: now))

        // played:<7d, played:>90d, played:never
        let qPlayed7d = SearchQueryParser.parse("played:<7d")
        XCTAssertTrue(qPlayed7d.matches(track: recentTrack, referenceDate: now))
        XCTAssertFalse(qPlayed7d.matches(track: midTrack, referenceDate: now))
        XCTAssertFalse(qPlayed7d.matches(track: archiveTrack, referenceDate: now))

        let qPlayed90d = SearchQueryParser.parse("played:>90d")
        XCTAssertFalse(qPlayed90d.matches(track: recentTrack, referenceDate: now))
        XCTAssertFalse(qPlayed90d.matches(track: midTrack, referenceDate: now))
        XCTAssertTrue(qPlayed90d.matches(track: archiveTrack, referenceDate: now))

        let qPlayedNever = SearchQueryParser.parse("played:never")
        XCTAssertFalse(qPlayedNever.matches(track: recentTrack, referenceDate: now))
        XCTAssertTrue(qPlayedNever.matches(track: midTrack, referenceDate: now))
        XCTAssertFalse(qPlayedNever.matches(track: archiveTrack, referenceDate: now))

        // skipped:>0 and skipped:0
        let qSkippedPos = SearchQueryParser.parse("skipped:>0")
        XCTAssertFalse(qSkippedPos.matches(track: recentTrack, referenceDate: now))
        XCTAssertTrue(qSkippedPos.matches(track: midTrack, referenceDate: now))

        let qSkippedZero = SearchQueryParser.parse("skipped:0")
        XCTAssertTrue(qSkippedZero.matches(track: recentTrack, referenceDate: now))
        XCTAssertFalse(qSkippedZero.matches(track: midTrack, referenceDate: now))

        // cue:yes / cue:no
        let qCueYes = SearchQueryParser.parse("cue:yes")
        XCTAssertTrue(qCueYes.matches(track: recentTrack, referenceDate: now))
        XCTAssertFalse(qCueYes.matches(track: midTrack, referenceDate: now))

        let qCueNo = SearchQueryParser.parse("cue:no")
        XCTAssertFalse(qCueNo.matches(track: recentTrack, referenceDate: now))
        XCTAssertTrue(qCueNo.matches(track: midTrack, referenceDate: now))

        // Backward compatibility with existing classic queries
        let qClassic = SearchQueryParser.parse("artist:\"Miles Davis\" year:1959 lossless:true")
        XCTAssertTrue(qClassic.matches(track: recentTrack, referenceDate: now))
    }

    // MARK: - 4. NightContourSettings & HearingDoseMath

    func testNightContourFlatAtReferenceAndBoostsAtLowVolume() {
        // Disabled -> exact 0.0 dB even at low volume
        let disabled = NightContourSettings(isEnabled: false, referenceSPLdB: 78.0, listeningVolumeLinear: 0.1)
        XCTAssertEqual(disabled.computedBassBoostDb, 0.0, accuracy: 1e-12)
        XCTAssertEqual(disabled.computedTrebleBoostDb, 0.0, accuracy: 1e-12)
        XCTAssertFalse(disabled.isEffectivelyActive)
        XCTAssertTrue(disabled.parametricBands().isEmpty)

        // Enabled at reference SPL (volume 1.0, -14 LUFS) -> exact 0.0 dB deadband
        let atReference = NightContourSettings(
            isEnabled: true,
            referenceSPLdB: 78.0,
            listeningVolumeLinear: 1.0,
            targetTrackLUFS: -14.0
        )
        XCTAssertEqual(atReference.attenuationBelowReferenceDb, 0.0, accuracy: 1e-9)
        XCTAssertEqual(atReference.computedBassBoostDb, 0.0, accuracy: 1e-12)
        XCTAssertEqual(atReference.computedTrebleBoostDb, 0.0, accuracy: 1e-12)
        XCTAssertFalse(atReference.isEffectivelyActive)

        // Quiet listening (-15 dB and -30 dB below reference): smooth monotonic boost clamped by max caps
        let quietMid = NightContourSettings(
            isEnabled: true,
            referenceSPLdB: 78.0,
            listeningVolumeLinear: pow(10.0, -15.0 / 20.0),
            targetTrackLUFS: -14.0,
            maxBassBoostDb: 12.0,
            maxTrebleBoostDb: 6.0
        )
        let quietLow = NightContourSettings(
            isEnabled: true,
            referenceSPLdB: 78.0,
            listeningVolumeLinear: pow(10.0, -30.0 / 20.0),
            targetTrackLUFS: -14.0,
            maxBassBoostDb: 12.0,
            maxTrebleBoostDb: 6.0
        )
        XCTAssertTrue(quietMid.isEffectivelyActive)
        XCTAssertGreaterThan(quietMid.computedBassBoostDb, 0.5)
        XCTAssertGreaterThan(quietMid.computedTrebleBoostDb, 0.1)
        XCTAssertGreaterThanOrEqual(quietLow.computedBassBoostDb, quietMid.computedBassBoostDb)
        XCTAssertGreaterThanOrEqual(quietLow.computedTrebleBoostDb, quietMid.computedTrebleBoostDb)
        XCTAssertLessThanOrEqual(quietLow.computedBassBoostDb, 12.0)
        XCTAssertLessThanOrEqual(quietLow.computedTrebleBoostDb, 6.0)
        XCTAssertEqual(quietMid.parametricBands().count, 2)
    }

    /// Boosts worked out by hand from formula 1 and table 1 of ISO 226:2023 at 80 Hz and 10 kHz.
    func testNightContourBoostsAreThoseOfISO226Edition2023() {
        for (level, bass, treble) in [(60.0, 5.98, 1.20), (40.0, 12.42, 2.35)] {
            let quiet = NightContourSettings(
                isEnabled: true,
                referenceSPLdB: 78.0,
                listeningVolumeLinear: pow(10.0, (level - 78.0) / 20.0),
                targetTrackLUFS: -14.0,
                maxBassBoostDb: 15.0,
                maxTrebleBoostDb: 9.0
            )
            XCTAssertEqual(quiet.computedBassBoostDb, bass, accuracy: 0.03)
            XCTAssertEqual(quiet.computedTrebleBoostDb, treble, accuracy: 0.03)
        }
    }

    func testHearingDoseMathNIOSHAndWHOExactness() {
        // NIOSH: 85 dB for 8h = 100%, 88 dB for 4h = 100%, 85 dB for 1h = 12.5%
        XCTAssertEqual(HearingDoseMath.nioshDosePercent(seconds: 8.0 * 3_600.0, atSPLdB: 85.0), 100.0, accuracy: 1e-6)
        XCTAssertEqual(HearingDoseMath.nioshDosePercent(seconds: 4.0 * 3_600.0, atSPLdB: 88.0), 100.0, accuracy: 1e-6)
        XCTAssertEqual(HearingDoseMath.nioshDosePercent(seconds: 1.0 * 3_600.0, atSPLdB: 85.0), 12.5, accuracy: 1e-6)

        // WHO: 80 dB for 40h/week (5.7142857h/day) = 100%, 83 dB for half that time = 100%
        let whoDailySeconds = (40.0 / 7.0) * 3_600.0
        XCTAssertEqual(HearingDoseMath.whoDosePercent(seconds: whoDailySeconds, atSPLdB: 80.0), 100.0, accuracy: 1e-6)
        XCTAssertEqual(HearingDoseMath.whoDosePercent(seconds: whoDailySeconds / 2.0, atSPLdB: 83.0), 100.0, accuracy: 1e-6)

        // Energy-equivalent SPL accumulation: equal time at 70 dB + 80 dB -> 10*log10((10^7 + 10^8)/2) = 77.40362689 dB
        let t0 = Date(timeIntervalSince1970: 1_750_000_000)
        let first = HearingDoseMath.accumulate(existing: nil, addSeconds: 1_800.0, atSPLdB: 70.0, now: t0)
        let second = HearingDoseMath.accumulate(existing: first, addSeconds: 1_800.0, atSPLdB: 80.0, now: t0.addingTimeInterval(1_800))
        XCTAssertEqual(second.listeningSeconds, 3_600.0, accuracy: 1e-6)
        let expectedLeq = 10.0 * log10((pow(10.0, 7.0) + pow(10.0, 8.0)) / 2.0)
        XCTAssertEqual(second.estimatedEquivalentSPLdB, expectedLeq, accuracy: 1e-6)
        XCTAssertEqual(
            second.nioshDosePercent,
            HearingDoseMath.nioshDosePercent(seconds: 1_800, atSPLdB: 70) + HearingDoseMath.nioshDosePercent(seconds: 1_800, atSPLdB: 80),
            accuracy: 1e-6
        )
    }

    // MARK: - 5. ToneConsoleMapper

    func testToneConsoleMapperBandsAndPreampHeadroom() {
        let flat = ToneConsoleSettings(isEnabled: true)
        XCTAssertFalse(flat.isEffectivelyActive)
        XCTAssertTrue(ToneConsoleMapper.parametricBands(for: flat).isEmpty)
        XCTAssertEqual(ToneConsoleMapper.recommendedPreampDb(for: flat), 0.0, accuracy: 1e-9)

        let disabled = ToneConsoleSettings(isEnabled: false, subBass: 8.0, warmth: 5.0)
        XCTAssertTrue(ToneConsoleMapper.parametricBands(for: disabled).isEmpty)
        XCTAssertEqual(ToneConsoleMapper.recommendedPreampDb(for: disabled), 0.0, accuracy: 1e-9)

        // Full 6-slider mapping (clamped to -10...10 -> ±6 dB; positive sibilanceDeEss cuts 6.8 kHz)
        let sculpted = ToneConsoleSettings(
            isEnabled: true,
            subBass: 15.0,       // clamped to +10 -> +6.0 dB @ 55 Hz lowShelf
            warmth: 5.0,         // +3.0 dB @ 180 Hz peaking Q=0.8
            vocalPresence: 2.5,  // +1.5 dB @ 2400 Hz peaking Q=1.1
            sibilanceDeEss: 10.0,// -6.0 dB @ 6800 Hz peaking Q=2.8
            trebleSparkle: 5.0,  // +3.0 dB @ 9500 Hz peaking Q=1.2
            air: 10.0            // +6.0 dB @ 14500 Hz highShelf
        )
        XCTAssertEqual(sculpted.subBass, 10.0, accuracy: 1e-9)
        let bands = ToneConsoleMapper.parametricBands(for: sculpted)
        XCTAssertEqual(bands.count, 6)
        XCTAssertEqual(bands[0].frequencyHz, 55.0, accuracy: 1e-6)
        XCTAssertEqual(bands[0].filterType, .lowShelf)
        XCTAssertEqual(bands[0].gainDb, 6.0, accuracy: 1e-6)
        XCTAssertEqual(bands[3].frequencyHz, 6_800.0, accuracy: 1e-6)
        XCTAssertEqual(bands[3].q, 2.8, accuracy: 1e-6)
        XCTAssertEqual(bands[3].gainDb, -6.0, accuracy: 1e-6)
        XCTAssertEqual(bands[5].frequencyHz, 14_500.0, accuracy: 1e-6)
        XCTAssertEqual(bands[5].filterType, .highShelf)

        // Preamp headroom must be negative and keep combined response <= 0 dB across audible spectrum
        let preamp = ToneConsoleMapper.recommendedPreampDb(for: sculpted)
        XCTAssertLessThan(preamp, -5.0)
        for freq in EQPlotGeometry.logarithmicFrequencies(count: 192, sampleRate: 48_000.0) {
            let net = EQPlotGeometry.combinedMagnitudeDB(bands: bands, preampDb: preamp, at: freq, sampleRate: 48_000.0)
            XCTAssertLessThanOrEqual(net, 0.05)
        }

        // Cuts-only needs zero preamp attenuation
        let cutsOnly = ToneConsoleSettings(isEnabled: true, subBass: -5.0, sibilanceDeEss: 6.0)
        XCTAssertEqual(ToneConsoleMapper.recommendedPreampDb(for: cutsOnly), 0.0, accuracy: 1e-9)
    }

    // MARK: - 6. EqualizerAPOCodec Round-Trip & Squiglink Edge Cases

    func testEqualizerAPOCodecRoundTripAndEdgeCases() {
        let originalBands: [EQBand] = [
            EQBand(frequencyHz: 32.0, gainDb: 4.5, q: 0.71, filterType: .lowShelf, isEnabled: true),
            EQBand(frequencyHz: 250.0, gainDb: -2.25, q: 1.4, filterType: .peaking, isEnabled: true),
            EQBand(frequencyHz: 6_800.0, gainDb: 0.0, q: 6.0, filterType: .notch, isEnabled: true),
            EQBand(frequencyHz: 1_200.0, gainDb: 0.0, q: 1.5, filterType: .bandPass, isEnabled: false),
            EQBand(frequencyHz: 3_500.0, gainDb: 0.0, q: 0.9, filterType: .allPass, isEnabled: true),
            EQBand(frequencyHz: 12_000.0, gainDb: 2.0, q: 0.71, filterType: .highShelf, isEnabled: true)
        ]

        let exported = EqualizerAPOCodec.export(name: "HD 650 Oratory", preampDb: -4.8, bands: originalBands)
        let reparsed = EqualizerAPOCodec.parse(exported)
        XCTAssertEqual(reparsed.name, "HD 650 Oratory")
        XCTAssertEqual(reparsed.preampDb, -4.8, accuracy: 1e-2)
        XCTAssertEqual(reparsed.bands.count, originalBands.count)
        XCTAssertTrue(reparsed.warnings.isEmpty)

        for (lhs, rhs) in zip(originalBands, reparsed.bands) {
            XCTAssertEqual(lhs.filterType, rhs.filterType)
            XCTAssertEqual(lhs.isEnabled, rhs.isEnabled)
            XCTAssertEqual(lhs.frequencyHz, rhs.frequencyHz, accuracy: 0.1)
            XCTAssertEqual(lhs.gainDb, rhs.gainDb, accuracy: 0.05)
            XCTAssertEqual(lhs.q, rhs.q, accuracy: 0.01)
        }

        // Squiglink / European decimal commas / comments / BW Oct / kHz / OFF NONE
        let squiglinkText = """
        # Name: Sennheiser IE 600 Squig
        Preamp: -5,2 dB # headroom
        Filter 1: ON LSC Fc 105,5 Hz Gain 3,5 dB Q 0,71
        Filter: ON PK Fc 2,4 kHz Gain -2,8 dB BW Oct 0,5
        Filter 3: OFF NONE
        Filter 4: ON NO Fc 7800 Hz Q 8,0
        Filter 5: ON HP Fc 20 Hz Q 0,707
        """
        let parsed = EqualizerAPOCodec.parse(squiglinkText)
        XCTAssertEqual(parsed.name, "Sennheiser IE 600 Squig")
        XCTAssertEqual(parsed.preampDb, -5.2, accuracy: 1e-6)
        XCTAssertEqual(parsed.bands.count, 4)
        XCTAssertEqual(parsed.bands[0].filterType, .lowShelf)
        XCTAssertEqual(parsed.bands[0].frequencyHz, 105.5, accuracy: 1e-6)
        XCTAssertEqual(parsed.bands[0].gainDb, 3.5, accuracy: 1e-6)
        XCTAssertEqual(parsed.bands[1].frequencyHz, 2_400.0, accuracy: 1e-6)
        XCTAssertEqual(parsed.bands[1].gainDb, -2.8, accuracy: 1e-6)
        XCTAssertGreaterThan(parsed.bands[1].q, 2.5) // 0.5 octave BW -> Q ≈ 2.87
        XCTAssertEqual(parsed.bands[2].filterType, .notch)
        XCTAssertEqual(parsed.bands[3].filterType, .highPass)
    }

    // MARK: - 7. EarMatchProbeConfig Safety Clamp & Notch Pin

    func testEarMatchProbeConfigSafetyClampAndPinConversion() throws {
        // Init clamp
        var probe = EarMatchProbeConfig(
            mode: .sweptSine,
            frequencyHz: 50_000.0,
            levelDBFS: 0.0,
            balance: 2.5,
            durationSeconds: 99.0
        )
        XCTAssertEqual(probe.levelDBFS, EarMatchProbeConfig.maxSafeLevelDBFS, accuracy: 1e-9)
        XCTAssertEqual(probe.levelDBFS, -24.0, accuracy: 1e-9)
        XCTAssertEqual(probe.frequencyHz, 20_000.0, accuracy: 1e-9)
        XCTAssertEqual(probe.balance, 1.0, accuracy: 1e-9)
        XCTAssertEqual(probe.durationSeconds, 12.0, accuracy: 1e-9)

        // Direct mutation clamp (didSet)
        probe.levelDBFS = -3.0
        XCTAssertEqual(probe.levelDBFS, -24.0, accuracy: 1e-9)
        probe.levelDBFS = -120.0
        XCTAssertEqual(probe.levelDBFS, -60.0, accuracy: 1e-9)

        // JSON decode clamp
        let unsafeJSON = Data(#"{"mode":"narrowbandNoise","frequencyHz":7200,"levelDBFS":0.0,"balance":-0.25,"bandwidthOctaves":0.333,"durationSeconds":4.0}"#.utf8)
        let decoded = try JSONDecoder().decode(EarMatchProbeConfig.self, from: unsafeJSON)
        XCTAssertEqual(decoded.levelDBFS, -24.0, accuracy: 1e-9)
        XCTAssertEqual(decoded.mode, .narrowbandNoise)

        // EarMatchNotchPin -> EQBand
        let pin = EarMatchNotchPin(frequencyHz: 7_450.0, gainDb: -25.0, q: 40.0, note: "Pinna peak")
        XCTAssertEqual(pin.gainDb, -12.0, accuracy: 1e-9)
        XCTAssertEqual(pin.q, 18.0, accuracy: 1e-9)
        let band = pin.asEQBand()
        XCTAssertEqual(band.id, pin.id)
        XCTAssertEqual(band.filterType, .peaking)
        XCTAssertEqual(band.frequencyHz, 7_450.0, accuracy: 1e-9)
        XCTAssertEqual(band.gainDb, -12.0, accuracy: 1e-9)
        XCTAssertEqual(band.q, 18.0, accuracy: 1e-9)
        XCTAssertTrue(band.isEnabled)
    }

    // MARK: - 8. LibraryDatabase+WaveN Reopen Idempotency & CRUD

    func testLibraryDatabaseWaveNSchemaReopenIdempotencyAndCRUD() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("WaveNDBTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("library.sqlite")

        // Create initial v7 DB and close it
        let initialDB = try LibraryDatabase(url: dbURL)
        await initialDB.close()

        // Simulate a legacy v7 DB created before Wave N by dropping the 3 Wave N side tables directly via SQLite3
        var rawHandle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &rawHandle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        if let h = rawHandle {
            let dropSQL = """
            DROP TABLE IF EXISTS track_marginalia;
            DROP TABLE IF EXISTS vault_integrity_ledger;
            DROP TABLE IF EXISTS hearing_dose_daily;
            """
            XCTAssertEqual(sqlite3_exec(h, dropSQL, nil, nil, nil), SQLITE_OK)
            sqlite3_close_v2(h)
        }

        // Reopen on the v7 fast path -> ensureWaveNSchemaLocked must idempotently recreate all 3 side tables!
        let db = try LibraryDatabase(url: dbURL)
        defer { db.closeSynchronously() }

        let track = makeTrack(title: "Flamenco Sketches")

        // 1) TrackMarginalia CRUD + Exporter
        let m1 = TrackMarginalia(
            trackID: track.id,
            timestampSeconds: 92.0,
            note: "Trumpet mute entry shifts stereo depth",
            category: .mastering,
            bookletPageIndex: 3
        )
        let m2 = TrackMarginalia(
            trackID: track.id,
            timestampSeconds: 15.0,
            note: "Opening bass motif",
            category: .scoreCue
        )
        try await db.upsertTrackMarginalia([m1, m2])
        let fetchedM = try await db.fetchTrackMarginalia(trackID: track.id)
        XCTAssertEqual(fetchedM.map(\.id), [m2.id, m1.id], "Marginalia should return sorted by timestamp ASC")
        XCTAssertEqual(fetchedM[1].bookletPageIndex, 3)

        let md = MarginaliaExporter.markdown(track: track, items: fetchedM)
        XCTAssertTrue(md.contains("# Flamenco Sketches — Miles Davis"))
        XCTAssertTrue(md.contains("[00:15]"))
        XCTAssertTrue(md.contains("(Booklet p. 4)"))
        let jsonData = try MarginaliaExporter.jsonData(track: track, items: fetchedM)
        XCTAssertTrue(String(decoding: jsonData, as: UTF8.self).contains("Trumpet mute entry"))

        try await db.deleteTrackMarginalia(id: m2.id)
        let afterDelete = try await db.fetchTrackMarginalia(trackID: track.id)
        XCTAssertEqual(afterDelete.map(\.id), [m1.id])

        // 2) VaultLedgerEntry CRUD
        let tOld = Date(timeIntervalSince1970: 1_750_000_000)
        let tNew = Date(timeIntervalSince1970: 1_750_005_000)
        let ledger1 = VaultLedgerEntry(
            trackID: track.id,
            filePath: track.filePath,
            verifiedAt: tOld,
            flacMD5Valid: true,
            sha256Hex: "aaaa",
            decodedPCMSHA256: "bbbb",
            status: .verified,
            detail: "Clean pass"
        )
        let ledger2 = VaultLedgerEntry(
            trackID: track.id,
            filePath: track.filePath,
            verifiedAt: tNew,
            flacMD5Valid: false,
            sha256Hex: "cccc",
            decodedPCMSHA256: "dddd",
            status: .mismatch,
            detail: "FLAC MD5 mismatch"
        )
        try await db.upsertVaultLedgerEntries([ledger1, ledger2])
        let latest = try await db.fetchLatestVaultLedgerEntry(trackID: track.id)
        XCTAssertEqual(latest?.id, ledger2.id)
        XCTAssertEqual(latest?.status, .mismatch)
        let mismatches = try await db.fetchVaultLedgerEntries(status: .mismatch)
        XCTAssertEqual(mismatches.map(\.id), [ledger2.id])

        // 3) HearingDoseDaily CRUD + atomic accumulation
        let rec1 = try await db.recordHearingDoseExposure(addSeconds: 1_800, atSPLdB: 85.0, now: tOld)
        let rec2 = try await db.recordHearingDoseExposure(addSeconds: 1_800, atSPLdB: 85.0, now: tOld.addingTimeInterval(1_800))
        XCTAssertEqual(rec1.dayKey, rec2.dayKey)
        XCTAssertEqual(rec2.listeningSeconds, 3_600.0, accuracy: 1e-6)
        XCTAssertEqual(rec2.nioshDosePercent, 12.5, accuracy: 1e-5)

        let fetchedDose = try await db.fetchHearingDoseDaily(dayKey: rec2.dayKey)
        XCTAssertEqual(fetchedDose?.listeningSeconds ?? 0, 3_600.0, accuracy: 1e-6)
    }

    // MARK: - 9. TravelVaultPlanner

    func testTravelVaultPlannerBudgetAllocation() {
        let pinnedTrack = makeTrack(title: "Pinned Solo", album: "Solo LP", durationSeconds: 200, fileSize: 40_000_000)
        let albumTrack = makeTrack(title: "Album Cut", album: "Blue Train", durationSeconds: 200, fileSize: 30_000_000)
        let tailFit1 = makeTrack(title: "Tail 1", album: "Tail Album", durationSeconds: 100, fileSize: 20_000_000)
        let tailFit2 = makeTrack(title: "Tail 2", album: "Tail Album", durationSeconds: 200, fileSize: 20_000_000)

        // At 192 kbps = 24,000 B/s: tailFit1 ≈ 2,400,000 B; tailFit2 ≈ 4,800,000 B
        let policy = TravelVaultBudgetPolicy(
            isEnabled: true,
            targetBudgetBytes: 73_000_000, // 70 MB pinned + 3 MB remaining -> fits tailFit1 (2.4 MB), excludes tailFit2 (4.8 MB)
            pinnedTrackIDs: [pinnedTrack.id],
            pinnedAlbumKeys: [TravelVaultPlanner.canonicalAlbumKey(for: albumTrack)],
            tailTranscodeBitrateKbps: 192
        )

        let plan = TravelVaultPlanner.plan(tracks: [pinnedTrack, albumTrack, tailFit1, tailFit2], policy: policy)
        XCTAssertEqual(plan.pinnedLosslessTrackIDs, [pinnedTrack.id, albumTrack.id])
        XCTAssertEqual(plan.tailTranscodeTrackIDs, [tailFit1.id])
        XCTAssertEqual(plan.excludedTrackIDs, [tailFit2.id])
        XCTAssertEqual(plan.pinnedBytes, 70_000_000)
        XCTAssertEqual(plan.estimatedTailBytes, 2_400_000)
        XCTAssertEqual(plan.totalEstimatedBytes, 72_400_000)
        XCTAssertTrue(plan.fitsBudget)
        XCTAssertEqual(plan.shortfallBytes, 0)

        // Pinned tracks exceeding budget -> fitsBudget == false & exact shortfallBytes
        let tightPolicy = TravelVaultBudgetPolicy(
            isEnabled: true,
            targetBudgetBytes: 50_000_000,
            pinnedTrackIDs: [pinnedTrack.id, albumTrack.id]
        )
        let tightPlan = TravelVaultPlanner.plan(tracks: [pinnedTrack, albumTrack, tailFit1], policy: tightPolicy)
        XCTAssertFalse(tightPlan.fitsBudget)
        XCTAssertEqual(tightPlan.shortfallBytes, 20_000_000)
        XCTAssertEqual(tightPlan.tailTranscodeTrackIDs, [])
        XCTAssertEqual(tightPlan.excludedTrackIDs, [tailFit1.id])
    }

    // MARK: - 10. SKS3SidecarBundle & StudioLink Payloads Codable Round-Trip

    func testSKS3SidecarBundleAndStudioLinkCodableRoundTrip() throws {
        let trackID = UUID()
        let editionID = UUID()
        let now = Date(timeIntervalSince1970: 1_750_000_000)

        let bundle = SKS3SidecarBundle(
            originDeviceID: "iphone-16-pro",
            playEvents: [PlayEventRecord(id: 42, trackID: trackID, playedAt: now, durationSeconds: 210.5, completed: true)],
            albumNotes: [AlbumNoteRecord(albumKey: "miles davis|kind of blue", albumTitle: "Kind of Blue", albumArtist: "Miles Davis", note: "1959 6-eye mono", updatedAt: now)],
            physicalEditions: [PhysicalEdition(id: editionID, artist: "Miles Davis", title: "Kind of Blue", format: .lp12, label: "Columbia", catalogNumber: "CL 1355", createdAt: now, updatedAt: now)],
            physicalEditionLinks: [PhysicalEditionLink(editionID: editionID, trackID: trackID, role: .needleDrop, createdAt: now)],
            bookmarks: [TrackBookmark(trackID: trackID, trackPath: "/Music/sowhat.flac", positionSeconds: 45.0, name: "Piano solo", createdAt: now)],
            practiceLoops: [TrackPracticeLoop(trackID: trackID, trackPath: "/Music/sowhat.flac", name: "Head", startSeconds: 10.0, endSeconds: 32.0, createdAt: now, updatedAt: now)],
            marginalia: [TrackMarginalia(trackID: trackID, timestampSeconds: 60.0, note: "Ride cymbal entrance", category: .listening, createdAt: now, updatedAt: now)],
            savedQueues: [SavedQueue(name: "Reference Test", trackIDs: [trackID], currentIndex: 0, currentPositionSeconds: 12.0, updatedAt: now)],
            hearingDoseRecords: [HearingDoseDailyRecord(dayKey: "2026-12-21", listeningSeconds: 1_800, estimatedEquivalentSPLdB: 76.0, nioshDosePercent: 0.78, whoDosePercent: 3.47, updatedAt: now)]
        )

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let encoded = try encoder.encode(bundle)
        let decoded = try decoder.decode(SKS3SidecarBundle.self, from: encoded)
        XCTAssertEqual(decoded, bundle)

        // Backward-compatible empty JSON decode
        let emptyBundle = try decoder.decode(SKS3SidecarBundle.self, from: Data("{}".utf8))
        XCTAssertEqual(emptyBundle.originDeviceID, "")
        XCTAssertTrue(emptyBundle.marginalia.isEmpty)
        XCTAssertTrue(emptyBundle.hearingDoseRecords.isEmpty)

        // StudioLink payloads round-trip
        let meters = StudioLinkMeterPayload(
            leftRMSdBFS: -16.4,
            rightRMSdBFS: -16.8,
            leftPeakdBFS: -2.1,
            rightPeakdBFS: -2.4,
            momentaryLUFS: -14.2,
            shortTermLUFS: -14.5,
            integratedLUFS: -15.0,
            correlation: 0.92,
            clippedSampleCount: 0,
            sampleRateHz: 96_000,
            bitDepth: 24,
            outputDeviceName: "RME ADI-2 DAC",
            isBitPerfect: true,
            trackTitle: "So What",
            artistName: "Miles Davis",
            albumName: "Kind of Blue",
            currentTimeSeconds: 42.5,
            durationSeconds: 562.0,
            isPlaying: true,
            updatedAt: now
        )
        XCTAssertEqual(try decoder.decode(StudioLinkMeterPayload.self, from: try encoder.encode(meters)), meters)

        let cmd = StudioLinkControlCommand(action: .seek, doubleValue: 120.5)
        XCTAssertEqual(try decoder.decode(StudioLinkControlCommand.self, from: try encoder.encode(cmd)), cmd)

        let handoff = StudioLinkHandoffPayload(
            originDeviceName: "Mac Studio",
            queueTrackIDs: [trackID],
            currentIndex: 0,
            positionSeconds: 88.25,
            isPlaying: true,
            albumSessionAlbumKey: "miles davis|kind of blue",
            capturedAt: now
        )
        XCTAssertEqual(try decoder.decode(StudioLinkHandoffPayload.self, from: try encoder.encode(handoff)), handoff)

        // Backward-compatible decode of legacy StudioLinkMeterPayload JSON missing new Wave N fields
        let legacyMeterJSON = Data(#"{"trackTitle":"Legacy Track","isPlaying":true,"sampleRateHz":44100}"#.utf8)
        let decodedLegacyMeters = try decoder.decode(StudioLinkMeterPayload.self, from: legacyMeterJSON)
        XCTAssertEqual(decodedLegacyMeters.trackTitle, "Legacy Track")
        XCTAssertTrue(decodedLegacyMeters.availableOutputs.isEmpty)
        XCTAssertNil(decodedLegacyMeters.currentOutputUID)
        XCTAssertFalse(decodedLegacyMeters.isEQBypassed)
        XCTAssertEqual(decodedLegacyMeters.volumeLinear, 1.0, accuracy: 1e-9)
        XCTAssertNil(decodedLegacyMeters.controlAck)

        // StudioLinkOutputDevice & StudioLinkControlAck round-trip
        let enrichedMeters = StudioLinkMeterPayload(
            outputDeviceName: "RME ADI-2 DAC",
            availableOutputs: [
                StudioLinkOutputDevice(uid: "rme-adi2", name: "RME ADI-2 DAC", isActive: true),
                StudioLinkOutputDevice(uid: "built-in", name: "MacBook Pro Speakers", isActive: false)
            ],
            currentOutputUID: "rme-adi2",
            isEQBypassed: true,
            volumeLinear: 0.78,
            controlAck: StudioLinkControlAck(accepted: true, errorMessage: nil, activeTrackID: trackID)
        )
        XCTAssertEqual(try decoder.decode(StudioLinkMeterPayload.self, from: try encoder.encode(enrichedMeters)), enrichedMeters)
    }

    // MARK: - 11. SidecarMergeEngine (LWW Timestamp Precedence, Tombstones, Play Dedup, Scoped Filter, Pagination)

    func testSidecarMergeEngineTimestampPrecedenceTombstonesPlayDedupScopedFilterAndPagination() throws {
        let track1 = UUID()
        let track2 = UUID()
        let editionID = UUID()
        let deletedEditionID = UUID()
        let marginaliaID = UUID()
        let deletedMarginaliaID = UUID()
        let loopID = UUID()
        let queueID = UUID()

        let t1 = Date(timeIntervalSince1970: 1_750_000_100)
        let t2 = Date(timeIntervalSince1970: 1_750_000_200)
        let t3 = Date(timeIntervalSince1970: 1_750_000_300)

        // Local (Mac) has NEWER edition with 2 track links; incoming (stale mobile) has OLDER edition with only 1 link.
        let macEdition = PhysicalEdition(
            id: editionID,
            albumKey: "miles davis|kind of blue",
            artist: "Miles Davis",
            title: "Kind of Blue",
            format: .lp12,
            notes: "Mac newer pressing note",
            createdAt: t1,
            updatedAt: t3
        )
        let staleMobileEdition = PhysicalEdition(
            id: editionID,
            albumKey: "miles davis|kind of blue",
            artist: "Miles Davis",
            title: "Kind of Blue",
            format: .lp12,
            notes: "Stale mobile note",
            createdAt: t1,
            updatedAt: t1
        )
        let doomedEdition = PhysicalEdition(
            id: deletedEditionID,
            albumKey: "bill evans|sunday at the village vanguard",
            artist: "Bill Evans",
            title: "Sunday at the Village Vanguard",
            format: .cd,
            createdAt: t1,
            updatedAt: t1
        )

        let link1 = PhysicalEditionLink(editionID: editionID, trackID: track1, role: .needleDrop, createdAt: t1)
        let link2 = PhysicalEditionLink(editionID: editionID, trackID: track2, role: .needleDrop, createdAt: t2)
        let doomedLink = PhysicalEditionLink(editionID: deletedEditionID, trackID: track2, role: .discRip, createdAt: t1)

        let macBookmark = TrackBookmark(trackID: track1, trackPath: "/mac/t1.flac", positionSeconds: 45.02, name: "Solo", createdAt: t1)
        let dupMobileBookmark = TrackBookmark(trackID: track1, trackPath: "/ios/t1.flac", positionSeconds: 45.00, name: "Solo dup", createdAt: t2)
        let newMobileBookmark = TrackBookmark(trackID: track2, trackPath: "/ios/t2.flac", positionSeconds: 90.50, name: "Coda", createdAt: t2)

        let localBundle = SKS3SidecarBundle(
            originDeviceID: "mac-studio",
            playEvents: [
                PlayEventRecord(id: 1, trackID: track1, playedAt: t1, durationSeconds: 210.4, completed: true),
                PlayEventRecord(id: 2, trackID: track2, playedAt: t2, durationSeconds: 180.0, completed: true)
            ],
            albumNotes: [
                AlbumNoteRecord(albumKey: "miles davis|kind of blue", albumTitle: "Kind of Blue", albumArtist: "Miles Davis", note: "Newer Mac album note", updatedAt: t3),
                AlbumNoteRecord(albumKey: "bill evans|waltz for debby", albumTitle: "Waltz for Debby", albumArtist: "Bill Evans", note: "Other album", updatedAt: t2)
            ],
            physicalEditions: [macEdition, doomedEdition],
            physicalEditionLinks: [link1, link2, doomedLink],
            bookmarks: [macBookmark],
            practiceLoops: [
                TrackPracticeLoop(id: loopID, trackID: track1, trackPath: "/mac/t1.flac", name: "Mac Newer Loop", startSeconds: 10, endSeconds: 25, createdAt: t1, updatedAt: t3)
            ],
            marginalia: [
                TrackMarginalia(id: marginaliaID, trackID: track1, timestampSeconds: 12.0, note: "Older Mac marginalia", createdAt: t1, updatedAt: t1),
                TrackMarginalia(id: deletedMarginaliaID, trackID: track1, timestampSeconds: 20.0, note: "To be tombstoned", createdAt: t1, updatedAt: t1)
            ],
            savedQueues: [
                SavedQueue(id: queueID, name: "Mac Newer Queue", trackIDs: [track1, track2], currentIndex: 1, currentPositionSeconds: 30, updatedAt: t3)
            ],
            hearingDoseRecords: [
                HearingDoseDailyRecord(dayKey: "2026-12-21", listeningSeconds: 3_600, estimatedEquivalentSPLdB: 78, nioshDosePercent: 12, whoDosePercent: 20, updatedAt: t3)
            ]
        )

        let incomingBundle = SKS3SidecarBundle(
            originDeviceID: "iphone-16",
            playEvents: [
                // Sub-second rounding duplicate of Mac's play event 1 (must deduplicate!)
                PlayEventRecord(id: 99, trackID: track1, playedAt: t1.addingTimeInterval(0.2), durationSeconds: 210.1, completed: true),
                // Distinct new play event
                PlayEventRecord(id: 100, trackID: track1, playedAt: t3, durationSeconds: 195.0, completed: true)
            ],
            albumNotes: [
                AlbumNoteRecord(albumKey: "miles davis|kind of blue", albumTitle: "Kind of Blue", albumArtist: "Miles Davis", note: "Stale mobile album note", updatedAt: t1)
            ],
            physicalEditions: [staleMobileEdition],
            physicalEditionLinks: [link1], // Partial subset missing link2!
            bookmarks: [dupMobileBookmark, newMobileBookmark],
            practiceLoops: [
                TrackPracticeLoop(id: loopID, trackID: track1, trackPath: "/ios/t1.flac", name: "Stale Loop", startSeconds: 5, endSeconds: 15, createdAt: t1, updatedAt: t1)
            ],
            marginalia: [
                // Newer incoming edit MUST win over older local!
                TrackMarginalia(id: marginaliaID, trackID: track1, timestampSeconds: 12.0, note: "Newer Mobile marginalia", createdAt: t1, updatedAt: t2)
            ],
            savedQueues: [
                SavedQueue(id: queueID, name: "Stale Queue", trackIDs: [track1], currentIndex: 0, currentPositionSeconds: 0, updatedAt: t1)
            ],
            hearingDoseRecords: [
                HearingDoseDailyRecord(dayKey: "2026-12-21", listeningSeconds: 900, estimatedEquivalentSPLdB: 72, nioshDosePercent: 2, whoDosePercent: 4, updatedAt: t1)
            ],
            tombstones: [
                SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.marginalia, entityID: deletedMarginaliaID.uuidString, deletedAt: t2),
                SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.physicalEdition, entityID: deletedEditionID.uuidString, deletedAt: t2)
            ]
        )

        let merged = SidecarMergeEngine.merge(local: localBundle, incoming: incomingBundle)

        // 1) Stale mobile NEVER overwrote newer Mac edition, loop, album note, queue, or hearing dose
        XCTAssertEqual(merged.physicalEditions.map(\.id), [editionID])
        XCTAssertEqual(merged.physicalEditions.first?.notes, "Mac newer pressing note")
        XCTAssertEqual(merged.albumNotes.first(where: { $0.albumKey == "miles davis|kind of blue" })?.note, "Newer Mac album note")
        XCTAssertEqual(merged.practiceLoops.first?.name, "Mac Newer Loop")
        XCTAssertEqual(merged.savedQueues.first?.name, "Mac Newer Queue")
        XCTAssertEqual(merged.hearingDoseRecords.first?.listeningSeconds, 3_600)

        // 2) Partial incoming links NEVER deleted Mac's link2, while tombstoned edition's doomedLink was dropped
        XCTAssertEqual(Set(merged.physicalEditionLinks.map(\.trackID)), Set([track1, track2]))
        XCTAssertFalse(merged.physicalEditionLinks.contains(where: { $0.editionID == deletedEditionID }))

        // 3) Newer incoming marginalia won, and tombstoned marginalia was suppressed
        XCTAssertEqual(merged.marginalia.map(\.id), [marginaliaID])
        XCTAssertEqual(merged.marginalia.first?.note, "Newer Mobile marginalia")

        // 4) Bookmarks union-merged by id AND tenth-second bucket preserving existing local bookmark
        XCTAssertEqual(merged.bookmarks.count, 2)
        XCTAssertTrue(merged.bookmarks.contains(where: { $0.id == macBookmark.id }))
        XCTAssertTrue(merged.bookmarks.contains(where: { $0.id == newMobileBookmark.id }))
        XCTAssertFalse(merged.bookmarks.contains(where: { $0.id == dupMobileBookmark.id }))

        // 5) Durable play-event deduplication collapsed sub-second duplicate while keeping distinct plays
        XCTAssertEqual(merged.playEvents.count, 3)

        // 6) Scoped filtering strictly limits track/album records and excludes library-wide records when requested
        let scoped = SidecarMergeEngine.filter(
            bundle: merged,
            allowedTrackIDs: [track1],
            allowedAlbumKeys: ["miles davis|kind of blue"],
            includeLibraryWideRecords: false
        )
        XCTAssertTrue(scoped.playEvents.allSatisfy { $0.trackID == track1 })
        XCTAssertTrue(scoped.bookmarks.allSatisfy { $0.trackID == track1 })
        XCTAssertTrue(scoped.practiceLoops.allSatisfy { $0.trackID == track1 })
        XCTAssertTrue(scoped.marginalia.allSatisfy { $0.trackID == track1 })
        XCTAssertTrue(scoped.physicalEditionLinks.allSatisfy { $0.trackID == track1 })
        XCTAssertEqual(scoped.albumNotes.map(\.albumKey), ["miles davis|kind of blue"])
        XCTAssertEqual(scoped.physicalEditions.map(\.id), [editionID])
        XCTAssertTrue(scoped.savedQueues.isEmpty)
        XCTAssertTrue(scoped.hearingDoseRecords.isEmpty)

        // 7) Pagination keeps every page strictly under maxEncodedBytes (both small cap and 4 MiB default)
        let manyEvents = (0..<250).map { (i: Int) -> PlayEventRecord in
            PlayEventRecord(
                id: Int64(i + 1),
                trackID: track1,
                playedAt: t1.addingTimeInterval(Double(i * 60)),
                durationSeconds: 180.0,
                completed: true
            )
        }
        let bigBundle = SKS3SidecarBundle(
            originDeviceID: "mac-studio",
            playEvents: manyEvents,
            physicalEditions: [macEdition],
            physicalEditionLinks: [link1, link2],
            marginalia: merged.marginalia
        )
        let pageLimit = 4_096
        let pages = SidecarMergeEngine.paginate(bigBundle, maxEncodedBytes: pageLimit)
        XCTAssertGreaterThan(pages.count, 1)

        let msEncoder = JSONEncoder()
        msEncoder.dateEncodingStrategy = .millisecondsSince1970
        let defaultEncoder = JSONEncoder()
        var reassembled = SKS3SidecarBundle(originDeviceID: "mac-studio")
        for (idx, page) in pages.enumerated() {
            XCTAssertEqual(page.pageIndex, idx)
            XCTAssertEqual(page.totalPages, pages.count)
            XCTAssertLessThanOrEqual(try msEncoder.encode(page).count, pageLimit)
            XCTAssertLessThanOrEqual(try defaultEncoder.encode(page).count, pageLimit)
            reassembled = SidecarMergeEngine.merge(local: reassembled, incoming: page)
        }
        XCTAssertEqual(reassembled.playEvents.count, manyEvents.count)
        XCTAssertEqual(reassembled.physicalEditions.count, 1)
        XCTAssertEqual(reassembled.physicalEditionLinks.count, 2)

        // Default 4 MiB cap sanity check
        let defaultPages = SidecarMergeEngine.paginate(bigBundle)
        XCTAssertEqual(defaultPages.count, 1)
        XCTAssertLessThanOrEqual(try msEncoder.encode(defaultPages[0]).count, 4 * 1024 * 1024)
    }

    func testLibraryDatabaseSidecarTombstonesPlayDedupAndAtomicApply() async throws {
        let db = try LibraryDatabase.inMemory()
        defer { db.closeSynchronously() }

        let track1 = UUID()
        let track2 = UUID()
        let editionID = UUID()
        let keepNoteID = UUID()
        let dropNoteID = UUID()
        let t1 = Date(timeIntervalSince1970: 1_750_000_000)
        let t2 = Date(timeIntervalSince1970: 1_750_001_000)

        // Durable play-event dedup across replays
        let playA = PlayEventRecord(trackID: track1, playedAt: t1, durationSeconds: 200.2, completed: true)
        let playADup = PlayEventRecord(trackID: track1, playedAt: t1.addingTimeInterval(0.3), durationSeconds: 199.8, completed: true)
        let insertedFirst = try await db.insertPlayEventIfAbsent(playA)
        let insertedDup = try await db.insertPlayEventIfAbsent(playADup)
        XCTAssertTrue(insertedFirst)
        XCTAssertFalse(insertedDup)
        let storedPlays = try await db.fetchPlayEvents(limit: nil)
        XCTAssertEqual(storedPlays.count, 1)

        // Seed initial edition with 2 links + 2 marginalia rows
        let initialEdition = PhysicalEdition(id: editionID, artist: "Miles Davis", title: "Kind of Blue", format: .lp12, notes: "Mac v2", createdAt: t1, updatedAt: t2)
        try await db.savePhysicalEdition(
            initialEdition,
            replaceLinks: true,
            links: [
                PhysicalEditionLink(editionID: editionID, trackID: track1, role: .needleDrop, createdAt: t1),
                PhysicalEditionLink(editionID: editionID, trackID: track2, role: .needleDrop, createdAt: t1)
            ]
        )
        try await db.upsertTrackMarginalia([
            TrackMarginalia(id: keepNoteID, trackID: track1, timestampSeconds: 10, note: "Keep", createdAt: t1, updatedAt: t2),
            TrackMarginalia(id: dropNoteID, trackID: track1, timestampSeconds: 30, note: "Delete me", createdAt: t1, updatedAt: t1)
        ])

        // Apply merged bundle containing a stale edition with 1 link, a tombstone for dropNoteID, and a replay play event
        let incoming = SKS3SidecarBundle(
            originDeviceID: "iphone-16",
            playEvents: [playADup, PlayEventRecord(trackID: track2, playedAt: t2, durationSeconds: 150.0, completed: true)],
            physicalEditions: [
                PhysicalEdition(id: editionID, artist: "Miles Davis", title: "Kind of Blue", format: .lp12, notes: "Stale v1", createdAt: t1, updatedAt: t1)
            ],
            physicalEditionLinks: [
                PhysicalEditionLink(editionID: editionID, trackID: track1, role: .needleDrop, createdAt: t1)
            ],
            marginalia: [
                TrackMarginalia(id: keepNoteID, trackID: track1, timestampSeconds: 10, note: "Stale Keep", createdAt: t1, updatedAt: t1)
            ],
            tombstones: [
                SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.marginalia, entityID: dropNoteID.uuidString, deletedAt: t2)
            ]
        )
        try await db.applyMergedSidecarBundle(incoming)

        let editions = try await db.fetchAllPhysicalEditions()
        XCTAssertEqual(editions.first?.notes, "Mac v2", "Timestamp guard must preserve newer Mac edition")
        let links = try await db.fetchPhysicalEditionLinks(editionID: editionID)
        XCTAssertEqual(Set(links.map(\.trackID)), Set([track1, track2]), "Union link apply must never drop untouched track2 link")

        let marginalia = try await db.fetchAllTrackMarginalia()
        XCTAssertEqual(marginalia.map(\.id), [keepNoteID], "Tombstoned marginalia must be deleted")
        XCTAssertEqual(marginalia.first?.note, "Keep", "Stale marginalia must not overwrite newer row")

        let tombstones = try await db.fetchSidecarTombstones()
        XCTAssertTrue(tombstones.contains(where: { $0.entityID == dropNoteID.uuidString.lowercased() }))

        let playsAfter = try await db.fetchPlayEvents(limit: nil)
        XCTAssertEqual(playsAfter.count, 2, "Replay of playA must stay deduplicated while play2 inserts")
    }

    // MARK: - 13. Wave N Release Hardening Regressions (Scoped Tombstones, Play Dedup Upgrade, Finite Clamping, Mixed-Case SQLite)

    func testScopedTombstoneFilteringAndSQLiteScopeEnforcement() async throws {
        let allowedTrack = UUID()
        let forbiddenTrack = UUID()
        let allowedEdition = UUID()
        let forbiddenEdition = UUID()
        let allowedMargID = UUID()
        let forbiddenMargID = UUID()
        let allowedBmID = UUID()
        let forbiddenBmID = UUID()
        let allowedLoopID = UUID()
        let forbiddenLoopID = UUID()
        let queueID = UUID()
        let t1 = Date(timeIntervalSince1970: 1_750_000_000)
        let t2 = Date(timeIntervalSince1970: 1_750_001_000)

        let allowedAlbum = "miles davis|kind of blue"
        let forbiddenAlbum = "bill evans|waltz for debby"

        // 1) SidecarMergeEngine.filter strictly rejects out-of-scope tombstones (NEVER falls through to true!)
        let knownLocalBundle = SKS3SidecarBundle(
            originDeviceID: "mac",
            physicalEditions: [
                PhysicalEdition(id: allowedEdition, albumKey: allowedAlbum, artist: "Miles Davis", title: "Kind of Blue", format: .lp12, createdAt: t1, updatedAt: t1),
                PhysicalEdition(id: forbiddenEdition, albumKey: forbiddenAlbum, artist: "Bill Evans", title: "Waltz for Debby", format: .cd, createdAt: t1, updatedAt: t1)
            ],
            bookmarks: [
                TrackBookmark(id: allowedBmID, trackID: allowedTrack, trackPath: "/a.flac", positionSeconds: 10, name: "A", createdAt: t1),
                TrackBookmark(id: forbiddenBmID, trackID: forbiddenTrack, trackPath: "/b.flac", positionSeconds: 10, name: "B", createdAt: t1)
            ],
            practiceLoops: [
                TrackPracticeLoop(id: allowedLoopID, trackID: allowedTrack, trackPath: "/a.flac", name: "LA", startSeconds: 1, endSeconds: 5, createdAt: t1, updatedAt: t1),
                TrackPracticeLoop(id: forbiddenLoopID, trackID: forbiddenTrack, trackPath: "/b.flac", name: "LB", startSeconds: 1, endSeconds: 5, createdAt: t1, updatedAt: t1)
            ],
            marginalia: [
                TrackMarginalia(id: allowedMargID, trackID: allowedTrack, timestampSeconds: 5, note: "MA", createdAt: t1, updatedAt: t1),
                TrackMarginalia(id: forbiddenMargID, trackID: forbiddenTrack, timestampSeconds: 5, note: "MB", createdAt: t1, updatedAt: t1)
            ]
        )
        let allowedIDsMap = SidecarMergeEngine.allowedEntityIDsByKind(
            from: knownLocalBundle,
            allowedTrackIDs: [allowedTrack],
            allowedAlbumKeys: [allowedAlbum]
        )

        let incomingTombstones: [SidecarTombstone] = [
            // In-scope via trackID / albumKey / trimmed pipe / allowedEntityIDsByKind
            SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.marginalia, entityID: allowedMargID.uuidString, deletedAt: t2, trackID: allowedTrack),
            SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.bookmark, entityID: allowedBmID.uuidString, deletedAt: t2), // allowed via allowedIDsMap
            SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.practiceLoop, entityID: allowedLoopID.uuidString, deletedAt: t2, trackID: allowedTrack),
            SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.physicalEdition, entityID: allowedEdition.uuidString, deletedAt: t2, albumKey: allowedAlbum),
            SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.physicalEditionLink, entityID: "\(allowedEdition.uuidString) |  \(allowedTrack.uuidString) ", deletedAt: t2),
            SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.albumNote, entityID: allowedAlbum, deletedAt: t2),
            // Out-of-scope or malformed -> ALL MUST BE REJECTED
            SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.marginalia, entityID: forbiddenMargID.uuidString, deletedAt: t2, trackID: forbiddenTrack),
            SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.marginalia, entityID: UUID().uuidString, deletedAt: t2),
            SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.bookmark, entityID: forbiddenBmID.uuidString, deletedAt: t2),
            SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.practiceLoop, entityID: forbiddenLoopID.uuidString, deletedAt: t2),
            SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.physicalEdition, entityID: forbiddenEdition.uuidString, deletedAt: t2, albumKey: forbiddenAlbum),
            SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.physicalEdition, entityID: UUID().uuidString, deletedAt: t2),
            SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.physicalEditionLink, entityID: "malformed-no-pipe", deletedAt: t2),
            SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.physicalEditionLink, entityID: "\(allowedEdition.uuidString)|not-a-uuid", deletedAt: t2),
            SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.physicalEditionLink, entityID: "\(allowedEdition.uuidString)|\(forbiddenTrack.uuidString)", deletedAt: t2),
            SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.albumNote, entityID: forbiddenAlbum, deletedAt: t2),
            SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.savedQueue, entityID: queueID.uuidString, deletedAt: t2),
            SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.hearingDose, entityID: "2026-12-21", deletedAt: t2),
            SidecarTombstone(entityKind: "unknown_custom_kind", entityID: "anything", deletedAt: t2)
        ]

        let scopedFiltered = SidecarMergeEngine.filter(
            bundle: SKS3SidecarBundle(originDeviceID: "iphone", tombstones: incomingTombstones),
            allowedTrackIDs: [allowedTrack],
            allowedAlbumKeys: [allowedAlbum],
            includeLibraryWideRecords: false,
            allowedEntityIDsByKind: allowedIDsMap
        )
        XCTAssertEqual(scopedFiltered.tombstones.count, 6, "Exactly the 6 in-scope tombstones must pass; all out-of-scope/malformed tombstones must be dropped")
        XCTAssertFalse(scopedFiltered.tombstones.contains { $0.entityID.caseInsensitiveCompare(forbiddenMargID.uuidString) == .orderedSame })
        XCTAssertFalse(scopedFiltered.tombstones.contains { $0.entityID.caseInsensitiveCompare(forbiddenBmID.uuidString) == .orderedSame })
        XCTAssertFalse(scopedFiltered.tombstones.contains { $0.entityID.caseInsensitiveCompare(forbiddenLoopID.uuidString) == .orderedSame })
        XCTAssertFalse(scopedFiltered.tombstones.contains { $0.entityID.caseInsensitiveCompare(forbiddenEdition.uuidString) == .orderedSame })
        XCTAssertFalse(scopedFiltered.tombstones.contains { $0.entityKind == "unknown_custom_kind" })

        // 2) SQLite applyMergedSidecarBundle with scope params NEVER deletes out-of-scope rows
        let db = try LibraryDatabase.inMemory()
        defer { db.closeSynchronously() }

        try await db.upsertTrackMarginalia([
            TrackMarginalia(id: allowedMargID, trackID: allowedTrack, timestampSeconds: 5, note: "In-scope", createdAt: t1, updatedAt: t1),
            TrackMarginalia(id: forbiddenMargID, trackID: forbiddenTrack, timestampSeconds: 5, note: "Out-of-scope", createdAt: t1, updatedAt: t1)
        ])
        try await db.upsertBookmark(TrackBookmark(id: forbiddenBmID, trackID: forbiddenTrack, trackPath: "/b.flac", positionSeconds: 10, name: "B", createdAt: t1))
        try await db.upsertSavedQueue(SavedQueue(id: queueID, name: "Library Queue", trackIDs: [forbiddenTrack], updatedAt: t1))
        try await db.upsertHearingDoseDaily(HearingDoseDailyRecord(dayKey: "2026-12-21", listeningSeconds: 1800, estimatedEquivalentSPLdB: 75, nioshDosePercent: 5, whoDosePercent: 10, updatedAt: t1))

        let hostileBundle = SKS3SidecarBundle(
            originDeviceID: "scoped-iphone",
            tombstones: [
                SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.marginalia, entityID: allowedMargID.uuidString, deletedAt: t2, trackID: allowedTrack),
                // Spoofed trackID pointing to forbidden row!
                SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.marginalia, entityID: forbiddenMargID.uuidString, deletedAt: t2, trackID: allowedTrack),
                SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.bookmark, entityID: forbiddenBmID.uuidString, deletedAt: t2, trackID: allowedTrack),
                SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.savedQueue, entityID: queueID.uuidString, deletedAt: t2),
                SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.hearingDose, entityID: "2026-12-21", deletedAt: t2)
            ]
        )
        try await db.applyMergedSidecarBundle(
            hostileBundle,
            allowedTrackIDs: [allowedTrack],
            allowedAlbumKeys: [allowedAlbum],
            includeLibraryWideRecords: false
        )

        let survivingMarginalia = try await db.fetchAllTrackMarginalia()
        let survivingBookmarks = try await db.fetchAllBookmarks()
        let survivingQueues = try await db.fetchSavedQueues()
        let survivingDose = try await db.fetchHearingDoseDaily(dayKey: "2026-12-21")
        XCTAssertEqual(survivingMarginalia.map(\.id), [forbiddenMargID], "In-scope row deleted; out-of-scope row MUST survive even with spoofed tombstone trackID")
        XCTAssertEqual(survivingBookmarks.map(\.id), [forbiddenBmID])
        XCTAssertEqual(survivingQueues.map(\.id), [queueID])
        XCTAssertNotNil(survivingDose)
    }

    func testPlayEventsDedupAcrossDurationGrowthPlayHistoryIfAbsentAndFiniteClamping() async throws {
        let db = try LibraryDatabase.inMemory()
        defer { db.closeSynchronously() }

        let trackID = UUID()
        let t1 = Date(timeIntervalSince1970: 1_750_000_100)

        // 1) SidecarMergeEngine deduplicates by (trackID, roundedEpochSec) ignoring duration, upgrading duration & completed
        let initialPlay = PlayEventRecord(id: 1, trackID: trackID, playedAt: t1, durationSeconds: 40.0, completed: false)
        let grownPlay = PlayEventRecord(id: 2, trackID: trackID, playedAt: t1.addingTimeInterval(0.2), durationSeconds: 215.0, completed: true)
        XCTAssertEqual(
            SidecarMergeEngine.playEventDeduplicationKey(for: initialPlay),
            SidecarMergeEngine.playEventDeduplicationKey(for: grownPlay)
        )
        let merged = SidecarMergeEngine.merge(
            local: SKS3SidecarBundle(originDeviceID: "mac", playEvents: [initialPlay]),
            incoming: SKS3SidecarBundle(originDeviceID: "iphone", playEvents: [grownPlay])
        )
        XCTAssertEqual(merged.playEvents.count, 1)
        XCTAssertEqual(merged.playEvents[0].durationSeconds, 215.0, accuracy: 1e-6)
        XCTAssertTrue(merged.playEvents[0].completed)

        // 2) SQLite insertPlayEventIfAbsent upgrades duration + completed in place without duplicating
        let ins1 = try await db.insertPlayEventIfAbsent(initialPlay)
        let upg2 = try await db.insertPlayEventIfAbsent(grownPlay)
        let dup3 = try await db.insertPlayEventIfAbsent(PlayEventRecord(trackID: trackID, playedAt: t1, durationSeconds: 100.0, completed: false))
        XCTAssertTrue(ins1)
        XCTAssertTrue(upg2)
        XCTAssertFalse(dup3)
        let events = try await db.fetchPlayEvents(limit: nil)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].durationSeconds, 215.0, accuracy: 1e-6)
        XCTAssertTrue(events[0].completed)

        // 3) insertPlayHistoryEntryIfAbsent deduplicates and upgrades duration/completed in SQLite
        let hist1 = PlayHistoryEntry(
            trackID: trackID,
            trackTitle: "So What",
            artistDisplay: "Miles Davis",
            album: "Kind of Blue",
            playedAt: t1,
            durationPlayedSeconds: 35.0,
            completed: false
        )
        let hist2 = PlayHistoryEntry(
            trackID: trackID,
            trackTitle: "So What",
            artistDisplay: "Miles Davis",
            album: "Kind of Blue",
            playedAt: t1.addingTimeInterval(0.4),
            durationPlayedSeconds: 562.0,
            completed: true
        )
        let h1 = try await db.insertPlayHistoryEntryIfAbsent(hist1)
        let h2 = try await db.insertPlayHistoryEntryIfAbsent(hist2)
        let h3 = try await db.insertPlayHistoryEntryIfAbsent(hist1)
        XCTAssertTrue(h1)
        XCTAssertTrue(h2)
        XCTAssertFalse(h3)
        let history = try await db.fetchPlayHistory(from: nil, to: nil, limit: 50)
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history[0].durationPlayedSeconds, 562.0, accuracy: 1e-6)
        XCTAssertTrue(history[0].completed)

        // 4) Finite clamping protects against NaN / ±Inf / huge doubles without fatal integer traps
        XCTAssertEqual(SidecarMergeEngine.safeInt64(.nan), 0)
        XCTAssertEqual(SidecarMergeEngine.safeInt64(.infinity), 0)
        XCTAssertEqual(SidecarMergeEngine.safeInt64(-.infinity), 0)
        XCTAssertEqual(SidecarMergeEngine.safeInt64(1e30), Int64(1e15))
        XCTAssertEqual(SidecarMergeEngine.safeInt(.nan), 0)
        XCTAssertEqual(SidecarMergeEngine.safeInt(1e30), Int(1e14))

        let extremeTrack = Track(
            filePath: "/music/huge.flac",
            fileSize: Int64.max - 16,
            format: .flac,
            durationSeconds: 1e30,
            title: "Huge"
        )
        let nanDurationTrack = Track(
            filePath: "/music/nan.flac",
            fileSize: 1024,
            format: .flac,
            durationSeconds: .nan,
            title: "NaN"
        )
        let plan = TravelVaultPlanner.plan(
            tracks: [extremeTrack, nanDurationTrack],
            policy: TravelVaultBudgetPolicy(isEnabled: true, targetBudgetBytes: 1_000_000, pinnedTrackIDs: [extremeTrack.id])
        )
        XCTAssertEqual(plan.pinnedLosslessTrackIDs, [extremeTrack.id])
        XCTAssertFalse(plan.fitsBudget)

        let unpinnedExtremePlan = TravelVaultPlanner.plan(
            tracks: [extremeTrack, nanDurationTrack],
            policy: TravelVaultBudgetPolicy(isEnabled: true, targetBudgetBytes: 1_000_000)
        )
        XCTAssertEqual(unpinnedExtremePlan.excludedTrackIDs, [extremeTrack.id])
        XCTAssertEqual(unpinnedExtremePlan.tailTranscodeTrackIDs, [nanDurationTrack.id])

        var crazyNote = TrackMarginalia(trackID: trackID, timestampSeconds: 10.0, note: "Extreme", createdAt: t1, updatedAt: t1)
        crazyNote.timestampSeconds = .nan
        var hugeNote = TrackMarginalia(trackID: trackID, timestampSeconds: 10.0, note: "Huge", createdAt: t1, updatedAt: t1)
        hugeNote.timestampSeconds = 1e30
        let md = MarginaliaExporter.markdown(track: extremeTrack, items: [crazyNote, hugeNote])
        XCTAssertTrue(md.contains("[00:00]"))
        XCTAssertTrue(md.contains("Huge"))

        let extremeBookmark = TrackBookmark(trackID: trackID, trackPath: "/a.flac", positionSeconds: 1e30, name: "Far")
        let mergedExtreme = SidecarMergeEngine.merge(
            local: SKS3SidecarBundle(originDeviceID: "mac", bookmarks: [extremeBookmark]),
            incoming: SKS3SidecarBundle(originDeviceID: "ios")
        )
        XCTAssertEqual(mergedExtreme.bookmarks.count, 1)

        // 5) Case-insensitive hearing_dose_daily tombstone deletion & mixed-case UUID SQLite safety
        try await db.upsertHearingDoseDaily(HearingDoseDailyRecord(dayKey: " 2026-12-21 ", listeningSeconds: 600, estimatedEquivalentSPLdB: 75, nioshDosePercent: 2, whoDosePercent: 5, updatedAt: t1))
        try await db.applyMergedSidecarBundle(SKS3SidecarBundle(
            originDeviceID: "mac",
            tombstones: [SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.hearingDose, entityID: "2026-12-21", deletedAt: t1.addingTimeInterval(60))]
        ))
        let remainingDose = try await db.fetchHearingDoseDailyHistory(limit: 10)
        XCTAssertTrue(remainingDose.isEmpty, "hearing_dose_daily tombstone must match LOWER(TRIM(day_key))")

        // Mixed-case duplicate UUID rows in saved_queues must NOT crash applyMergedSidecarBundle
        let dupQueueID = UUID()
        let lowerUUID = dupQueueID.uuidString.lowercased()
        let upperUUID = dupQueueID.uuidString.uppercased()
        try await db.execute("""
        INSERT INTO saved_queues (id, name, track_ids_json, current_index, current_position_seconds, updated_at)
        VALUES ('\(lowerUUID)', 'Lower Queue', '[]', 0, 0, \(t1.timeIntervalSince1970));
        INSERT INTO saved_queues (id, name, track_ids_json, current_index, current_position_seconds, updated_at)
        VALUES ('\(upperUUID)', 'Upper Queue', '[]', 0, 0, \(t1.timeIntervalSince1970 + 10));
        """)
        try await db.applyMergedSidecarBundle(SKS3SidecarBundle(
            originDeviceID: "mac",
            savedQueues: [SavedQueue(id: dupQueueID, name: "Newer Queue", trackIDs: [], updatedAt: t1.addingTimeInterval(20))]
        ))
        let queuesAfter = try await db.fetchSavedQueues()
        XCTAssertTrue(queuesAfter.contains { $0.name == "Newer Queue" })
    }
}
