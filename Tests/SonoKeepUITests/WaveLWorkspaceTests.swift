import AppKit
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepUI
@testable import SonoKeepCore
@testable import SonoKeepAudio

@MainActor
final class WaveLWorkspaceTests: XCTestCase {

    // MARK: - L1: Edition Compare on Real WAV Pair -> Fingerprint, Alignment, Diff & ABX Propagation

    func testL1EditionCompareAnalyzesRealWAVPairAndPropagatesToABX() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveLL1-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let urlA = dir.appendingPathComponent("so_what_1984_original.wav")
        let urlB = dir.appendingPathComponent("so_what_2009_remaster.wav")

        // Real 10-second 48 kHz 16-bit stereo WAVs:
        // Edition A: dynamic original with irregular rhythmic transients, peaking around -4 dBFS, zero clipping.
        // Edition B: louder brickwalled remaster delayed by +0.25 s (+11 dB drive, hard clipped at full scale).
        try writeDynamicEditionWAV(to: urlA, sampleRate: 48_000, durationSeconds: 10.0, delaySeconds: 0.0, linearDrive: 0.52, hardClip: false)
        try writeDynamicEditionWAV(to: urlB, sampleRate: 48_000, durationSeconds: 10.25, delaySeconds: 0.25, linearDrive: 2.15, hardClip: true)

        let attrsA = try FileManager.default.attributesOfItem(atPath: urlA.path)
        let attrsB = try FileManager.default.attributesOfItem(atPath: urlB.path)

        let trackA = Track(
            filePath: urlA.path,
            fileSize: (attrsA[.size] as? NSNumber)?.int64Value ?? 0,
            dateModified: (attrsA[.modificationDate] as? Date) ?? Date(),
            format: .wav,
            codecName: "Linear PCM",
            sampleRate: 48_000,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 10.0,
            isLossless: true,
            replayGainTrackDb: nil,
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            trackNumber: 1,
            discNumber: 1,
            year: 1984,
            originalYear: 1959,
            catalogNumber: "CK 08163",
            recordLabel: "Columbia"
        )
        let trackB = Track(
            filePath: urlB.path,
            fileSize: (attrsB[.size] as? NSNumber)?.int64Value ?? 0,
            dateModified: (attrsB[.modificationDate] as? Date) ?? Date(),
            format: .wav,
            codecName: "Linear PCM",
            sampleRate: 48_000,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 10.25,
            isLossless: true,
            replayGainTrackDb: nil,
            title: "So What (2009 Remaster)",
            artists: ["Miles Davis"],
            album: "Kind of Blue (2009 Remaster)",
            albumArtists: ["Miles Davis"],
            trackNumber: 1,
            discNumber: 1,
            year: 2009,
            originalYear: 1959,
            catalogNumber: "88697 33552 2",
            recordLabel: "Columbia / Legacy"
        )

        let state = AppState(appDataDirectory: dir, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        state.preferences.hasCompletedOnboarding = true
        try await state.database.upsertTracks([trackA, trackB])
        await state.reloadTracksFromDatabase()

        // Verify candidate matcher finds Edition B from Edition A
        let candidates = await state.editionCandidates(for: trackA)
        XCTAssertTrue(candidates.contains(where: { $0.track.id == trackB.id }),
                      "EditionMatcher must discover the remaster candidate locally")

        // Run full streaming fingerprint + alignment + diff pipeline
        await state.analyzeEditionPair(trackA: trackA, trackB: trackB)

        XCTAssertFalse(state.editionCompareState.isAnalyzing)
        XCTAssertNil(state.editionCompareState.errorMessage)
        XCTAssertTrue(state.editionCompareState.isReady)

        let fpA = try XCTUnwrap(state.editionCompareState.fingerprintA)
        let fpB = try XCTUnwrap(state.editionCompareState.fingerprintB)
        let alignment = try XCTUnwrap(state.editionCompareState.alignment)
        let diff = try XCTUnwrap(state.editionCompareState.diff)

        XCTAssertGreaterThan(fpB.integratedLUFS, fpA.integratedLUFS + 3.0,
                             "Remaster must measure noticeably louder in BS.1770-4 integrated LUFS")
        XCTAssertGreaterThan(diff.deltaIntegratedLU, 3.0)
        XCTAssertEqual(diff.loudnessMatchGainDbForB, -diff.deltaIntegratedLU, accuracy: 1e-6)
        XCTAssertLessThan(diff.loudnessMatchGainDbForB, -3.0,
                          "Loudness match trim on louder B must be negative")
        XCTAssertGreaterThan(fpA.dynamicRangeDR, fpB.dynamicRangeDR,
                             "Dynamic original must preserve higher DR than brickwalled remaster")
        XCTAssertEqual(fpA.clippedRunCount, 0, "Dynamic original must have zero clipped runs")
        XCTAssertGreaterThan(fpB.clippedRunCount, 10, "Brickwalled remaster must detect clipped runs")
        XCTAssertEqual(alignment.offsetSeconds, 0.25, accuracy: 0.03,
                       "Envelope cross-correlation must recover the +0.25 s pregap offset")
        XCTAssertFalse(diff.verdicts.isEmpty, "Deterministic verdicts must describe the loudness/clipping difference")

        // Propagate measured override + alignment into ABX Comparator
        state.openABXForEditionCompare()
        XCTAssertEqual(state.destination, .eqAndDSP)
        XCTAssertEqual(state.eqConsoleTab, .abxComparator)
        let abxConfig = try XCTUnwrap(state.pendingABXSessionConfig)
        XCTAssertEqual(abxConfig.trackA.id, trackA.id)
        XCTAssertEqual(abxConfig.trackB.id, trackB.id)
        XCTAssertTrue(abxConfig.loudnessMatchEnabled)
        XCTAssertEqual(try XCTUnwrap(abxConfig.loudnessMatchOverrideDb), diff.loudnessMatchGainDbForB, accuracy: 1e-6)
        XCTAssertEqual(abxConfig.alignmentOffsetSeconds, alignment.offsetSeconds, accuracy: 1e-6)
        XCTAssertEqual(abxConfig.alignmentDriftPPM, alignment.speedDriftPPM, accuracy: 1e-6)
        XCTAssertNil(abxConfig.missingLoudnessMatchWarning,
                     "Measured fingerprint override must eliminate missing-loudness-match warning even without RG tags")

        let engine = ABXComparatorEngine()
        engine.startSession(config: abxConfig)
        XCTAssertEqual(engine.loudnessMatchGainDbForB, diff.loudnessMatchGainDbForB, accuracy: 1e-6)
        XCTAssertEqual(engine.alignedStartPosition(for: .b, fromPositionA: 2.0),
                       2.0 + alignment.offsetSeconds + (alignment.speedDriftPPM * 1e-6) * 2.0,
                       accuracy: 1e-6)
    }

    // MARK: - L2: Harmonic Flow Queue Reorder + Undo + Strict No-Auto-Tag-Mutation

