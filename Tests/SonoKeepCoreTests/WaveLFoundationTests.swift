import Foundation
import SQLite3
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore

final class WaveLFoundationTests: XCTestCase {

    // MARK: - L1: Edition Normalizer, Matcher, Pairing & Diff

    func testEditionTitleNormalizerStripsEditionSuffixesAndPreservesRealTitles() {
        let cases: [(raw: String, expectedBase: String)] = [
            ("Kind of Blue (2014 Remaster)", "Kind of Blue"),
            ("Kind of Blue (Remastered 2011)", "Kind of Blue"),
            ("Rumours [Deluxe Edition]", "Rumours"),
            ("Aja (24-96)", "Aja"),
            ("Aja (24-bit/96kHz)", "Aja"),
            ("Pet Sounds (Mono)", "Pet Sounds"),
            ("Pet Sounds (Stereo Mix)", "Pet Sounds"),
            ("Dark Side of the Moon (50th Anniversary Edition)", "Dark Side of the Moon"),
            ("Abraxas (MFSL)", "Abraxas"),
            ("Brothers in Arms (SACD)", "Brothers in Arms"),
            ("Blue (Vinyl Rip)", "Blue"),
            ("So What - 2014 Remaster", "So What"),
            ("So What - Remastered", "So What"),
            // Standalone titles that look like qualifiers must NEVER be emptied!
            ("Remaster", "Remaster"),
            ("Deluxe", "Deluxe"),
            ("Mono", "Mono"),
        ]

        for (raw, expected) in cases {
            XCTAssertEqual(
                EditionTitleNormalizer.strippedTitle(raw),
                expected,
                "Unexpected stripped title for '\(raw)'"
            )
        }
        XCTAssertNotNil(EditionTitleNormalizer.editionQualifier("Kind of Blue (2014 Remaster)"))
        XCTAssertNil(EditionTitleNormalizer.editionQualifier("Remaster"))
    }

    func testEditionMatcherRanksByRecordingIDThenISRCThenFingerprintThenTitleAndPairsAlbums() {
        let ref = Track(
            filePath: "/music/1984/01.flac",
            audioFingerprint: "fp-same-audio",
            format: .flac,
            durationSeconds: 300.0,
            title: "Time",
            artists: ["Pink Floyd"],
            album: "The Dark Side of the Moon",
            trackNumber: 4,
            discNumber: 1,
            isrc: "GBAYE7300004",
            musicBrainzRecordingID: "mb-rec-1"
        )
        let byMB = Track(
            filePath: "/music/2011/01.flac",
            format: .flac,
            durationSeconds: 301.0,
            title: "Time (2011 Remaster)",
            artists: ["Pink Floyd"],
            album: "The Dark Side of the Moon (2011 Remaster)",
            musicBrainzRecordingID: "mb-rec-1"
        )
        let byISRC = Track(
            filePath: "/music/2003/01.flac",
            format: .flac,
            durationSeconds: 300.5,
            title: "Time (SACD)",
            artists: ["Pink Floyd"],
            album: "The Dark Side of the Moon",
            isrc: "gbaye7300004"
        )
        let byFP = Track(
            filePath: "/music/vinyl/01.flac",
            audioFingerprint: "fp-same-audio",
            format: .flac,
            durationSeconds: 302.0,
            title: "Time [Vinyl Rip]",
            artists: ["Pink Floyd"],
            album: "DSOTM"
        )
        let byTitle = Track(
            filePath: "/music/2023/01.flac",
            format: .flac,
            durationSeconds: 302.5,
            title: "Time (50th Anniversary Edition)",
            artists: ["Pink Floyd"],
            album: "DSOTM"
        )
        let tooFarDuration = Track(
            filePath: "/music/live/01.flac",
            format: .flac,
            durationSeconds: 340.0,
            title: "Time (2011 Remaster)",
            artists: ["Pink Floyd"],
            album: "Live"
        )

        let candidates = EditionMatcher.findCandidates(
            for: ref,
            in: [ref, tooFarDuration, byTitle, byFP, byISRC, byMB]
        )
        XCTAssertEqual(candidates.map(\.track.id), [byMB.id, byISRC.id, byFP.id, byTitle.id])
        XCTAssertEqual(candidates.map(\.confidence), [.recordingID, .isrc, .fingerprint, .normalizedTitleAndDuration])

        // Album pairing preserves bonus tracks as unpaired rather than forcing mismatches.
        let a1 = Track(filePath: "/a/1.flac", format: .flac, durationSeconds: 200, title: "Speak to Me", artists: ["Pink Floyd"], trackNumber: 1, discNumber: 1, musicBrainzRecordingID: "rec-a1")
        let a2 = Track(filePath: "/a/2.flac", format: .flac, durationSeconds: 240, title: "Breathe", artists: ["Pink Floyd"], trackNumber: 2, discNumber: 1)
        let b1 = Track(filePath: "/b/1.flac", format: .flac, durationSeconds: 200, title: "Speak to Me (2011 Remaster)", artists: ["Pink Floyd"], trackNumber: 1, discNumber: 1, musicBrainzRecordingID: "rec-a1")
        let b2 = Track(filePath: "/b/2.flac", format: .flac, durationSeconds: 241, title: "Breathe (2011 Remaster)", artists: ["Pink Floyd"], trackNumber: 2, discNumber: 1)
        let bBonus = Track(filePath: "/b/3.flac", format: .flac, durationSeconds: 310, title: "Breathe (Live Wembley 1974)", artists: ["Pink Floyd"], trackNumber: 1, discNumber: 2)

        let pairing = EditionMatcher.pairAlbums(editionA: [a1, a2], editionB: [b1, b2, bBonus])
        XCTAssertEqual(pairing.rows.count, 2)
        XCTAssertEqual(pairing.partner(ofTrackA: a1.id), b1.id)
        XCTAssertEqual(pairing.partner(ofTrackA: a2.id), b2.id)
        XCTAssertTrue(pairing.unpairedFromA.isEmpty)
        XCTAssertEqual(pairing.unpairedFromB, [bBonus.id])
        XCTAssertFalse(pairing.isComplete)
    }

    func testEditionDiffVerdictsNormalizedDeltaSpectralTiltAndAlignmentMapping() {
        let flatLTAS = Array(repeating: -20.0, count: ThirdOctaveBands.count)
        let editionA = MasterFingerprint(
            integratedLUFS: -14.0,
            loudnessRangeLU: 9.5,
            truePeakDBTP: -1.0,
            samplePeakDBFS: -1.1,
            dynamicRangeDR: 12.0,
            crestFactorDB: 14.0,
            peakToLoudnessRatioDB: 13.0,
            clippedRunCount: 0,
            dcOffset: 0,
            stereoCorrelation: 0.72,
            sideMidRatioDB: -6.0,
            amplitudeHistogramBins: Array(repeating: 0.001, count: MasterFingerprint.histogramBinCount),
            ltasThirdOctaveDB: flatLTAS,
            shortTermLUFSTimeline: [-14, -14, -14],
            alignmentEnvelope100Hz: [0.1, 0.2, 0.1],
            durationSeconds: 180,
            sampleRate: 44_100,
            channels: 2
        )

        // 1. Same master, different encoding
        let sameDiff = EditionDiff.compute(editionA: editionA, editionB: editionA, alignment: .identity)
        XCTAssertTrue(sameDiff.verdicts.contains(where: { $0.kind == .sameMasterDifferentEncoding }))
        XCTAssertEqual(sameDiff.loudnessMatchGainDbForB, 0.0, accuracy: 1e-6)
        XCTAssertEqual(sameDiff.spectralTiltDBPerOctave, 0.0, accuracy: 1e-6)

        // 2. Loud brickwalled bright remaster (+4.1 LU louder, DR 12 -> 6, clipped runs, brighter highs)
        var brightLTAS = flatLTAS.enumerated().map { idx, val -> Double in
            let octaves = ThirdOctaveBands.octavesFromReference(index: idx)
            return val + 4.1 + (octaves * 0.8)
        }
        // Extra presence lift at 2-5 kHz
        for idx in ThirdOctaveBands.indices(from: 2_000, through: 5_000) {
            brightLTAS[idx] += 2.3
        }
        let editionB = MasterFingerprint(
            integratedLUFS: -9.9,
            loudnessRangeLU: 4.5,
            truePeakDBTP: 0.4,
            samplePeakDBFS: 0.0,
            dynamicRangeDR: 6.0,
            crestFactorDB: 8.0,
            peakToLoudnessRatioDB: 10.3,
            clippedRunCount: 1_284,
            dcOffset: 0,
            stereoCorrelation: 0.70,
            sideMidRatioDB: -5.8,
            amplitudeHistogramBins: Array(repeating: 0.004, count: MasterFingerprint.histogramBinCount),
            ltasThirdOctaveDB: brightLTAS,
            shortTermLUFSTimeline: [-10, -10, -10],
            alignmentEnvelope100Hz: [0.1, 0.2, 0.1],
            durationSeconds: 180,
            sampleRate: 96_000,
            channels: 2
        )

        let alignment = EditionAlignmentResult(offsetSeconds: 0.412, speedDriftPPM: 3_000, confidence: 7.5)
        XCTAssertTrue(alignment.isReliable)
        XCTAssertEqual(alignment.mappedPositionInB(fromA: 100.0), 100.0 + 0.412 + 0.3, accuracy: 1e-6)
        XCTAssertEqual(alignment.mappedPositionInA(fromB: alignment.mappedPositionInB(fromA: 100.0)), 100.0, accuracy: 1e-6)

        let remasterDiff = EditionDiff.compute(editionA: editionA, editionB: editionB, alignment: alignment)
        XCTAssertEqual(remasterDiff.deltaIntegratedLU, 4.1, accuracy: 1e-6)
        XCTAssertEqual(remasterDiff.loudnessMatchGainDbForB, -4.1, accuracy: 1e-6)
        XCTAssertEqual(remasterDiff.deltaDynamicRangeDR, -6.0, accuracy: 1e-6)
        XCTAssertGreaterThan(remasterDiff.spectralTiltDBPerOctave, 0.5, "Brighter highs must produce a positive dB/octave tilt")
        XCTAssertTrue(remasterDiff.verdicts.contains(where: { $0.kind == .remaster }))
        XCTAssertTrue(remasterDiff.verdicts.contains(where: { $0.kind == .clipped }))
        XCTAssertTrue(remasterDiff.verdicts.contains(where: { $0.kind == .speedOrSubBassShift }))
    }