    func testL2HarmonicFlowReordersQueueWithUndoAndNeverAutoMutatesTags() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveLL2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(appDataDirectory: dir, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        state.preferences.hasCompletedOnboarding = true

        // Seed 4 untagged tracks (musicalKey == nil, bpm == nil)
        let t1 = Track(filePath: "/Users/crate/01_intro.flac", format: .flac, durationSeconds: 260, isLossless: true, title: "Opening Pulse", artists: ["Nils Frahm"], album: "Crate Set")
        let t2 = Track(filePath: "/Users/crate/02_clash.flac", format: .flac, durationSeconds: 245, isLossless: true, title: "Distant Mode", artists: ["Floating Points"], album: "Crate Set")
        let t3 = Track(filePath: "/Users/crate/03_lift.flac", format: .flac, durationSeconds: 270, isLossless: true, title: "Fifth Ascent", artists: ["Jon Hopkins"], album: "Crate Set")
        let t4 = Track(filePath: "/Users/crate/04_rel.flac", format: .flac, durationSeconds: 255, isLossless: true, title: "Relative Warmth", artists: ["Four Tet"], album: "Crate Set")
        let tracks = [t1, t2, t3, t4]

        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()

        // Store on-device harmonic analyses in side table (never mutating Track tags!)
        let k8A = try XCTUnwrap(HarmonicKey.parse("8A"))
        let k3A = try XCTUnwrap(HarmonicKey.parse("3A"))
        let k9A = try XCTUnwrap(HarmonicKey.parse("9A"))
        let k8B = try XCTUnwrap(HarmonicKey.parse("8B"))

        let analyses: [TrackHarmonicAnalysis] = [
            TrackHarmonicAnalysis(trackID: t1.id, key: k8A, confidence: 0.72, secondKey: k8B, tuningCents: -4.0, bpm: 120.0, bpmConfidence: 0.88),
            TrackHarmonicAnalysis(trackID: t2.id, key: k3A, confidence: 0.68, secondKey: nil, tuningCents: 0.0, bpm: 128.0, bpmConfidence: 0.85),
            TrackHarmonicAnalysis(trackID: t3.id, key: k9A, confidence: 0.74, secondKey: k8A, tuningCents: -2.0, bpm: 121.0, bpmConfidence: 0.90),
            TrackHarmonicAnalysis(trackID: t4.id, key: k8B, confidence: 0.70, secondKey: k8A, tuningCents: -3.0, bpm: 120.5, bpmConfidence: 0.87)
        ]
        try await state.database.upsertHarmonicAnalyses(analyses)
        await state.loadHarmonicAnalyses(for: tracks.map(\.id))

        // Populate queue in clashing order: [8A, 3A, 9A, 8B]
        let originalOrder = [t1.id, t2.id, t3.id, t4.id]
        state.queueManager.replaceQueue(originalOrder, startAt: 0, tracksByID: state.tracksByID, preserveOrder: true)
        state.syncQueueSnapshot()
        XCTAssertEqual(state.queueTrackIDs, originalOrder)

        // Arrange Queue by Harmonic Flow
        let plan = try XCTUnwrap(state.arrangeQueueByHarmonicFlow(shape: .steady))
        XCTAssertEqual(plan.orderedTrackIDs.first, t1.id, "Currently playing track stays anchored at start")
        XCTAssertNotEqual(state.queueTrackIDs, originalOrder, "Flow planner must reorder clashing track out of position 1")
        XCTAssertTrue(state.canUndoQueueMutation, "Flow reorder must register queue undo")

        // Verify tags on ALL tracks remain strictly untouched (zero auto-tag mutation!)
        for track in tracks {
            let live = try XCTUnwrap(state.tracksByID[track.id])
            XCTAssertNil(live.musicalKey, "Harmonic analysis and flow reorder must NEVER auto-write musicalKey tags")
            XCTAssertNil(live.bpm, "Harmonic analysis and flow reorder must NEVER auto-write BPM tags")
        }

        // Undo restores exact prior queue order
        let undone = await state.undoQueueMutation()
        XCTAssertTrue(undone)
        XCTAssertEqual(state.queueTrackIDs, originalOrder, "Undo must restore the exact prior queue order")

        // Explicit opt-in Write Key/BPM to Tags passes through First-Tag-Edit policy prompt in read-only mode
        XCTAssertEqual(state.preferences.tagWritePolicy, .neverModifyFiles)
        let outcome = await state.requestWriteHarmonicTags(for: tracks)
        XCTAssertEqual(outcome, .awaitingPolicyChoice, "Opt-in tag write must respect First-Tag-Edit safety prompt")
        XCTAssertNotNil(state.pendingFirstTagEditPrompt)
        for track in tracks {
            XCTAssertNil(state.tracksByID[track.id]?.musicalKey, "Tags must remain unmodified until policy is confirmed")
        }
    }

    // MARK: - L3: Album Session Controls Lock, Heard in Full Persistence, Settings Restore & PNG Export