    func testMasteringAtlasExactQuartilesAndCoverage() {
        let points: [MasteringAtlasAlbumPoint] = [
            MasteringAtlasAlbumPoint(albumKey: "a1", title: "A1", artist: "Art", year: 1984, medianDR: 12, medianLUFS: -15, trackCount: 10),
            MasteringAtlasAlbumPoint(albumKey: "a2", title: "A2", artist: "Art", year: 1984, medianDR: 14, medianLUFS: -16, trackCount: 8),
            MasteringAtlasAlbumPoint(albumKey: "a3", title: "A3", artist: "Art", year: 1984, medianDR: 16, medianLUFS: -17, trackCount: 9),
            MasteringAtlasAlbumPoint(albumKey: "a4", title: "A4", artist: "Art", year: 1984, medianDR: 10, medianLUFS: -14, trackCount: 11),
            MasteringAtlasAlbumPoint(albumKey: "b1", title: "B1", artist: "Art", year: 2014, medianDR: 6, medianLUFS: -8, trackCount: 10),
        ]
        let summary = MasteringAtlasBuilder.build(points: points, totalAlbumCount: 10, missingTrackCount: 40)
        XCTAssertEqual(summary.measuredAlbumCount, 5)
        XCTAssertEqual(summary.coverageRatio, 0.5, accuracy: 1e-6)
        XCTAssertTrue(summary.shouldOfferMeasurement, "Coverage below 60% must offer background scan")
        XCTAssertEqual(summary.yearBands.count, 2)

        let band1984 = try! XCTUnwrap(summary.yearBands.first(where: { $0.year == 1984 }))
        XCTAssertEqual(band1984.albumCount, 4)
        XCTAssertEqual(band1984.medianDR, 13.0, accuracy: 1e-6)
        XCTAssertEqual(band1984.q1DR, 11.5, accuracy: 1e-6)
        XCTAssertEqual(band1984.q3DR, 14.5, accuracy: 1e-6)
    }

    // MARK: - L2: HarmonicKey & HarmonicFlowPlanner

    func testHarmonicKeyParsingCompatibilityAndFlowPlannerDeterminism() {
        let am = try! XCTUnwrap(HarmonicKey.parse("A minor"))
        XCTAssertEqual(am.camelotCode, "8A")
        XCTAssertEqual(am.openKeyCode, "1m")
        XCTAssertEqual(am.shortName, "Am")
        XCTAssertEqual(HarmonicKey.parse("8A"), am)
        XCTAssertEqual(HarmonicKey.parse("1m"), am)
        XCTAssertEqual(HarmonicKey.parse("Am"), am)

        let cMaj = try! XCTUnwrap(HarmonicKey.parse("C major"))
        XCTAssertEqual(cMaj.camelotCode, "8B")
        XCTAssertEqual(am.compatibility(with: cMaj), .relative)

        let em = try! XCTUnwrap(HarmonicKey.parse("9A"))
        XCTAssertEqual(am.compatibility(with: em), .adjacentFifth)

        let bm = try! XCTUnwrap(HarmonicKey.parse("10A"))
        XCTAssertEqual(am.compatibility(with: bm), .energyLift)

        let fSharpMin = try! XCTUnwrap(HarmonicKey.parse("11A"))
        XCTAssertEqual(am.compatibility(with: fSharpMin), .clash)

        // All 24 keyIndex round-trips
        XCTAssertEqual(HarmonicKey.allKeys.count, 24)
        for key in HarmonicKey.allKeys {
            XCTAssertEqual(HarmonicKey(keyIndex: key.keyIndex), key)
        }

        // Flow planner determinism across steady, rise, arc
        let ids = (0..<6).map { _ in UUID() }
        let profiles = [
            HarmonicTrackProfile(trackID: ids[0], key: HarmonicKey.parse("8A"), keyConfidence: 0.9, tuningCents: 0, bpm: 120, bpmConfidence: 0.9, energy: 0.30),
            HarmonicTrackProfile(trackID: ids[1], key: HarmonicKey.parse("3B"), keyConfidence: 0.9, tuningCents: 0, bpm: 128, bpmConfidence: 0.9, energy: 0.90),
            HarmonicTrackProfile(trackID: ids[2], key: HarmonicKey.parse("9A"), keyConfidence: 0.9, tuningCents: 0, bpm: 122, bpmConfidence: 0.9, energy: 0.50),
            HarmonicTrackProfile(trackID: ids[3], key: HarmonicKey.parse("8B"), keyConfidence: 0.9, tuningCents: 0, bpm: 121, bpmConfidence: 0.9, energy: 0.40),
            HarmonicTrackProfile(trackID: ids[4], key: HarmonicKey.parse("10A"), keyConfidence: 0.9, tuningCents: 0, bpm: 125, bpmConfidence: 0.9, energy: 0.75),
            HarmonicTrackProfile(trackID: ids[5], key: HarmonicKey.parse("7A"), keyConfidence: 0.9, tuningCents: 0, bpm: 118, bpmConfidence: 0.9, energy: 0.20),
        ]

        for shape in HarmonicFlowShape.allCases {
            let plan1 = HarmonicFlowPlanner.plan(profiles: profiles, startingWith: ids[0], shape: shape, seed: 42)
            let plan2 = HarmonicFlowPlanner.plan(profiles: profiles, startingWith: ids[0], shape: shape, seed: 42)
            XCTAssertEqual(plan1, plan2, "Flow planner must be strictly deterministic for fixed seed")
            XCTAssertEqual(plan1.orderedTrackIDs.first, ids[0])
            XCTAssertEqual(plan1.orderedIndices.count, profiles.count)
            XCTAssertEqual(Set(plan1.orderedIndices), Set(0..<profiles.count))
            XCTAssertEqual(plan1.orderedIndices.map { profiles[$0].trackID }, plan1.orderedTrackIDs)
            XCTAssertEqual(Set(plan1.orderedTrackIDs), Set(ids))
            XCTAssertEqual(plan1.transitions.count, ids.count - 1)
            XCTAssertTrue(plan1.transitions.allSatisfy { !$0.reason.isEmpty })
        }
    }

    func testHarmonicFlowPlannerPreservesDuplicateOccurrencesAndOrderedIndices() throws {
        let idA = UUID()
        let idB = UUID()
        let idC = UUID()
        let profiles = [
            HarmonicTrackProfile(trackID: idA, key: HarmonicKey.parse("8A"), bpm: 120, energy: 0.30),
            HarmonicTrackProfile(trackID: idB, key: HarmonicKey.parse("9A"), bpm: 122, energy: 0.55),
            HarmonicTrackProfile(trackID: idB, key: HarmonicKey.parse("9A"), bpm: 122, energy: 0.55),
            HarmonicTrackProfile(trackID: idC, key: HarmonicKey.parse("10A"), bpm: 124, energy: 0.80),
        ]

        for shape in HarmonicFlowShape.allCases {
            let plan = HarmonicFlowPlanner.plan(profiles: profiles, startingWith: idA, shape: shape, seed: 7)
            XCTAssertEqual(plan.orderedIndices.count, 4)
            XCTAssertEqual(Set(plan.orderedIndices), Set(0..<4), "orderedIndices must be an exact permutation of 0..<4")
            XCTAssertEqual(plan.orderedTrackIDs.count, 4)
            XCTAssertEqual(plan.orderedTrackIDs, plan.orderedIndices.map { profiles[$0].trackID })
            XCTAssertEqual(plan.orderedTrackIDs.first, idA)
            XCTAssertEqual(plan.orderedTrackIDs.filter { $0 == idB }.count, 2, "Both occurrences of B must be preserved")
            XCTAssertEqual(plan.transitions.count, 3)

            // Verify Codable round-trip preserves orderedIndices cleanly.
            let encoded = try JSONEncoder().encode(plan)
            let decoded = try JSONDecoder().decode(HarmonicFlowPlan.self, from: encoded)
            XCTAssertEqual(decoded, plan)
        }
    }

    func testHarmonicFlowPlannerScalesToTwoThousandProfilesWithONMemory() {
        let count = 2_000
        let allKeys = HarmonicKey.allKeys
        let sharedDuplicateID = UUID()
        let profiles: [HarmonicTrackProfile] = (0..<count).map { idx in
            let id = (idx % 250 == 0) ? sharedDuplicateID : UUID()
            let key: HarmonicKey? = (idx % 17 == 0) ? nil : allKeys[idx % allKeys.count]
            let bpm: Double? = (idx % 23 == 0) ? nil : Double(95 + (idx * 7) % 45)
            let energy = Double((idx * 37) % 100) / 100.0
            return HarmonicTrackProfile(trackID: id, key: key, bpm: bpm, energy: energy)
        }

        let started = Date()
        let plan1 = HarmonicFlowPlanner.plan(profiles: profiles, startingWith: profiles[0].trackID, shape: .arc, seed: 1_337)
        let elapsed = Date().timeIntervalSince(started)
        let plan2 = HarmonicFlowPlanner.plan(profiles: profiles, startingWith: profiles[0].trackID, shape: .arc, seed: 1_337)

        XCTAssertEqual(plan1, plan2, "Large-queue harmonic planning must remain strictly deterministic")
        XCTAssertEqual(plan1.orderedIndices.count, count)
        XCTAssertEqual(Set(plan1.orderedIndices), Set(0..<count))
        XCTAssertEqual(plan1.orderedTrackIDs.count, count)
        XCTAssertEqual(plan1.orderedTrackIDs, plan1.orderedIndices.map { profiles[$0].trackID })
        XCTAssertEqual(plan1.orderedIndices.first, 0)
        XCTAssertEqual(plan1.transitions.count, count - 1)
        XCTAssertLessThan(elapsed, timeLimit(5), "O(N)-memory bounded planner should plan 2,000 tracks quickly")
    }

    // MARK: - L3: AlbumSessionPlanner, Heard in Full & ArchiveEditionRenderer