    func testL3AlbumSessionLocksControlsPersistsHeardInFullRestoresSettingsAndExportsPNG() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveLL3-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(appDataDirectory: dir, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        state.preferences.hasCompletedOnboarding = true

        // Configure pre-session playback settings that must be locked off and restored on exit
        state.shuffleMode = .tracks
        state.repeatMode = .all
        state.preferences.crossfadeSeconds = 4.5
        state.playbackEngine.crossfadeSeconds = 4.5
        state.preferences.transitionIntelligence.skipSilenceEnabled = true
        state.playbackEngine.transitionIntelligence = state.preferences.transitionIntelligence

        let albumTracks: [Track] = (1...4).map { (idx: Int) in
            Track(
                filePath: "/Users/archive/John Coltrane/A Love Supreme/0\(idx)_Part_\(idx).flac",
                format: .flac,
                codecName: "FLAC",
                sampleRate: 96_000,
                bitDepth: 24,
                channels: 2,
                durationSeconds: 480.0,
                isLossless: true,
                isHiRes: true,
                title: "Part \(idx)",
                artists: ["John Coltrane"],
                album: "A Love Supreme",
                albumArtists: ["John Coltrane"],
                trackNumber: idx,
                discNumber: 1,
                year: 1965
            )
        }
        let albumKey = AlbumGrouper.canonicalAlbumKey(for: albumTracks[0])

        await state.startAlbumSession(
            albumKey: albumKey,
            title: "A Love Supreme",
            artist: "John Coltrane",
            tracks: albumTracks,
            medium: .vinylLP12,
            pauseAtSideBreak: false
        )

        // Verify controls locked off
        XCTAssertEqual(state.shuffleMode, .off)
        XCTAssertEqual(state.repeatMode, .off)
        XCTAssertEqual(state.preferences.crossfadeSeconds, 0.0, accuracy: 1e-6)
        XCTAssertEqual(state.playbackEngine.crossfadeSeconds, 0.0, accuracy: 1e-6)
        XCTAssertFalse(state.preferences.transitionIntelligence.skipSilenceEnabled)
        XCTAssertNotNil(state.activeAlbumSessionTracker)
        XCTAssertNotNil(state.activeAlbumSessionSideLabel)
        XCTAssertEqual(state.activeAlbumSessionSideIndex, 0, "The cassette shows side A from this number, not from the words")
        XCTAssertEqual(state.activeAlbumSessionTracker?.plan.sides.count, 2,
                       "32-minute 4-track LP must partition into Side A and Side B")

        // Play all 4 tracks in order with realistic contiguous forward playback ticks (<= 5s per step) across >=95%
        let t0 = Date()
        for (idx, track) in albumTracks.enumerated() {
            if idx > 0 {
                _ = state.queueManager.jumpTo(index: idx)
                state.syncQueueSnapshot()
            }
            let startMark = t0.addingTimeInterval(Double(idx) * 480.0)
            var pos = 0.0
            while pos <= 468.0 {
                state.recordAlbumSessionProgress(
                    trackID: track.id,
                    positionSeconds: pos,
                    durationSeconds: 480.0,
                    at: startMark.addingTimeInterval(pos)
                )
                if pos == 0.0 {
                    state.currentTrack = track
                }
                pos += 4.0
            }
        }

        // Natural terminal queue completion on the final track must automatically end the session,
        // persist Heard in Full to SQLite, clear the tracker, and restore all prior playback settings.
        await state.handleTrackDidFinish(albumTracks[3])
        XCTAssertNil(state.activeAlbumSessionTracker, "Terminal queue completion must automatically clear active album session")

        // Verify exact restoration of prior playback settings
        XCTAssertEqual(state.shuffleMode, .tracks)
        XCTAssertEqual(state.repeatMode, .all)
        XCTAssertEqual(state.preferences.crossfadeSeconds, 4.5, accuracy: 1e-6)
        XCTAssertEqual(state.playbackEngine.crossfadeSeconds, 4.5, accuracy: 1e-6)
        XCTAssertTrue(state.preferences.transitionIntelligence.skipSilenceEnabled)

        // Verify SQLite ledger persistence
        let year = Calendar.current.component(.year, from: t0)
        let persisted = try await state.database.fetchAlbumSessions(year: year, heardInFullOnly: true)
        let record = try XCTUnwrap(persisted.first(where: { $0.albumKey == albumKey && $0.heardInFull }),
                                   "Every track reached >=90% via contiguous ticks in order with zero skips")
        XCTAssertTrue(record.heardInFull)
        XCTAssertEqual(record.tracksHeard, 4)
        XCTAssertEqual(record.tracksTotal, 4)
        XCTAssertEqual(record.skipped, 0)
        XCTAssertTrue(state.heardInFullSessions.contains(where: { $0.id == record.id && $0.heardInFull }))

        // Export Heard in Full PNG: free in Standard, paid treatment falls back to Standard when non-entitled
        state.hasStudioPassEntitlement = false
        let pngStandard = try XCTUnwrap(state.exportHeardInFullIndexPNG(year: year, treatment: .standard, format: .portrait))
        let pngFallback = try XCTUnwrap(state.exportHeardInFullIndexPNG(year: year, treatment: .carbonPrint, format: .portrait))
        XCTAssertEqual(Array(pngStandard.prefix(4)), [0x89, 0x50, 0x4E, 0x47], "Export must be a valid PNG")
        XCTAssertEqual(pngStandard, pngFallback, "Non-entitled paid finish must silently fall back to clean Standard PNG")

        state.hasStudioPassEntitlement = true
        let pngCarbon = try XCTUnwrap(state.exportHeardInFullIndexPNG(year: year, treatment: .carbonPrint, format: .portrait))
        XCTAssertEqual(Array(pngCarbon.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        XCTAssertNotEqual(pngStandard, pngCarbon, "Entitled Studio Pass export must apply the chosen Carbon Print stock")
    }

    // MARK: - L4: Discogs CSV Import, Physical Edition CRUD & Record Rack Spine Glyph Lookup

    func testL4DiscogsCSVImportPhysicalCRUDAndRecordRackSpineGlyph() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveLL4-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(appDataDirectory: dir, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        state.preferences.hasCompletedOnboarding = true

        let tBarcode = Track(
            filePath: "/Users/archive/Miles Davis/Kind of Blue/01 So What.flac",
            format: .flac,
            durationSeconds: 562,
            isLossless: true,
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            trackNumber: 1,
            discNumber: 1,
            year: 1959,
            barcode: "074640816321",
            catalogNumber: "CS 8163",
            recordLabel: "Columbia"
        )
        let tCatNo = Track(
            filePath: "/Users/archive/Keith Jarrett/The Koln Concert/01 Part I.flac",
            format: .flac,
            durationSeconds: 1561,
            isLossless: true,
            title: "Köln, January 24, 1975, Part I",
            artists: ["Keith Jarrett"],
            album: "The Köln Concert",
            albumArtists: ["Keith Jarrett"],
            trackNumber: 1,
            discNumber: 1,
            year: 1975,
            catalogNumber: "ECM 1064/65",
            recordLabel: "ECM Records"
        )
        let tTitle = Track(
            filePath: "/Users/archive/Bill Evans Trio/Sunday at the Village Vanguard/01 Gloria's Step.flac",
            format: .flac,
            durationSeconds: 369,
            isLossless: true,
            title: "Gloria's Step",
            artists: ["Bill Evans Trio"],
            album: "Sunday at the Village Vanguard",
            albumArtists: ["Bill Evans Trio"],
            trackNumber: 1,
            discNumber: 1,
            year: 1961
        )

        try await state.database.upsertTracks([tBarcode, tCatNo, tTitle])
        await state.reloadTracksFromDatabase()

        let discogsCSV = """
        Catalog#,Artist,Title,Label,Format,Rating,Released,release_id,CollectionFolder,Date Added,Collection Media Condition,Collection Sleeve Condition,Collection Notes,Barcode
        CS 8163,Miles Davis,Kind of Blue,Columbia,"LP, Album, Mono, 180g",5,1959,1001,Jazz,2024-03-14 10:00:00,Near Mint (NM or M-),Very Good Plus (VG+),"First 6-eye pressing, quiet vinyl",074640816321
        ECM 1064/65,Keith Jarrett,The Köln Concert,ECM Records,"2xCD, Album",5,1975,1002,Jazz,2024-05-02 12:00:00,Mint (M),Near Mint (NM or M-),West German target pressing,
        RLP 376,Bill Evans Trio,Sunday at the Village Vanguard,Riverside Records,"LP, Album",5,1961,1003,Jazz,2024-07-19 18:30:00,Very Good Plus (VG+),Very Good (VG),"Deep groove pressing",
        K 50014,Nick Drake,Pink Moon,Island Records,"LP, Album, RE",5,1972,1004,Folk,2025-01-08 09:00:00,Near Mint (NM or M-),Near Mint (NM or M-),Stand-alone shelf record,
        """

        let result = try await state.importDiscogsCollectionCSV(discogsCSV)
        XCTAssertEqual(result.editions.count, 4)
        XCTAssertEqual(result.matches.count, 3)
        XCTAssertEqual(result.unmatchedEditionIDs.count, 1)

        let methods = Set(result.matches.map(\.method))
        XCTAssertTrue(methods.contains(.barcode))
        XCTAssertTrue(methods.contains(.catalogNumber))
        XCTAssertTrue(methods.contains(.artistAndTitle))

        // Record Rack spine glyph lookup works with BOTH AlbumGrouper.canonicalAlbumKey and AlbumSummaryCardModel.id
        let canonicalKoB = AlbumGrouper.canonicalAlbumKey(for: tBarcode)
        let cardKoB = "miles davis|kind of blue"
        XCTAssertEqual(state.physicalEditionGlyph(forAlbumKey: canonicalKoB), "LP")
        XCTAssertEqual(state.physicalEditionGlyph(forAlbumKey: cardKoB), "LP")
        XCTAssertEqual(state.physicalEditionGlyph(forAlbumKey: AlbumGrouper.canonicalAlbumKey(for: tCatNo)), "CD")

        // Export lossless CSV & portable JSON
        let exportedCSV = state.exportPhysicalShelfCSV()
        XCTAssertTrue(exportedCSV.contains("CS 8163"))
        XCTAssertTrue(exportedCSV.contains("ECM 1064/65"))
        let exportedJSON = try state.exportPhysicalShelfJSON()
        let decodedObj = try JSONSerialization.jsonObject(with: exportedJSON)
        XCTAssertNotNil(decodedObj)

        // Manual CRUD: create Reel-to-Reel edition, verify glyph, then delete
        let reelKey = "bill evans trio|waltz for debby"
        let reelEdition = PhysicalEdition(
            albumKey: reelKey,
            artist: "Bill Evans Trio",
            title: "Waltz for Debby",
            format: .reel,
            formatDescription: "7.5 ips 2-Track Open Reel",
            label: "Analogue Productions",
            catalogNumber: "APJ 009-R",
            country: "US",
            releaseYear: 1961,
            matrixRunout: ["REEL-A 15IPS-MASTER"],
            mediaGrade: .nearMint,
            sleeveGrade: .nearMint
        )
        await state.savePhysicalEdition(reelEdition)
        XCTAssertEqual(state.physicalEditions.count, 5)
        XCTAssertEqual(state.physicalEditionGlyph(forAlbumKey: reelKey), "R")

        await state.deletePhysicalEdition(id: reelEdition.id)
        XCTAssertEqual(state.physicalEditions.count, 4)
        XCTAssertNil(state.physicalEditionGlyph(forAlbumKey: reelKey))
    }

    // MARK: - 2× Retina Snapshot Renders (6 Wave L Surfaces via SwiftUI ImageRenderer)

    func testWaveLRetinaRenders() async throws {
        _ = NSApplication.shared
        let env = ProcessInfo.processInfo.environment
        let shouldWriteToDisk = env["SONOKEEP_WRITE_RENDERS"] != "0"
        let outputDir = URL(fileURLWithPath: env["SONOKEEP_L_RENDERS_DIR"] ?? "/tmp/sonokeep-l-renders", isDirectory: true)
        if shouldWriteToDisk {
            try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        }

        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("WaveLRenders-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let state = AppState(appDataDirectory: scratch, inMemory: true)
        state.preferences.hasCompletedOnboarding = true
        state.preferences.studioAppearance = .default
        state.hasStudioPassEntitlement = false

        func renderRetinaPNG<V: View>(
            _ view: V,
            filename: String,
            width: CGFloat,
            height: CGFloat,
            dark: Bool = false
        ) throws {
            let palette = SKTokens.palette(
                appearance: state.studioAppearance,
                dark: dark,
                seed: state.activeArtworkSeed,
                increaseContrast: false
            )
            let wrapped = view
                .environmentObject(state)
                .environment(\.skPalette, palette)
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.displayScale, 2.0)
                .frame(width: width, height: height)

            let renderer = ImageRenderer(content: wrapped)
            renderer.scale = 2.0
            renderer.proposedSize = ProposedViewSize(width: width, height: height)

            let cgImage = try XCTUnwrap(renderer.cgImage, "ImageRenderer returned nil CGImage for \(filename)")
            XCTAssertEqual(cgImage.width, Int(width * 2), "Expected 2× Retina width for \(filename)")
            XCTAssertEqual(cgImage.height, Int(height * 2), "Expected 2× Retina height for \(filename)")

            let mutableData = NSMutableData()
            let dest = try XCTUnwrap(CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(dest, cgImage, nil)
            XCTAssertTrue(CGImageDestinationFinalize(dest), "PNG encode failed for \(filename)")

            let pngData = mutableData as Data
            XCTAssertGreaterThan(pngData.count, 4_000, "\(filename) appears unexpectedly blank")

            if shouldWriteToDisk {
                try pngData.write(to: outputDir.appendingPathComponent(filename), options: .atomic)
            }
        }

        // Seed rich archival fixture for L1 Edition Compare (1984 Original CD vs 2009 Loudness Remaster)
        let trackA = Track(
            filePath: "/Users/archive/Kind of Blue (1984)/01 So What.flac",
            format: .flac,
            codecName: "FLAC",
            sampleRate: 44_100,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 320,
            isLossless: true,
            dynamicRangeDR: 14,
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            year: 1984,
            originalYear: 1959,
            catalogNumber: "CK 08163",
            recordLabel: "Columbia"
        )
        let trackB = Track(
            filePath: "/Users/archive/Kind of Blue (2009 Remaster)/01 So What.flac",
            format: .flac,
            codecName: "FLAC",
            sampleRate: 96_000,
            bitDepth: 24,
            channels: 2,
            durationSeconds: 320.24,
            isLossless: true,
            isHiRes: true,
            dynamicRangeDR: 8,
            title: "So What (2009 Remaster)",
            artists: ["Miles Davis"],
            album: "Kind of Blue (2009 Remaster)",
            albumArtists: ["Miles Davis"],
            year: 2009,
            originalYear: 1959,
            catalogNumber: "88697 33552 2",
            recordLabel: "Columbia / Legacy"
        )

        let fpA = makeRichFingerprint(
            integratedLUFS: -16.4,
            lra: 10.6,
            truePeak: -0.9,
            samplePeak: -1.1,
            dr: 14.0,
            crest: 15.8,
            clippedRuns: 0,
            duration: 320,
            ltasOffsetDB: 0.0,
            highShelfDB: 0.0,
            ceilingBrickwall: false
        )
        let fpB = makeRichFingerprint(
            integratedLUFS: -10.3,
            lra: 5.4,
            truePeak: 0.4,
            samplePeak: -0.01,
            dr: 8.0,
            crest: 9.7,
            clippedRuns: 342,
            duration: 320.24,
            ltasOffsetDB: 6.1,
            highShelfDB: 2.8,
            ceilingBrickwall: true
        )
        let alignment = EditionAlignmentResult(offsetSeconds: 0.242, speedDriftPPM: 18.0, confidence: 7.4, isReliable: true)
        let diff = EditionDiff.compute(editionA: fpA, editionB: fpB, alignment: alignment)
        let wfA = makeRichWaveform(duration: 320, compressed: false)
        let wfB = makeRichWaveform(duration: 320.24, compressed: true)

        state.editionCompareState = WaveLEditionCompareState(
            trackA: trackA,
            trackB: trackB,
            fingerprintA: fpA,
            fingerprintB: fpB,
            waveformA: wfA,
            waveformB: wfB,
            alignment: alignment,
            diff: diff,
            activePosition: .a,
            manualNudgeSeconds: 0.0,
            isAnalyzing: false,
            isSwitching: false,
            errorMessage: nil,
            physicalLabelA: "1984 · Columbia · CK 08163 · CD",
            physicalLabelB: "2009 · Columbia / Legacy · 88697 33552 2 · CD"
        )

        // 1 & 2. L1 Edition Compare (Light & Dark)
        try renderRetinaPNG(EditionCompareView(isSnapshotMode: true), filename: "l_01_edition_compare_light.png", width: 1180, height: 960, dark: false)
        try renderRetinaPNG(EditionCompareView(isSnapshotMode: true), filename: "l_02_edition_compare_dark.png", width: 1180, height: 960, dark: true)

        // 3. L1 Mastering Atlas (DR by Release Year scatter + median hairline + Q1-Q3 IQR band)
        let atlasPoints: [MasteringAtlasAlbumPoint] = [
            .init(albumKey: "miles|kob", title: "Kind of Blue", artist: "Miles Davis", year: 1959, medianDR: 14.2, medianLUFS: -17.1, trackCount: 5),
            .init(albumKey: "mingus|ahum", title: "Mingus Ah Um", artist: "Charles Mingus", year: 1959, medianDR: 12.6, medianLUFS: -15.4, trackCount: 9),
            .init(albumKey: "evans|debby", title: "Waltz for Debby", artist: "Bill Evans Trio", year: 1961, medianDR: 13.8, medianLUFS: -16.8, trackCount: 6),
            .init(albumKey: "coltrane|als", title: "A Love Supreme", artist: "John Coltrane", year: 1965, medianDR: 13.4, medianLUFS: -15.9, trackCount: 4),
            .init(albumKey: "mitchell|blue", title: "Blue", artist: "Joni Mitchell", year: 1971, medianDR: 13.9, medianLUFS: -17.4, trackCount: 10),
            .init(albumKey: "gaye|wgo", title: "What's Going On", artist: "Marvin Gaye", year: 1971, medianDR: 11.4, medianLUFS: -14.2, trackCount: 9),
            .init(albumKey: "drake|pm", title: "Pink Moon", artist: "Nick Drake", year: 1972, medianDR: 14.5, medianLUFS: -18.2, trackCount: 11),
            .init(albumKey: "jarrett|koln", title: "The Köln Concert", artist: "Keith Jarrett", year: 1975, medianDR: 15.1, medianLUFS: -19.0, trackCount: 4),
            .init(albumKey: "steely|aja", title: "Aja", artist: "Steely Dan", year: 1977, medianDR: 14.6, medianLUFS: -16.5, trackCount: 7),
            .init(albumKey: "fleetwood|rumours", title: "Rumours", artist: "Fleetwood Mac", year: 1977, medianDR: 12.1, medianLUFS: -14.8, trackCount: 11),
            .init(albumKey: "eno|airports", title: "Ambient 1", artist: "Brian Eno", year: 1978, medianDR: 13.2, medianLUFS: -18.4, trackCount: 4),
            .init(albumKey: "dire|bia", title: "Brothers in Arms (1985)", artist: "Dire Straits", year: 1985, medianDR: 15.4, medianLUFS: -17.8, trackCount: 9),
            .init(albumKey: "bush|hol", title: "Hounds of Love", artist: "Kate Bush", year: 1985, medianDR: 12.2, medianLUFS: -14.6, trackCount: 12),
            .init(albumKey: "talk|eden", title: "Spirit of Eden", artist: "Talk Talk", year: 1988, medianDR: 14.1, medianLUFS: -17.0, trackCount: 6),
            .init(albumKey: "sade|ld", title: "Love Deluxe", artist: "Sade", year: 1992, medianDR: 12.1, medianLUFS: -14.2, trackCount: 9),
            .init(albumKey: "aphex|saw", title: "Selected Ambient Works 85–92", artist: "Aphex Twin", year: 1992, medianDR: 9.8, medianLUFS: -12.0, trackCount: 13),
            .init(albumKey: "radiohead|okc", title: "OK Computer", artist: "Radiohead", year: 1997, medianDR: 8.6, medianLUFS: -10.8, trackCount: 12),
            .init(albumKey: "daft|hw", title: "Homework", artist: "Daft Punk", year: 1997, medianDR: 6.4, medianLUFS: -8.9, trackCount: 16),
            .init(albumKey: "boc|mhtrtc", title: "Music Has the Right to Children", artist: "Boards of Canada", year: 1998, medianDR: 9.8, medianLUFS: -12.1, trackCount: 18),
            .init(albumKey: "bjork|vesp", title: "Vespertine", artist: "Björk", year: 2001, medianDR: 9.2, medianLUFS: -11.4, trackCount: 12),
            .init(albumKey: "strokes|iti", title: "Is This It", artist: "The Strokes", year: 2001, medianDR: 6.1, medianLUFS: -8.2, trackCount: 11),
            .init(albumKey: "radiohead|ir", title: "In Rainbows", artist: "Radiohead", year: 2007, medianDR: 7.1, medianLUFS: -9.3, trackCount: 10),
            .init(albumKey: "burial|untrue", title: "Untrue", artist: "Burial", year: 2007, medianDR: 9.6, medianLUFS: -11.9, trackCount: 13),
            .init(albumKey: "miles|kob_rem", title: "Kind of Blue (Remaster)", artist: "Miles Davis", year: 2009, medianDR: 7.4, medianLUFS: -9.6, trackCount: 5),
            .init(albumKey: "oasis|mg", title: "Morning Glory (Remaster)", artist: "Oasis", year: 2009, medianDR: 5.2, medianLUFS: -7.1, trackCount: 12),
            .init(albumKey: "daft|ram", title: "Random Access Memories", artist: "Daft Punk", year: 2013, medianDR: 8.9, medianLUFS: -10.2, trackCount: 13),
            .init(albumKey: "hopkins|imm", title: "Immunity", artist: "Jon Hopkins", year: 2013, medianDR: 6.2, medianLUFS: -8.5, trackCount: 8),
            .init(albumKey: "sakamoto|async", title: "async", artist: "Ryuichi Sakamoto", year: 2017, medianDR: 12.6, medianLUFS: -15.8, trackCount: 14),
            .init(albumKey: "frahm|am", title: "All Melody", artist: "Nils Frahm", year: 2018, medianDR: 11.4, medianLUFS: -14.1, trackCount: 12),
            .init(albumKey: "floating|promises", title: "Promises", artist: "Floating Points & Pharoah Sanders", year: 2021, medianDR: 13.0, medianLUFS: -16.4, trackCount: 9),
            .init(albumKey: "fourtet|three", title: "Three", artist: "Four Tet", year: 2024, medianDR: 9.4, medianLUFS: -11.6, trackCount: 8),
            .init(albumKey: "arooj|np", title: "Night Reign", artist: "Arooj Aftab", year: 2024, medianDR: 11.8, medianLUFS: -14.5, trackCount: 9)
        ]
        let atlasSummary = MasteringAtlasBuilder.build(points: atlasPoints, totalAlbumCount: 58, missingTrackCount: 142)
        try renderRetinaPNG(MasteringAtlasCard(overrideSummary: atlasSummary), filename: "l_03_mastering_atlas.png", width: 880, height: 340, dark: false)

        // 4. L2 Harmonic Dial + Flow Strip combined studio plate
        let k8A = try XCTUnwrap(HarmonicKey.parse("8A"))
        let k8B = try XCTUnwrap(HarmonicKey.parse("8B"))
        let k9A = try XCTUnwrap(HarmonicKey.parse("9A"))
        let k7A = try XCTUnwrap(HarmonicKey.parse("7A"))
        let k10A = try XCTUnwrap(HarmonicKey.parse("10A"))
        let k3A = try XCTUnwrap(HarmonicKey.parse("3A"))

        let flowTracks: [Track] = [
            Track(filePath: "/crate/1.flac", format: .flac, durationSeconds: 260, isLossless: true, title: "Opening Pulse", artists: ["Nils Frahm"], bpm: 118, musicalKey: "8A"),
            Track(filePath: "/crate/2.flac", format: .flac, durationSeconds: 280, isLossless: true, title: "Relative Sun", artists: ["Four Tet"], bpm: 120, musicalKey: "8B"),
            Track(filePath: "/crate/3.flac", format: .flac, durationSeconds: 310, isLossless: true, title: "Fifth Drift", artists: ["Jon Hopkins"], bpm: 122, musicalKey: "9A"),
            Track(filePath: "/crate/4.flac", format: .flac, durationSeconds: 295, isLossless: true, title: "Energy Lift", artists: ["Floating Points"], bpm: 124, musicalKey: "10A"),
            Track(filePath: "/crate/5.flac", format: .flac, durationSeconds: 240, isLossless: true, title: "Distant Pivot", artists: ["Aphex Twin"], bpm: 132, musicalKey: "3A"),
            Track(filePath: "/crate/6.flac", format: .flac, durationSeconds: 275, isLossless: true, title: "Warm Return", artists: ["Ryuichi Sakamoto"], bpm: 119, musicalKey: "7A")
        ]
        let energies: [Double] = [0.35, 0.52, 0.72, 0.88, 0.64, 0.38]
        for (idx, t) in flowTracks.enumerated() {
            state.sonicEnergyByTrackID[t.id] = energies[idx]
        }
        let dialAnalysis = TrackHarmonicAnalysis(
            trackID: flowTracks[0].id,
            key: k8A,
            confidence: 0.64,
            secondKey: k8B,
            tuningCents: -7.9, // ≈ A = 438.0 Hz
            bpm: 118.4,
            bpmConfidence: 0.91
        )
        state.harmonicAnalysesByTrackID[flowTracks[0].id] = dialAnalysis
        let keyDist: [HarmonicKey: Int] = [
            k8A: 42, k8B: 31, k9A: 28, k7A: 25, k10A: 19, k3A: 14
        ]

        let l2Composite = VStack(alignment: .leading, spacing: 14) {
            HarmonicDialView(track: flowTracks[0], analysis: dialAnalysis, distribution: keyDist, compact: false)
            FlowStripView(tracks: flowTracks, isSnapshotMode: true)
        }
        .padding(16)
        .background(WaveLInstrumentSurface.resolved(isDark: false, treatment: .standard).paper)
        try renderRetinaPNG(l2Composite, filename: "l_04_harmonic_dial_and_flow.png", width: 820, height: 500, dark: false)

        // 5. L3 Heard in Full Swiss Typographic Yearly Index
        let cal = Calendar(identifier: .gregorian)
        func date2026(_ month: Int, _ day: Int) -> Date {
            cal.date(from: DateComponents(year: 2026, month: month, day: day, hour: 21, minute: 15)) ?? Date()
        }
        let heardSessions: [AlbumSessionRecord] = [
            AlbumSessionRecord(
                albumKey: "miles davis|kind of blue",
                albumTitle: "Kind of Blue",
                albumArtist: "Miles Davis",
                medium: .vinylLP12,
                startedAt: date2026(1, 14),
                endedAt: date2026(1, 14).addingTimeInterval(2726),
                tracksHeard: 5, tracksTotal: 5, skipped: 0, sideBreaks: 1, heardInFull: true,
                listenedSeconds: 2726,
                signalPathSummary: "FLAC 24/192 → Chord Hugo 2 · bit-perfect"
            ),
            AlbumSessionRecord(
                albumKey: "keith jarrett|the koln concert",
                albumTitle: "The Köln Concert",
                albumArtist: "Keith Jarrett",
                medium: .vinylLP12,
                startedAt: date2026(2, 3),
                endedAt: date2026(2, 3).addingTimeInterval(3965),
                tracksHeard: 4, tracksTotal: 4, skipped: 0, sideBreaks: 3, heardInFull: true,
                listenedSeconds: 3965,
                signalPathSummary: "FLAC 24/96 → RME ADI-2 DAC · bit-perfect"
            ),
            AlbumSessionRecord(
                albumKey: "talk talk|spirit of eden",
                albumTitle: "Spirit of Eden",
                albumArtist: "Talk Talk",
                medium: .vinylLP12,
                startedAt: date2026(3, 21),
                endedAt: date2026(3, 21).addingTimeInterval(2491),
                tracksHeard: 6, tracksTotal: 6, skipped: 0, sideBreaks: 1, heardInFull: true,
                listenedSeconds: 2491,
                signalPathSummary: "DSF DSD64 → RME ADI-2 DAC · DoP"
            ),
            AlbumSessionRecord(
                albumKey: "ryuichi sakamoto|async",
                albumTitle: "async",
                albumArtist: "Ryuichi Sakamoto",
                medium: .vinylLP12,
                startedAt: date2026(4, 9),
                endedAt: date2026(4, 9).addingTimeInterval(3620),
                tracksHeard: 14, tracksTotal: 14, skipped: 0, sideBreaks: 3, heardInFull: true,
                listenedSeconds: 3620,
                signalPathSummary: "ALAC 24/96 → Schiit Bifrost 2 · bit-perfect"
            ),
            AlbumSessionRecord(
                albumKey: "john coltrane|a love supreme",
                albumTitle: "A Love Supreme",
                albumArtist: "John Coltrane",
                medium: .vinylLP12,
                startedAt: date2026(5, 18),
                endedAt: date2026(5, 18).addingTimeInterval(1979),
                tracksHeard: 4, tracksTotal: 4, skipped: 0, sideBreaks: 1, heardInFull: true,
                listenedSeconds: 1979,
                signalPathSummary: "FLAC 24/192 → Chord Hugo 2 · bit-perfect"
            )
        ]
        try renderRetinaPNG(
            HeardInFullIndexView(overrideSessions: heardSessions, overrideYear: 2026, isSnapshotMode: true),
            filename: "l_05_heard_in_full_index.png",
            width: 820,
            height: 410,
            dark: false
        )

        // 6. L4 5:3 Museum Accession Card ("Physical Shelf")
        let accessionEdition = PhysicalEdition(
            albumKey: "miles davis|kind of blue",
            artist: "Miles Davis",
            title: "Kind of Blue",
            format: .lp12,
            formatDescription: "12″ LP, Album, Stereo, 6-Eye, 180g",
            label: "Columbia",
            catalogNumber: "CS 8163",
            barcode: nil,
            country: "US",
            releaseYear: 1959,
            matrixRunout: ["XSM 47326-1A", "XSM 47327-1C"],
            mediaGrade: .nearMint,
            sleeveGrade: .veryGoodPlus,
            acquiredOn: date2026(1, 5),
            acquiredFrom: "Disk Union Jazz Tokyo",
            storageLocation: "Shelf B · Jazz 1950–1964",
            notes: "First pressing 6-eye stereo. Dead-quiet surfaces; subtle corner bump on bottom-right spine."
        )
        let cardFrame = PhysicalEditionCardView(edition: accessionEdition, treatment: .standard)
            .padding(20)
            .background(WaveLInstrumentSurface.resolved(isDark: false, treatment: .standard).paper)
        try renderRetinaPNG(cardFrame, filename: "l_06_physical_accession_card.png", width: 560, height: 360, dark: false)
    }

    // MARK: - Audit Round 1 Regression Tests (Mac Layer)

    func testL2HarmonicFlowPreservesDuplicateOccurrencesHydratesRealSonicEnergiesAndUndoRedo() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveLDups-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(appDataDirectory: dir, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        state.preferences.hasCompletedOnboarding = true

        // Track A (8A, 120 BPM, low energy), Track B (3A clash, 136 BPM, peak energy), Track C (8B smooth relative, 120 BPM, mid energy)
        let trackA = Track(filePath: "/Users/crate/dup_a.flac", format: .flac, durationSeconds: 240, isLossless: true, title: "Track A", artists: ["Artist"], bpm: 120, musicalKey: "8A")
        let trackB = Track(filePath: "/Users/crate/dup_b.flac", format: .flac, durationSeconds: 250, isLossless: true, title: "Track B", artists: ["Artist"], bpm: 136, musicalKey: "3A")
        let trackC = Track(filePath: "/Users/crate/dup_c.flac", format: .flac, durationSeconds: 260, isLossless: true, title: "Track C", artists: ["Artist"], bpm: 120, musicalKey: "8B")
        let uniqueTracks = [trackA, trackB, trackC]
        try await state.database.upsertTracks(uniqueTracks)
        await state.reloadTracksFromDatabase()

        // Seed real sonic_features.energy records into SQLite
        try await state.database.upsertSonicFeatures(SonicFeaturesRecord(trackID: trackA.id, vector: Data(), bpm: 120, energy: 0.15))
        try await state.database.upsertSonicFeatures(SonicFeaturesRecord(trackID: trackB.id, vector: Data(), bpm: 136, energy: 0.92))
        try await state.database.upsertSonicFeatures(SonicFeaturesRecord(trackID: trackC.id, vector: Data(), bpm: 120, energy: 0.50))

        XCTAssertTrue(state.sonicEnergyByTrackID.isEmpty)
        await state.hydrateSonicEnergiesIfNeeded(for: uniqueTracks.map(\.id))
        XCTAssertEqual(try XCTUnwrap(state.sonicEnergyByTrackID[trackA.id]), 0.15, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(state.sonicEnergyByTrackID[trackB.id]), 0.92, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(state.sonicEnergyByTrackID[trackC.id]), 0.50, accuracy: 1e-6)

        // Queue with duplicate occurrence: [A, B, B, C]
        let originalOrder = [trackA.id, trackB.id, trackB.id, trackC.id]
        state.queueManager.replaceQueue(originalOrder, startAt: 0, tracksByID: state.tracksByID, preserveOrder: true)
        state.syncQueueSnapshot()
        XCTAssertEqual(state.queueTrackIDs, originalOrder)

        // Synchronous arrange must preserve ALL 4 occurrences (zero dropped duplicates) and move smooth C ahead of clashing B
        let plan = try XCTUnwrap(state.arrangeQueueByHarmonicFlow(shape: .steady))
        XCTAssertEqual(plan.orderedIndices.count, 4, "Plan must return a 4-element permutation preserving duplicate occurrences")
        XCTAssertEqual(Set(plan.orderedIndices), Set(0..<4))
        let arrangedOrder = state.queueTrackIDs
        XCTAssertEqual(arrangedOrder.count, 4, "Duplicate occurrence in [A, B, B, C] must never be dropped")
        XCTAssertEqual(arrangedOrder.filter { $0 == trackA.id }.count, 1)
        XCTAssertEqual(arrangedOrder.filter { $0 == trackB.id }.count, 2)
        XCTAssertEqual(arrangedOrder.filter { $0 == trackC.id }.count, 1)
        XCTAssertEqual(arrangedOrder.first, trackA.id, "Currently playing track stays anchored at index 0")
        XCTAssertNotEqual(arrangedOrder, originalOrder)
        XCTAssertTrue(state.canUndoQueueMutation)

        // Undo restores exact [A, B, B, C] ordering and multiplicities
        let undone = await state.undoQueueMutation()
        XCTAssertTrue(undone)
        XCTAssertEqual(state.queueTrackIDs, originalOrder, "Undo must restore exact [A, B, B, C] ordering and multiplicities")
        XCTAssertTrue(state.canRedoQueueMutation)

        // Redo restores exact arranged ordering and multiplicities
        let redone = await state.redoQueueMutation()
        XCTAssertTrue(redone)
        XCTAssertEqual(state.queueTrackIDs, arrangedOrder, "Redo must restore exact arranged ordering and multiplicities")

        // Off-MainActor async arrange also hydrates energies and preserves duplicates
        _ = await state.undoQueueMutation()
        state.sonicEnergyByTrackID.removeAll()
        let rawAsyncPlan = await state.arrangeQueueByHarmonicFlowAsync(shape: .rise)
        let asyncPlan = try XCTUnwrap(rawAsyncPlan)
        XCTAssertEqual(asyncPlan.orderedIndices.count, 4)
        XCTAssertEqual(state.queueTrackIDs.count, 4)
        XCTAssertEqual(state.queueTrackIDs.filter { $0 == trackB.id }.count, 2)
        XCTAssertEqual(try XCTUnwrap(state.sonicEnergyByTrackID[trackB.id]), 0.92, accuracy: 1e-6)
    }

    func testL3AlbumSessionAutoEndsOnStopClearAndQueueReplacement() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveLL3Stop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(appDataDirectory: dir, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        state.preferences.hasCompletedOnboarding = true

        let albumTracks: [Track] = (1...3).map { (idx: Int) in
            Track(
                filePath: "/Users/archive/Miles Davis/Kind of Blue/0\(idx)_Track.flac",
                format: .flac,
                durationSeconds: 300,
                isLossless: true,
                title: "Track \(idx)",
                artists: ["Miles Davis"],
                album: "Kind of Blue",
                albumArtists: ["Miles Davis"],
                trackNumber: idx,
                discNumber: 1,
                year: 1959
            )
        }
        let otherTrack = Track(
            filePath: "/Users/archive/Other/01_Single.flac",
            format: .flac,
            durationSeconds: 200,
            isLossless: true,
            title: "Other Single",
            artists: ["Other Artist"],
            album: "Singles"
        )
        let albumKey = AlbumGrouper.canonicalAlbumKey(for: albumTracks[0])

        func configurePriorSettings() {
            state.shuffleMode = .tracks
            state.repeatMode = .all
            state.preferences.crossfadeSeconds = 4.0
            state.playbackEngine.crossfadeSeconds = 4.0
            state.preferences.transitionIntelligence.skipSilenceEnabled = true
            state.playbackEngine.transitionIntelligence = state.preferences.transitionIntelligence
        }

        func assertPriorSettingsRestored(_ context: String) {
            XCTAssertNil(state.activeAlbumSessionTracker, "\(context) must clear activeAlbumSessionTracker")
            XCTAssertEqual(state.shuffleMode, .tracks, "\(context) must restore shuffleMode")
            XCTAssertEqual(state.repeatMode, .all, "\(context) must restore repeatMode")
            XCTAssertEqual(state.preferences.crossfadeSeconds, 4.0, accuracy: 1e-6, "\(context) must restore crossfadeSeconds")
            XCTAssertEqual(state.playbackEngine.crossfadeSeconds, 4.0, accuracy: 1e-6, "\(context) must restore engine crossfadeSeconds")
            XCTAssertTrue(state.preferences.transitionIntelligence.skipSilenceEnabled, "\(context) must restore skipSilenceEnabled")
        }

        // 1. Explicit stopPlayback() ends session & restores settings
        configurePriorSettings()
        await state.startAlbumSession(albumKey: albumKey, title: "Kind of Blue", artist: "Miles Davis", tracks: albumTracks)
        XCTAssertNotNil(state.activeAlbumSessionTracker)
        XCTAssertEqual(state.shuffleMode, .off)
        state.stopPlayback()
        assertPriorSettingsRestored("stopPlayback()")

        // 2. clearQueue() ends session & restores settings
        configurePriorSettings()
        await state.startAlbumSession(albumKey: albumKey, title: "Kind of Blue", artist: "Miles Davis", tracks: albumTracks)
        XCTAssertNotNil(state.activeAlbumSessionTracker)
        state.clearQueue()
        assertPriorSettingsRestored("clearQueue()")

        // 3. Queue replacement via playTracks() ends session & restores settings
        configurePriorSettings()
        await state.startAlbumSession(albumKey: albumKey, title: "Kind of Blue", artist: "Miles Davis", tracks: albumTracks)
        XCTAssertNotNil(state.activeAlbumSessionTracker)
        await state.playTracks([otherTrack])
        assertPriorSettingsRestored("playTracks()")

        // 4. Non-gapless engine `.stopped` mid-transition via the real Combine `$status` sink MUST NOT
        //    end the session prematurely, whereas explicit `handleStop()`, `restartTrack(otherTrack)`,
        //    playback error, sleep expiry, and unrecoverable device loss MUST end & restore settings!
        configurePriorSettings()
        await state.startAlbumSession(albumKey: albumKey, title: "Kind of Blue", artist: "Miles Davis", tracks: albumTracks)
        XCTAssertNotNil(state.activeAlbumSessionTracker)
        state.playbackEngine.setStatusForTesting(.playing)
        await eventually { state.playbackStatus == .playing }
        state.playbackEngine.setStatusForTesting(.stopped)
        await eventually { state.playbackStatus == .stopped }
        XCTAssertEqual(state.playbackStatus, .stopped, "Combine $status sink must deliver .stopped to AppState")
        XCTAssertNotNil(state.activeAlbumSessionTracker, "Raw engine .stopped during non-gapless transition must not prematurely end Album Session")
        XCTAssertEqual(state.shuffleMode, .off, "Repeat/shuffle must remain suppressed until queue genuinely finishes or user explicitly stops")
        await state.handleStop()
        assertPriorSettingsRestored("handleStop()")

        configurePriorSettings()
        await state.startAlbumSession(albumKey: albumKey, title: "Kind of Blue", artist: "Miles Davis", tracks: albumTracks)
        XCTAssertNotNil(state.activeAlbumSessionTracker)
        await state.restartTrack(otherTrack)
        assertPriorSettingsRestored("restartTrack(otherTrack)")

        configurePriorSettings()
        await state.startAlbumSession(albumKey: albumKey, title: "Kind of Blue", artist: "Miles Davis", tracks: albumTracks)
        XCTAssertNotNil(state.activeAlbumSessionTracker)
        state.playbackEngine.onPlaybackError?(albumTracks[0], CocoaError(.fileReadCorruptFile))
        await eventually { state.activeAlbumSessionTracker == nil }
        assertPriorSettingsRestored("onPlaybackError")

        configurePriorSettings()
        await state.startAlbumSession(albumKey: albumKey, title: "Kind of Blue", artist: "Miles Davis", tracks: albumTracks)
        XCTAssertNotNil(state.activeAlbumSessionTracker)
        state.playbackEngine.onSleepTimerExpired?()
        await eventually { state.activeAlbumSessionTracker == nil }
        assertPriorSettingsRestored("onSleepTimerExpired")

        configurePriorSettings()
        await state.startAlbumSession(albumKey: albumKey, title: "Kind of Blue", artist: "Miles Davis", tracks: albumTracks)
        XCTAssertNotNil(state.activeAlbumSessionTracker)
        state.playbackEngine.onOutputDeviceLostStop?("Reference DAC")
        await eventually { state.activeAlbumSessionTracker == nil }
        assertPriorSettingsRestored("onOutputDeviceLostStop")

        // Removing the currently playing track from the library stops playback and must also end the Album Session.
        configurePriorSettings()
        await state.startAlbumSession(albumKey: albumKey, title: "Kind of Blue", artist: "Miles Davis", tracks: albumTracks)
        XCTAssertNotNil(state.activeAlbumSessionTracker)
        await state.removeTracksFromLibrary([albumTracks[0].id])
        assertPriorSettingsRestored("removeTracksFromLibrary(currentTrack)")
    }

    func testWaveLCrossLibraryGenerationGuardCancelsScansAndPreventsStaleWrites() async throws {
        let rootDir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveLLibSwitch-\(UUID().uuidString)", isDirectory: true)
        let libBDir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveLLibB-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: rootDir)
            try? FileManager.default.removeItem(at: libBDir)
        }

        let state = AppState(
            appDataDirectory: rootDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()

        // Create real WAV files in Library A so Mastering Atlas & Harmonic scans do real async work
        let wav1 = rootDir.appendingPathComponent("libA_track1.wav")
        let wav2 = rootDir.appendingPathComponent("libA_track2.wav")
        try writeDynamicEditionWAV(to: wav1, sampleRate: 48_000, durationSeconds: 4.0, delaySeconds: 0.0, linearDrive: 0.55, hardClip: false)
        try writeDynamicEditionWAV(to: wav2, sampleRate: 48_000, durationSeconds: 4.0, delaySeconds: 0.0, linearDrive: 0.65, hardClip: false)
        let attrs1 = try FileManager.default.attributesOfItem(atPath: wav1.path)
        let attrs2 = try FileManager.default.attributesOfItem(atPath: wav2.path)

        let trackA1 = Track(
            filePath: wav1.path,
            fileSize: (attrs1[.size] as? NSNumber)?.int64Value ?? 0,
            dateModified: (attrs1[.modificationDate] as? Date) ?? Date(),
            format: .wav,
            sampleRate: 48_000,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 4.0,
            isLossless: true,
            title: "Library A Track 1",
            artists: ["Artist A"],
            album: "Album A",
            year: 1995
        )
        let trackA2 = Track(
            filePath: wav2.path,
            fileSize: (attrs2[.size] as? NSNumber)?.int64Value ?? 0,
            dateModified: (attrs2[.modificationDate] as? Date) ?? Date(),
            format: .wav,
            sampleRate: 48_000,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 4.0,
            isLossless: true,
            title: "Library A Track 2",
            artists: ["Artist A"],
            album: "Album A",
            year: 1995
        )
        try await state.database.upsertTracks([trackA1, trackA2])
        await state.reloadTracksFromDatabase()

        // Seed Wave L in-memory caches on Library A
        state.sonicEnergyByTrackID[trackA1.id] = 0.77
        state.physicalEditions = [
            PhysicalEdition(albumKey: "artist a|album a", artist: "Artist A", title: "Album A", format: .lp12)
        ]
        state.heardInFullSessions = [
            AlbumSessionRecord(
                albumKey: "artist a|album a",
                albumTitle: "Album A",
                albumArtist: "Artist A",
                medium: .vinylLP12,
                startedAt: Date(),
                endedAt: Date(),
                tracksHeard: 2,
                tracksTotal: 2,
                skipped: 0,
                sideBreaks: 0,
                heardInFull: true,
                listenedSeconds: 8
            )
        ]
        state.editionCompareState = WaveLEditionCompareState(trackA: trackA1, trackB: trackA2, isAuditioning: true)
        state.isABXBlindSessionActive = true
        let previousQueueSnapshot = state.queueManager.snapshot()
        state.queueManager.replaceQueue([trackA1.id, trackA2.id], startAt: 0, tracksByID: state.tracksByID)
        state.syncQueueSnapshot()
        state.pushQueueMutationUndo(actionName: "Arrange Queue by Flow", previous: previousQueueSnapshot)
        XCTAssertTrue(state.canUndoQueueMutation)

        // Create empty destination Library B
        let libB = try state.createNewLibrary(name: "Library B", at: libBDir)

        // Start BOTH Wave L background scans on Library A and switch to Library B while in flight
        let genBefore = state.waveLLibraryGeneration
        state.measureMissingMasteringAtlasTracks()
        state.analyzeMissingHarmonicTracks()
        XCTAssertTrue(state.isMeasuringMasteringAtlas)
        XCTAssertTrue(state.isAnalyzingHarmonicLibrary)

        let outcome = await state.switchLibrary(to: libB, stopActivePlayback: true, discardUnsavedEdits: true)
        XCTAssertTrue(outcome.succeeded, outcome.errorMessage ?? "switchLibrary failed")
        XCTAssertGreaterThan(state.waveLLibraryGeneration, genBefore)

        // Verify active scans were cancelled and ALL Wave L caches & audition flags cleared immediately
        XCTAssertFalse(state.isMeasuringMasteringAtlas)
        XCTAssertFalse(state.isAnalyzingHarmonicLibrary)
        XCTAssertNil(state.masteringAtlasMeasureTask)
        XCTAssertNil(state.harmonicAnalysisTask)
        XCTAssertEqual(state.masteringAtlasSummary, .empty)
        XCTAssertTrue(state.harmonicAnalysesByTrackID.isEmpty)
        XCTAssertTrue(state.sonicEnergyByTrackID.isEmpty)
        XCTAssertTrue(state.heardInFullSessions.isEmpty)
        XCTAssertTrue(state.physicalEditions.isEmpty)
        XCTAssertNil(state.editionCompareState.trackA)
        XCTAssertFalse(state.editionCompareState.isAuditioning)
        XCTAssertFalse(state.isABXBlindSessionActive)
        XCTAssertFalse(state.canUndoQueueMutation, "Library switch must clear Library A queue undo history")
        XCTAssertFalse(state.canRedoQueueMutation, "Library switch must clear Library A queue redo history")
        let undoResultAfterSwitch = await state.undoQueueMutation()
        XCTAssertFalse(undoResultAfterSwitch, "Undo after library switch must never restore outgoing Library A queue")
        XCTAssertTrue(state.queueTrackIDs.isEmpty)

        // Give any cancelled outgoing tasks time to unwind and verify ZERO stale rows leaked into Library B's DB!
        try await Task.sleep(nanoseconds: 250_000_000)
        let destStats = try await state.database.fetchLibraryStats()
        XCTAssertEqual(destStats.totalTracks, 0, "Outgoing Mastering Atlas scan must NEVER write Library A tracks into Library B")
        let destHarmonic = try await state.database.fetchHarmonicAnalyses(trackIDs: [trackA1.id, trackA2.id])
        XCTAssertTrue(destHarmonic.isEmpty, "Outgoing Harmonic scan must NEVER write Library A analyses into Library B")
        let destPhysical = try await state.database.fetchAllPhysicalEditions()
        XCTAssertTrue(destPhysical.isEmpty)
        XCTAssertTrue(state.harmonicAnalysesByTrackID.isEmpty)
        XCTAssertEqual(state.masteringAtlasSummary, .empty)

        // Direct resetWaveLStateForLibrarySwitch() guard also bumps generation and cancels active work
        let genAfterSwitch = state.waveLLibraryGeneration
        state.sonicEnergyByTrackID[trackA1.id] = 0.42
        state.resetWaveLStateForLibrarySwitch()
        XCTAssertEqual(state.waveLLibraryGeneration, genAfterSwitch + 1)
        XCTAssertTrue(state.sonicEnergyByTrackID.isEmpty)
    }

    func testL1StopEditionCompareAuditionCleansUpPrivateAuditionOnTeardown() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveLAudition-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(appDataDirectory: dir, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        state.preferences.hasCompletedOnboarding = true

        let trackA = Track(filePath: "/Users/archive/a.flac", format: .flac, durationSeconds: 240, isLossless: true, title: "Edition A")
        let trackB = Track(filePath: "/Users/archive/b.flac", format: .flac, durationSeconds: 240, isLossless: true, title: "Edition B")

        // 1. Direct stopEditionCompareAudition() clears audition flags and private ABX isolation
        state.editionCompareState = WaveLEditionCompareState(
            trackA: trackA,
            trackB: trackB,
            activePosition: .b,
            isSwitching: true,
            isAuditioning: true
        )
        state.isEditionComparePresented = true
        state.isABXBlindSessionActive = true
        state.playbackEngine.setABXGainTrimDb(-5.25)

        state.stopEditionCompareAudition()
        XCTAssertFalse(state.editionCompareState.isAuditioning)
        XCTAssertFalse(state.editionCompareState.isSwitching)
        XCTAssertFalse(state.isABXBlindSessionActive)
        XCTAssertFalse(state.playbackEngine.isPrivateABXAuditionActive)

        // 2. Closing EditionCompareWindowController tears down audition cleanly so Compare never leaves private audition active
        EditionCompareWindowController.shared.present(appState: state)
        state.isEditionComparePresented = true
        state.editionCompareState.isAuditioning = true
        state.editionCompareState.isSwitching = true
        state.isABXBlindSessionActive = true

        EditionCompareWindowController.shared.close()
        XCTAssertFalse(state.isEditionComparePresented)
        XCTAssertFalse(state.editionCompareState.isAuditioning)
        XCTAssertFalse(state.editionCompareState.isSwitching)
        XCTAssertFalse(state.isABXBlindSessionActive)
        XCTAssertFalse(state.playbackEngine.isPrivateABXAuditionActive)
    }

    // MARK: - Deterministic Audio & Fixture Helpers

    private func writeDynamicEditionWAV(
        to url: URL,
        sampleRate: Int,
        durationSeconds: Double,
        delaySeconds: Double,
        linearDrive: Double,
        hardClip: Bool
    ) throws {
        let totalFrames = Int((Double(sampleRate) * durationSeconds).rounded())
        let channels = 2
        let dataSize = totalFrames * channels * 2
        var wav = Data(capacity: 44 + dataSize)
        func u32(_ v: UInt32) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 4)) }
        func u16(_ v: UInt16) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 2)) }
        wav.append(contentsOf: "RIFF".utf8); u32(UInt32(36 + dataSize)); wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8); u32(16); u16(1); u16(UInt16(channels))
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * channels * 2)); u16(UInt16(channels * 2)); u16(16)
        wav.append(contentsOf: "data".utf8); u32(UInt32(dataSize))

        // Irregular rhythmic onset sequence so 100 Hz envelope cross-correlation has an unambiguous peak
        let onsets: [(time: Double, freq: Double, amp: Double, decay: Double)] = [
            (0.35, 220.0, 0.95, 7.5),
            (1.10, 329.6, 0.72, 6.0),
            (1.95, 440.0, 1.00, 8.0),
            (2.80, 293.7, 0.65, 5.5),
            (3.55, 523.3, 0.92, 7.0),
            (4.45, 261.6, 0.85, 6.5),
            (5.20, 392.0, 1.00, 8.5),
            (6.40, 349.2, 0.78, 6.0),
            (7.15, 493.9, 0.96, 7.5),
            (8.20, 246.9, 0.88, 6.5),
            (9.05, 440.0, 0.90, 7.0)
        ]

        let sr = Double(sampleRate)
        for frame in 0..<totalFrames {
            let t = Double(frame) / sr - delaySeconds
            var s = 0.0
            if t >= 0 {
                // Quiet harmonic bed + sharp transient chord hits
                s += 0.04 * sin(2.0 * Double.pi * 146.8 * t)
                for hit in onsets {
                    let dt = t - hit.time
                    if dt >= 0 && dt < 0.85 {
                        let env = exp(-dt * hit.decay) * min(1.0, dt / 0.004)
                        let tone = sin(2.0 * Double.pi * hit.freq * dt)
                            + 0.45 * sin(2.0 * Double.pi * hit.freq * 1.5 * dt)
                            + 0.25 * sin(2.0 * Double.pi * hit.freq * 3.0 * dt)
                        s += hit.amp * env * tone * 0.55
                    }
                }
            }
            var driven = s * linearDrive
            if hardClip {
                driven = min(1.0, max(-1.0, driven))
            } else {
                driven = min(0.92, max(-0.92, driven))
            }
            var sample16 = Int16((driven * 32_767.0).rounded()).littleEndian
            wav.append(Data(bytes: &sample16, count: 2))
            wav.append(Data(bytes: &sample16, count: 2))
        }
        try wav.write(to: url, options: .atomic)
    }

    private func makeRichFingerprint(
        integratedLUFS: Double,
        lra: Double,
        truePeak: Double,
        samplePeak: Double,
        dr: Double,
        crest: Double,
        clippedRuns: Int,
        duration: Double,
        ltasOffsetDB: Double,
        highShelfDB: Double,
        ceilingBrickwall: Bool
    ) -> MasterFingerprint {
        let count = Int(duration)
        var timeline: [Float] = []
        timeline.reserveCapacity(count)
        for sec in 0..<count {
            let phase = Double(sec) / max(1.0, duration)
            let phrase = sin(phase * Double.pi * 6.0) * (ceilingBrickwall ? 1.8 : 4.6)
            let micro = cos(Double(sec) * 0.37) * (ceilingBrickwall ? 0.7 : 1.9)
            let introFade = sec < 8 ? -Double(8 - sec) * 1.4 : 0.0
            let outroFade = sec > count - 10 ? -Double(sec - (count - 10)) * 1.6 : 0.0
            timeline.append(Float(integratedLUFS + phrase + micro + introFade + outroFade))
        }

        var ltas: [Double] = []
        ltas.reserveCapacity(ThirdOctaveBands.count)
        for i in 0..<ThirdOctaveBands.count {
            let base = -28.0 - Double(i) * 0.45 + ltasOffsetDB
            let shelf = i >= 21 ? highShelfDB * min(1.0, Double(i - 20) / 5.0) : 0.0
            let bassBump = (i >= 4 && i <= 8 && ceilingBrickwall) ? 1.4 : 0.0
            ltas.append(base + shelf + bassBump)
        }

        var hist = [Float](repeating: 0, count: MasterFingerprint.histogramBinCount)
        for bin in 0..<MasterFingerprint.histogramBinCount {
            let db = MasterFingerprint.histogramBinLowerEdgeDBFS(index: bin)
            if ceilingBrickwall {
                let body = exp(-pow((db + 3.2) / 5.5, 2.0)) * 1200.0
                let wall = db >= -0.4 ? 5400.0 : 0.0
                hist[bin] = Float(body + wall)
            } else {
                let bell = exp(-pow((db + 11.5) / 5.2, 2.0)) * 1600.0
                hist[bin] = Float(bell)
            }
        }

        return MasterFingerprint(
            integratedLUFS: integratedLUFS,
            loudnessRangeLU: lra,
            truePeakDBTP: truePeak,
            samplePeakDBFS: samplePeak,
            dynamicRangeDR: dr,
            crestFactorDB: crest,
            clippedRunCount: clippedRuns,
            stereoCorrelation: 0.62,
            sideMidRatioDB: -7.8,
            amplitudeHistogramBins: hist,
            ltasThirdOctaveDB: ltas,
            shortTermLUFSTimeline: timeline,
            alignmentEnvelope100Hz: [],
            durationSeconds: duration,
            sampleRate: 44_100,
            channels: 2
        )
    }

    private func makeRichWaveform(duration: Double, compressed: Bool) -> WaveformEnvelope {
        let bins = 240
        var peaks: [Float] = []
        var rms: [Float] = []
        var spectral: [SpectralWaveformBin] = []
        peaks.reserveCapacity(bins)
        rms.reserveCapacity(bins)
        spectral.reserveCapacity(bins)
        for i in 0..<bins {
            let t = Double(i) / Double(bins)
            let phrase = 0.48 + 0.32 * sin(t * Double.pi * 7.0) + 0.14 * cos(t * Double.pi * 19.0)
            let p = compressed ? min(0.99, max(0.68, phrase * 1.35)) : min(0.88, max(0.16, phrase * 0.88))
            peaks.append(Float(p))
            rms.append(Float(p * (compressed ? 0.82 : 0.56)))
            let low = Float(0.38 + 0.22 * sin(t * Double.pi * 4.0))
            let mid = Float(0.42 + 0.15 * cos(t * Double.pi * 9.0))
            let high = Float((compressed ? 0.34 : 0.22) + 0.12 * sin(t * Double.pi * 13.0))
            spectral.append(SpectralWaveformBin(lowPower: max(0.05, low), midPower: max(0.05, mid), highPower: max(0.05, high)))
        }
        return WaveformEnvelope(
            peaks: peaks,
            rms: rms,
            sampleRate: 44_100,
            durationSeconds: duration,
            spectralBins: spectral,
            spectralVersion: SpectralWaveformLayout.currentSpectralVersion
        )
    }
}