    func testAlbumSessionPlannerOptimalPartitionHeardInFullRulesAndIndexRender() throws {
        // 6 tracks totaling 40 minutes -> Vinyl LP12 (22 min max/side) splits optimally into 2 balanced sides (20 + 20)
        let durations: [Double] = [420, 360, 420, 480, 360, 360] // 20:00 + 20:00
        let entries = durations.map { AlbumSessionEntry(trackID: UUID(), durationSeconds: $0, discNumber: 1) }
        let vinylPlan = AlbumSessionPlanner.plan(entries: entries, medium: .vinylLP12)
        XCTAssertEqual(vinylPlan.sides.count, 2)
        XCTAssertEqual(vinylPlan.sides[0].label, "Side A")
        XCTAssertEqual(vinylPlan.sides[1].label, "Side B")
        XCTAssertEqual(vinylPlan.longestSideSeconds, 1_200, accuracy: 1e-6)
        XCTAssertFalse(vinylPlan.exceedsCapacity)

        let remaining = vinylPlan.remainingSecondsOnSide(forTrackID: entries[0].trackID, elapsedInTrack: 120)
        XCTAssertEqual(remaining ?? -1, 1_080, accuracy: 1e-6)

        // CD medium respects disc boundaries
        let discEntries = [
            AlbumSessionEntry(trackID: UUID(), durationSeconds: 300, discNumber: 1),
            AlbumSessionEntry(trackID: UUID(), durationSeconds: 300, discNumber: 2),
        ]
        let cdPlan = AlbumSessionPlanner.plan(entries: discEntries, medium: .cd)
        XCTAssertEqual(cdPlan.sides.count, 2)
        XCTAssertEqual(cdPlan.sides[0].label, "Disc 1")
        XCTAssertEqual(cdPlan.sides[1].label, "Disc 2")

        // Heard in Full: passes when all tracks reach >= 90% in order with a 2-hour pause
        let t0 = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01
        let priorState = AlbumSessionPlaybackState(shuffleEnabled: true, crossfadeEnabled: true, skipSilenceEnabled: true, repeatMode: "all")
        var tracker = AlbumSessionTracker(
            albumKey: "pink floyd||dark side",
            albumTitle: "The Dark Side of the Moon",
            albumArtist: "Pink Floyd",
            plan: vinylPlan,
            startedAt: t0,
            previousPlaybackState: priorState,
            signalPathSummary: "FLAC 24/96 → Hugo 2 · bit-perfect throughout"
        )
        XCTAssertEqual(tracker.sessionPlaybackState, .sessionLocked)
        XCTAssertEqual(tracker.restoredPlaybackState, priorState)

        func playContiguously(
            tracker: inout AlbumSessionTracker,
            entry: AlbumSessionEntry,
            clock: inout Date,
            targetFraction: Double,
            pauseAtSeconds: Double? = nil,
            pauseDuration: TimeInterval = 0
        ) {
            tracker.trackStarted(entry.trackID, at: clock)
            let targetSeconds = entry.durationSeconds * targetFraction
            var pos = 0.0
            var paused = false
            while pos + 1e-9 < targetSeconds {
                let step = min(5.0, targetSeconds - pos)
                pos += step
                clock = clock.addingTimeInterval(step)
                tracker.progress(entry.trackID, positionSeconds: pos, durationSeconds: entry.durationSeconds, at: clock)
                if !paused, let pauseMark = pauseAtSeconds, pos >= pauseMark {
                    paused = true
                    tracker.paused(at: clock)
                    clock = clock.addingTimeInterval(pauseDuration)
                    tracker.resumed(at: clock)
                }
            }
            let remaining = max(0, entry.durationSeconds - pos)
            clock = clock.addingTimeInterval(remaining)
        }

        var clock = t0
        for (idx, entry) in entries.enumerated() {
            if idx == 3 {
                playContiguously(
                    tracker: &tracker,
                    entry: entry,
                    clock: &clock,
                    targetFraction: 0.92,
                    pauseAtSeconds: 60.0,
                    pauseDuration: 2 * 3600 // 2h pause (< 6h allowed)
                )
            } else {
                playContiguously(tracker: &tracker, entry: entry, clock: &clock, targetFraction: 0.92)
            }
        }
        let fullRecord = tracker.finish(at: clock)
        XCTAssertTrue(fullRecord.heardInFull)
        XCTAssertEqual(fullRecord.tracksHeard, 6)
        XCTAssertEqual(fullRecord.skipped, 0)
        XCTAssertEqual(fullRecord.sideBreaks, 1)

        // Skip invalidates Heard in Full
        var skipTracker = AlbumSessionTracker(
            albumKey: "k", albumTitle: "T", albumArtist: "A", plan: vinylPlan,
            startedAt: t0, previousPlaybackState: priorState
        )
        skipTracker.trackStarted(entries[0].trackID, at: t0)
        skipTracker.skipped(entries[0].trackID, at: t0.addingTimeInterval(30))
        let skippedRecord = skipTracker.finish(at: t0.addingTimeInterval(60))
        XCTAssertFalse(skippedRecord.heardInFull)
        XCTAssertEqual(skippedRecord.skipped, 1)

        // Pause >= 6 hours invalidates Heard in Full even when all tracks are heard contiguously
        var longPauseTracker = AlbumSessionTracker(
            albumKey: "k", albumTitle: "T", albumArtist: "A", plan: vinylPlan,
            startedAt: t0, previousPlaybackState: priorState
        )
        var c2 = t0
        for (idx, entry) in entries.enumerated() {
            if idx == 1 {
                longPauseTracker.trackStarted(entry.trackID, at: c2)
                longPauseTracker.paused(at: c2)
                c2 = c2.addingTimeInterval(6 * 3600 + 60)
                longPauseTracker.resumed(at: c2)
            }
            playContiguously(tracker: &longPauseTracker, entry: entry, clock: &c2, targetFraction: 0.95)
        }
        let longPauseRecord = longPauseTracker.finish(at: c2)
        XCTAssertEqual(longPauseRecord.tracksHeard, 6)
        XCTAssertFalse(longPauseRecord.heardInFull)

        // ArchiveEditionRenderer Heard in Full Index PNG (free standard fallback enforced when hasStudioPass = false)
        let indexEntries = HeardInFullIndexEntry.entries(from: [fullRecord, skippedRecord])
        XCTAssertEqual(indexEntries.count, 1)
        let pngData = try ArchiveEditionRenderer.renderHeardInFullIndexPNGData(
            year: 2026,
            entries: indexEntries,
            treatment: .archivePaper,
            format: .portrait,
            hasStudioPass: false
        )
        XCTAssertNotNil(pngData)
        XCTAssertGreaterThan(pngData?.count ?? 0, 1_000)
    }

    func testAlbumSessionTrackerRejectsDirectSeekAndAcceptsContiguousPlayback() {
        let entry = AlbumSessionEntry(trackID: UUID(), durationSeconds: 480.0, discNumber: 1)
        let plan = AlbumSessionPlanner.plan(entries: [entry], medium: .cd)
        let t0 = Date(timeIntervalSince1970: 1_767_225_600)
        let priorState = AlbumSessionPlaybackState(shuffleEnabled: false, crossfadeEnabled: false, skipSilenceEnabled: false, repeatMode: "off")

        // 1. Direct seek from 0s straight to 91% (437s / 480s) must NOT qualify Heard in Full.
        var seekTracker = AlbumSessionTracker(
            albumKey: "seek||test",
            albumTitle: "Seek Test",
            albumArtist: "Tester",
            plan: plan,
            startedAt: t0,
            previousPlaybackState: priorState
        )
        seekTracker.trackStarted(entry.trackID, at: t0)
        seekTracker.progress(entry.trackID, positionSeconds: 0.0, durationSeconds: 480.0, at: t0)
        seekTracker.progress(entry.trackID, positionSeconds: 437.0, durationSeconds: 480.0, at: t0.addingTimeInterval(1.0))
        XCTAssertEqual(seekTracker.accumulatedHeardSeconds(for: entry.trackID), 0.0, accuracy: 1e-6)
        let seekRecord = seekTracker.finish(at: t0.addingTimeInterval(2.0))
        XCTAssertFalse(seekRecord.heardInFull)
        XCTAssertEqual(seekRecord.tracksHeard, 0)

        // 2. First sample already at 91% (without an initial 0s tick) must also NOT qualify.
        var coldSeekTracker = AlbumSessionTracker(
            albumKey: "seek||cold",
            albumTitle: "Cold Seek",
            albumArtist: "Tester",
            plan: plan,
            startedAt: t0,
            previousPlaybackState: priorState
        )
        coldSeekTracker.trackStarted(entry.trackID, at: t0)
        coldSeekTracker.progress(entry.trackID, positionSeconds: 437.0, durationSeconds: 480.0, at: t0.addingTimeInterval(1.0))
        XCTAssertFalse(coldSeekTracker.finish(at: t0.addingTimeInterval(2.0)).heardInFull)

        // 3. Rapid seek-stepping (+6s every 0.1s wall time) must also be blocked by wall-time cap.
        var rapidSkipTracker = AlbumSessionTracker(
            albumKey: "seek||rapid",
            albumTitle: "Rapid Skip",
            albumArtist: "Tester",
            plan: plan,
            startedAt: t0,
            previousPlaybackState: priorState
        )
        rapidSkipTracker.trackStarted(entry.trackID, at: t0)
        var rapidClock = t0
        for step in stride(from: 6.0, through: 480.0, by: 6.0) {
            rapidClock = rapidClock.addingTimeInterval(0.1)
            rapidSkipTracker.progress(entry.trackID, positionSeconds: step, durationSeconds: 480.0, at: rapidClock)
        }
        XCTAssertFalse(rapidSkipTracker.finish(at: rapidClock.addingTimeInterval(1.0)).heardInFull)

        // 4. Genuine contiguous playback in <= 5s increments across >= 90% MUST qualify Heard in Full.
        var genuineTracker = AlbumSessionTracker(
            albumKey: "genuine||test",
            albumTitle: "Genuine Listen",
            albumArtist: "Tester",
            plan: plan,
            startedAt: t0,
            previousPlaybackState: priorState
        )
        genuineTracker.trackStarted(entry.trackID, at: t0)
        var clock = t0
        for pos in stride(from: 5.0, through: 440.0, by: 5.0) {
            clock = clock.addingTimeInterval(5.0)
            genuineTracker.progress(entry.trackID, positionSeconds: pos, durationSeconds: 480.0, at: clock)
        }
        XCTAssertGreaterThanOrEqual(genuineTracker.accumulatedHeardSeconds(for: entry.trackID), 432.0)
        let genuineRecord = genuineTracker.finish(at: clock.addingTimeInterval(40.0))
        XCTAssertTrue(genuineRecord.heardInFull)
        XCTAssertEqual(genuineRecord.tracksHeard, 1)
        XCTAssertEqual(genuineRecord.skipped, 0)
    }

    // MARK: - L4: PhysicalEdition & Discogs RFC 4180 CSV Importer

    func testDiscogsRFC4180CSVImportMatchingAndShelfRoundTrip() throws {
        // UTF-8 BOM + CRLF + quoted commas + escaped quotes + embedded newline + Discogs headers + custom grades
        let bom = "\u{FEFF}"
        let csv = bom + [
            "Catalog#,Artist,Title,Label,Format,Rating,Released,release_id,CollectionFolder,Date Added,Collection Notes,Collection Media Condition,Collection Sleeve Condition,Barcode",
            "\"CDP 7 46001 2\",\"Pink Floyd\",\"The Dark Side of the Moon\",\"Harvest, EMI\",\"CD, Album, Reissue\",5,1984,123456,\"Uncategorized\",2025-01-12 10:00:00,\"Original \"\"black triangle\"\" pressing\nLine 2 note\",\"Near Mint (NM or M-)\",\"Very Good Plus (VG+)\",\"077774600125\"",
            "\"BN 81595\",\"Cannonball Adderley\",\"Somethin' Else\",\"Blue Note\",\"LP, Album, 180g\",5,1958,789012,\"Jazz\",2025-02-01 09:00:00,\"Stereo pressing\",\"Mint (M)\",\"Near Mint (NM or M-)\",\"\"",
        ].joined(separator: "\r\n")

        let track1 = Track(
            filePath: "/music/dsotm/01.flac",
            format: .flac,
            title: "Speak to Me",
            artists: ["Pink Floyd"],
            album: "The Dark Side of the Moon",
            albumArtists: ["Pink Floyd"],
            barcode: "077774600125",
            catalogNumber: "CDP 7 46001 2"
        )
        let result = try DiscogsCollectionCSVImporter.importCollection(csvText: csv, libraryTracks: [track1])
        XCTAssertEqual(result.editions.count, 2)
        XCTAssertEqual(result.matches.count, 1)
        XCTAssertEqual(result.matches[0].method, .barcode)
        XCTAssertEqual(result.matches[0].trackIDs, [track1.id])
        XCTAssertEqual(result.unmatchedEditionIDs.count, 1, "Unmatched Discogs row must remain as stand-alone physical edition")

        let cdEdition = try XCTUnwrap(result.editions.first(where: { $0.discogsReleaseID == "123456" }))
        XCTAssertEqual(cdEdition.format, .cd)
        XCTAssertEqual(cdEdition.mediaGrade, .nearMint)
        XCTAssertEqual(cdEdition.sleeveGrade, .veryGoodPlus)
        XCTAssertEqual(cdEdition.label, "Harvest, EMI")
        XCTAssertTrue(cdEdition.notes?.contains("\"black triangle\"") == true)
        XCTAssertTrue(cdEdition.notes?.contains("Line 2 note") == true)

        let lpEdition = try XCTUnwrap(result.editions.first(where: { $0.discogsReleaseID == "789012" }))
        XCTAssertEqual(lpEdition.format, .lp12)
        XCTAssertEqual(lpEdition.mediaGrade, .mint)

        // Full SonoKeep CSV & JSON round-trip
        let exportedCSV = PhysicalShelfExporter.exportCSV(editions: result.editions, links: result.links)
        let reimportedCSV = try PhysicalShelfExporter.importCSV(exportedCSV)
        XCTAssertEqual(reimportedCSV.editions.count, result.editions.count)
        XCTAssertEqual(reimportedCSV.links.count, result.links.count)

        let exportedJSON = try PhysicalShelfExporter.exportJSON(editions: result.editions, links: result.links)
        let reimportedJSON = try PhysicalShelfExporter.importJSON(exportedJSON)
        XCTAssertEqual(reimportedJSON.editions, result.editions)
        XCTAssertEqual(reimportedJSON.links, result.links)
    }

    // MARK: - SQLite Wave L Side Tables (Fresh Create + Existing v7 Fast-Path Reopen)

    func testWaveLSideTablesCreatedOnFreshAndReopenedV7DatabaseWithCRUDAndMasteringAtlas() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveLDB-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("library.sqlite")

        // 1. Fresh DB create
        do {
            let db = try LibraryDatabase(url: dbURL)
            let track = Track(
                filePath: "/music/test.flac",
                fileSize: 12_345,
                format: .flac,
                durationSeconds: 240,
                replayGainTrackDb: -2.0,
                dynamicRangeDR: 13,
                title: "So What",
                artists: ["Miles Davis"],
                album: "Kind of Blue",
                albumArtists: ["Miles Davis"],
                year: 1959,
                originalYear: 1959
            )
            try await db.upsertTracks([track])

            let harmonic = TrackHarmonicAnalysis(
                trackID: track.id,
                fileSize: 12_345,
                modificationTime: 1_700_000_000,
                key: HarmonicKey.parse("7A"),
                confidence: 0.88,
                secondKey: HarmonicKey.parse("7B"),
                tuningCents: -8.5,
                bpm: 136.0,
                bpmConfidence: 0.91
            )
            try await db.upsertHarmonicAnalysis(harmonic)
            let fetchedHarmonic = try await db.fetchHarmonicAnalysis(trackID: track.id)
            XCTAssertEqual(fetchedHarmonic?.key, HarmonicKey.parse("7A"))
            XCTAssertEqual(fetchedHarmonic?.tuningCents ?? 0, -8.5, accuracy: 1e-6)
            let missingCount = try await db.countTracksMissingHarmonicAnalysis()
            XCTAssertEqual(missingCount, 0)

            let session = AlbumSessionRecord(
                albumKey: "miles davis||kind of blue",
                albumTitle: "Kind of Blue",
                albumArtist: "Miles Davis",
                medium: .vinylLP12,
                startedAt: Date(timeIntervalSince1970: 1_767_225_600),
                endedAt: Date(timeIntervalSince1970: 1_767_228_300),
                tracksHeard: 5,
                tracksTotal: 5,
                skipped: 0,
                sideBreaks: 1,
                heardInFull: true,
                listenedSeconds: 2_700,
                longestPauseSeconds: 0,
                signalPathSummary: "FLAC 24/192 → CoreAudio Exclusive"
            )
            try await db.insertAlbumSession(session)
            let heardCount = try await db.fetchHeardInFullCount(year: 2026, calendar: Calendar(identifier: .gregorian))
            XCTAssertEqual(heardCount, 1)
            var older = session, unfinished = session
            older.id = UUID()
            older.startedAt = session.startedAt.addingTimeInterval(-400 * 86_400)
            unfinished.id = UUID()
            unfinished.heardInFull = false
            try await db.insertAlbumSession(older)
            try await db.insertAlbumSession(unfinished)
            let ofAllYears = try await db.fetchSessionsHeardInFull()
            XCTAssertEqual(ofAllYears.map(\.id), [older.id, session.id])

            let edition = PhysicalEdition(
                albumKey: "miles davis||kind of blue",
                artist: "Miles Davis",
                title: "Kind of Blue",
                format: .lp12,
                label: "Columbia",
                catalogNumber: "CS 8163",
                releaseYear: 1959,
                matrixRunout: ["XSM 47326-1A", "XSM 47327-1C"],
                mediaGrade: .nearMint,
                sleeveGrade: .veryGoodPlus
            )
            try await db.upsertPhysicalEdition(edition)
            let link = PhysicalEditionLink(editionID: edition.id, trackID: track.id, role: .needleDrop)
            try await db.setPhysicalEditionLinks(editionID: edition.id, links: [link])
            let fetchedEditions = try await db.fetchAllPhysicalEditions()
            XCTAssertEqual(fetchedEditions.count, 1)
            XCTAssertEqual(fetchedEditions[0].matrixRunout, ["XSM 47326-1A", "XSM 47327-1C"])
            let fetchedLinks = try await db.fetchPhysicalEditionLinks(trackID: track.id)
            XCTAssertEqual(fetchedLinks.count, 1)
            XCTAssertEqual(fetchedLinks[0].role, .needleDrop)

            let atlas = try await db.fetchMasteringAtlasSummary()
            XCTAssertEqual(atlas.measuredAlbumCount, 1)
            XCTAssertEqual(atlas.points.first?.year, 1959)
            XCTAssertEqual(atlas.points.first?.medianDR ?? 0, 13.0, accuracy: 1e-6)
        }

        // 2. Simulate an existing pre-Wave-L v7 database by dropping the 4 side tables while keeping schema_version = 7
        var rawDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &rawDB), SQLITE_OK)
        let dropSQL = """
            DROP TABLE IF EXISTS physical_edition_links;
            DROP TABLE IF EXISTS physical_editions;
            DROP TABLE IF EXISTS album_sessions;
            DROP TABLE IF EXISTS track_harmonic_analysis;
        """
        XCTAssertEqual(sqlite3_exec(rawDB, dropSQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close(rawDB)

        // 3. Reopen through the v7 fast path — all 4 Wave L tables must be created idempotently!
        let reopened = try LibraryDatabase(url: dbURL)
        let reopenedEditions = try await reopened.fetchAllPhysicalEditions()
        XCTAssertTrue(reopenedEditions.isEmpty)
        let reopenedCount = try await reopened.fetchHeardInFullCount()
        XCTAssertEqual(reopenedCount, 0)
        let reopenedMissing = try await reopened.countTracksMissingHarmonicAnalysis()
        XCTAssertEqual(reopenedMissing, 1)
    }

    func testFetchSonicEnergiesRoundTripsStoredClampedAndChunkedValues() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveLSonic-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("library.sqlite")
        let db = try LibraryDatabase(url: dbURL)

        let empty = try await db.fetchSonicEnergies(trackIDs: [])
        XCTAssertTrue(empty.isEmpty)

        let idNormalA = UUID()
        let idNormalB = UUID()
        let idClampLow = UUID()
        let idClampHigh = UUID()
        let idNilEnergy = UUID()
        let idMissing = UUID()

        try await db.upsertSonicFeatures(SonicFeaturesRecord(trackID: idNormalA, vector: Data([1, 2]), bpm: 120, energy: 0.25))
        try await db.upsertSonicFeatures(SonicFeaturesRecord(trackID: idNormalB, vector: Data([3, 4]), bpm: 128, energy: 0.82))
        try await db.upsertSonicFeatures(SonicFeaturesRecord(trackID: idClampLow, vector: Data([5]), bpm: 90, energy: -0.3))
        try await db.upsertSonicFeatures(SonicFeaturesRecord(trackID: idClampHigh, vector: Data([6]), bpm: 140, energy: 1.45))
        try await db.upsertSonicFeatures(SonicFeaturesRecord(trackID: idNilEnergy, vector: Data([7]), bpm: 110, energy: nil))

        // Query across > 500 IDs (plus duplicates) to exercise chunked IN (...) batching.
        var queryIDs: [UUID] = [idNormalA, idClampLow, idNilEnergy, idMissing, idNormalA]
        queryIDs.append(contentsOf: (0..<540).map { _ in UUID() })
        queryIDs.append(contentsOf: [idNormalB, idClampHigh])

        let fetched = try await db.fetchSonicEnergies(trackIDs: queryIDs)
        XCTAssertEqual(fetched.count, 4)
        XCTAssertEqual(try XCTUnwrap(fetched[idNormalA]), 0.25, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(fetched[idNormalB]), 0.82, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(fetched[idClampLow]), 0.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(fetched[idClampHigh]), 1.0, accuracy: 1e-6)
        XCTAssertNil(fetched[idNilEnergy])
        XCTAssertNil(fetched[idMissing])
    }
}
