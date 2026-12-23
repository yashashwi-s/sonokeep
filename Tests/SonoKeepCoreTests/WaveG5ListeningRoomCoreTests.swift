import CoreGraphics
import Foundation
import SQLite3
import XCTest
@testable import SonoKeepCore

final class WaveG5ListeningRoomCoreTests: XCTestCase {
    func testLegacyProfilesAndDormantTreatments() throws {
        let json = #"{"id":"10000000-0000-0000-0000-000000000001","name":"G4","sharedAppearance":{"stageStyle":"vinylStage"}}"#
        let legacy = try JSONDecoder().decode(StudioProfileDocument.self, from: Data(json.utf8))
        XCTAssertEqual(legacy.sharedAppearance.stageStyle, .vinylStage)
        XCTAssertEqual(legacy.sharedAppearance.meterFace, .standard)
        XCTAssertEqual(legacy.sharedAppearance.linerTreatment, .standard)
        XCTAssertEqual(legacy.sharedAppearance.lyricsTreatment, .standard)
        XCTAssertEqual(StudioMeterFace.allCases.filter { !$0.isStudioPass }, [.standard])
        XCTAssertEqual(StudioLinerTreatment.allCases.filter { !$0.isStudioPass }, [.standard])
        XCTAssertEqual(StudioLyricsTreatment.allCases.filter { !$0.isStudioPass }, [.standard])
        XCTAssertEqual(StudioStageStyle.reelToReel.displayName, "Open Reel")
        XCTAssertEqual(StudioStageStyle.reelToReel.systemImage, "recordingtape")

        let paid = StudioAppearancePreferences(stageStyle: .reelToReel, meterFace: .blackLaboratory,
                                               linerTreatment: .swissCatalogue, lyricsTreatment: .libretto)
        let profile = StudioProfileDocument(name: "Listening Room", sharedAppearance: paid)
        let decoded = try JSONDecoder().decode(StudioProfileDocument.self, from: JSONEncoder().encode(profile))
        XCTAssertEqual(decoded.sharedAppearance, paid)
        for platform in [StudioPlatformScope.macOS, .iOS, .iPadOS, .all] {
            XCTAssertEqual(decoded.paidFeatures(for: platform), [.stageStyle, .meterFace, .linerTreatment, .lyricsTreatment])
        }
        for mobile in [true, false] {
            let free = paid.resolvedForEntitlement(hasStudioPass: false, isMobile: mobile)
            XCTAssertEqual(free, .default)
            var edited = free
            edited.scheme = .dark
            edited.meterFace = .precisionIvory
            let merged = paid.mergingFreeChanges(from: edited, baselineFree: free)
            var expected = paid
            expected.scheme = .dark
            XCTAssertEqual(merged.resolvedForEntitlement(hasStudioPass: true, isMobile: mobile), expected)
            XCTAssertTrue(merged.resolvedForEntitlement(hasStudioPass: false).usedStudioPassFeatures.isEmpty)
        }
    }

    private func sleeve(_ hash: String, _ draw: (CGContext) -> Void) throws -> ArtworkArchiveSignature {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 48, height: 48, bitsPerComponent: 8,
                                          bytesPerRow: 192, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.clear(CGRect(x: 0, y: 0, width: 48, height: 48))
        draw(ctx)
        return ArtworkArchiveExtractor.extract(from: try XCTUnwrap(ctx.makeImage()), artworkHash: hash)
    }

    func testArchiveRetainsNeutralPixelsAndDistinguishesMissingArtwork() throws {
        let full = CGRect(x: 0, y: 0, width: 48, height: 48)
        let red = try sleeve("red") {
            $0.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            $0.fill(full)
        }
        XCTAssertEqual(red.classification, .chromatic)
        XCTAssertEqual(red.chromaticCoverage, 1)
        XCTAssertEqual(red.primaryHex, "#FF0000")
        XCTAssertEqual(red.dominantOKLCH.h, 29.23, accuracy: 0.1)

        let photo = try sleeve("photo") {
            $0.setFillColor(gray: 0, alpha: 1)
            $0.fill(full)
            $0.setFillColor(gray: 1, alpha: 1)
            $0.fill(CGRect(x: 0, y: 0, width: 24, height: 48))
        }
        XCTAssertEqual(photo.classification, .monochrome)
        XCTAssertEqual(photo.averageLightness, 0.5, accuracy: 0.001)
        XCTAssertEqual(photo.chromaticCoverage, 0)
        let logo = try sleeve("logo") {
            $0.setFillColor(gray: 0, alpha: 1)
            $0.fill(full)
            $0.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            $0.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        XCTAssertEqual(logo.classification, .monochrome)
        XCTAssertGreaterThan(logo.chromaticCoverage, 0)
        let missing = try sleeve("empty") { _ in }
        XCTAssertEqual(missing.classification, .missingArtwork)
        XCTAssertNil(missing.primaryHex)
    }

    private func signature(_ hash: String, _ hue: Double, _ lightness: Double = 0.6,
                           neutral: Bool = false, version: Int = 1) -> ArtworkArchiveSignature {
        ArtworkArchiveSignature(artworkHash: hash, schemaVersion: version,
                                classification: neutral ? .monochrome : .chromatic,
                                dominantOKLCH: .init(l: lightness, c: neutral ? 0 : 0.2, h: hue),
                                averageLightness: lightness, chromaticCoverage: neutral ? 0 : 1,
                                primaryHex: "#AA6622", updatedAt: Date(timeIntervalSince1970: 100))
    }

    func testArchiveHueOriginAlternatingLightnessAndStableAlbumIdentity() {
        let ordered = [
            signature("red-dark", 25, 0.2), signature("red-light", 29, 0.8),
            signature("light", 30, 0.8), signature("dark", 34, 0.2),
            signature("ochre", 85), signature("green", 145), signature("cobalt", 265),
            signature("plum", 325), signature("wrap", 24), signature("silver", 0, 0.9, neutral: true),
            signature("charcoal", 0, 0.2, neutral: true), .missingArtwork(artworkHash: "absent")
        ]
        let sorted = ordered.reversed().sorted {
            ArtworkArchiveSorter.sortKey(for: $0) < ArtworkArchiveSorter.sortKey(for: $1)
        }
        XCTAssertEqual(sorted, ordered)
        XCTAssertLessThan(ArtworkArchiveSorter.sortKey(for: nil, albumTitle: "a", albumID: "z"),
                          ArtworkArchiveSorter.sortKey(for: nil, albumTitle: "B", albumID: "a"))
        let keys = (0..<20_001).map {
            ArtworkArchiveSorter.sortKey(for: ordered[0], albumTitle: "Same", albumID: String($0))
        }
        XCTAssertEqual(Set(keys).count, keys.count)
        XCTAssertEqual(keys.sorted(), keys.reversed().sorted())
    }

    func testArchiveBatchPersistenceAndVersionIsolation() async throws {
        let db = try LibraryDatabase(inMemory: true)
        XCTAssertEqual(LibraryDatabase.currentSchemaVersion, 8)
        let records = (0..<1001).map { signature(String($0), Double($0 % 360)) }
        try await db.upsertArtworkArchiveSignatures(records)
        try await db.upsertArtworkArchiveSignatures([signature("0", 90), signature("0", 180, version: 2)])
        let all = try await db.fetchAllArtworkArchiveSignatures()
        let batch = try await db.fetchArtworkArchiveSignatures(hashes: records.map(\.artworkHash) + ["absent", "0"])
        let empty = try await db.fetchArtworkArchiveSignatures(hashes: [])
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(batch, all)
        XCTAssertEqual(batch.count, records.count)
        XCTAssertEqual(batch["0"], signature("0", 90))
        XCTAssertEqual(batch["1000"], records.last)
    }

    func testExistingV7LibraryGetsArchiveOnReopen() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("legacy.sqlite")
        let legacy = try LibraryDatabase(url: url)
        try await legacy.execute("DROP TABLE artwork_archive_signatures")
        await legacy.close()

        let reopened = try LibraryDatabase(url: url)
        let entry = signature("reopened", 42)
        try await reopened.upsertArtworkArchiveSignatures([entry])
        let fetched = try await reopened.fetchAllArtworkArchiveSignatures()
        XCTAssertEqual(fetched[entry.artworkHash], entry)
        await reopened.close()
    }

    func testReelAreaAnglesAndTangentContacts() {
        typealias Reel = ReelTransportGeometry
        for second in 0...200 {
            let reel = Reel(elapsed: Double(second), duration: 200)
            let s = reel.supplyRadius, t = reel.takeUpRadius
            XCTAssertEqual(s * s + t * t, 76 * 76 + 30 * 30, accuracy: 1e-8)
            XCTAssertEqual(reel.supplyAngleRadians, 112 * Double(second) / (76 + s), accuracy: 1e-9)
            XCTAssertEqual(reel.takeUpAngleRadians, 112 * Double(second) / (30 + t), accuracy: 1e-9)
            let a = reel.supplyGuide.packContact, b = reel.supplyGuide.rollerEntry
            XCTAssertEqual(hypot(a.x - 130, a.y - 108), s, accuracy: 1e-8)
            XCTAssertEqual(hypot(b.x - 80, b.y - 220), 8, accuracy: 1e-8)
            XCTAssertEqual((a.x - 130) * (b.x - a.x) + (a.y - 108) * (b.y - a.y), 0, accuracy: 1e-8)
        }
        let target = Reel(elapsed: 75, duration: 200)
        XCTAssertEqual([195, 0, 75].map { Reel(elapsed: Double($0), duration: 200) }.last, target)
        XCTAssertEqual(Reel(elapsed: 250, duration: 200).supplyRadius, 30)
        XCTAssertEqual(Reel.supplyCenter.snapped(scale: 0.333, displayScale: 2).x, 43.5)
    }

    func testUnknownDurationOnlyAdvancesTheCounter() {
        for duration: Double? in [nil, 0, -1, .infinity] {
            let reel = ReelTransportGeometry(elapsed: 3661.75, duration: duration)
            XCTAssertNil(reel.progress)
            XCTAssertEqual(reel.supplyAngleRadians, 0)
            XCTAssertEqual(reel.takeUpAngleRadians, 0)
            XCTAssertEqual(reel.supplyRadius, 76)
            XCTAssertEqual(reel.takeUpRadius, 30)
            XCTAssertEqual(reel.counter, "01:01:01.7")
        }
        XCTAssertEqual(ReelTransportGeometry.formatTapeCounter(-1), "00:00:00.0")
    }

    private func track(_ number: Int, disc: Int?, album: String = "Songs") -> Track {
        Track(filePath: "/music/\(album)/\(number).flac", format: .flac, durationSeconds: 120,
              title: "Track \(number)", album: album, albumArtists: ["Ensemble"], trackNumber: number,
              discNumber: disc, year: 1990, catalogNumber: "SK-1", recordLabel: "Label",
              composers: ["Writer"], conductors: ["Conductor"], performers: ["Piano"], orchestra: "Orchestra")
    }

    func testLinerSeparatesSharedPersonnelAndPreservesDiscTagsAndCoverage() {
        var a = track(2, disc: 1)
        a.composers.append("Guest")
        a.dynamicRangeDR = 12
        a.spectralVerdict = SpectralVerdict.verifiedLossless.rawValue
        var b = track(1, disc: 3)
        b.format = .alac
        b.dynamicRangeDR = 10
        b.recordLabel = "Other"
        let c = track(4, disc: nil)
        let result = AlbumLinerDocument.build(albumTitle: "Songs", albumArtist: "Ensemble", tracks: [c, b, a])
        XCTAssertEqual(result.discs.map(\.discNumber), [1, 3, nil])
        XCTAssertEqual(result.sharedCredits.composers, ["Writer"])
        XCTAssertEqual(result.sharedCredits.conductors, ["Conductor"])
        XCTAssertEqual(result.sharedCredits.orchestra, "Orchestra")
        XCTAssertEqual(result.sharedCredits.performers, ["Piano"])
        XCTAssertEqual(result.sharedCredits.year, 1990)
        XCTAssertEqual(result.sharedCredits.catalogNumber, "SK-1")
        XCTAssertNil(result.sharedCredits.recordLabel)
        XCTAssertEqual(result.discs[0].tracks[0].exceptionCredits.composers, ["Guest"])
        XCTAssertEqual(result.discs[1].tracks[0].exceptionCredits.recordLabel, "Other")
        XCTAssertNil(result.colophon.unifiedSpec)
        XCTAssertEqual(result.discs[1].tracks[0].specBadge?.format, .alac)
        XCTAssertEqual(result.colophon.averageDR14, 11)
        XCTAssertEqual(result.colophon.analyzedDRCount, 2)
        XCTAssertEqual(result.colophon.spectralVerdict, .unscanned)
        XCTAssertEqual(result.colophon.verdictCounts[.verifiedLossless], 1)
    }

    func testLocalVersionsUseActualEvidenceAndExcludeOtherArtists() throws {
        let original = track(1, disc: 1)
        var remaster = track(1, disc: 1, album: "Songs (2015 Remaster)")
        remaster.year = 2015
        remaster.catalogNumber = "SK-2"
        remaster.sampleRate = 96_000
        remaster.bitDepth = 24
        remaster.dynamicRangeDR = 9
        var foreign = track(2, disc: 1)
        foreign.albumArtists = ["Someone else"]
        let result = AlbumLinerDocument.build(
            albumTitle: "Songs", albumArtist: "Ensemble", tracks: [original],
            allLibraryTracks: [original, remaster, foreign], verdictsByTrackID: [remaster.id: .fakeHiRes]
        )
        XCTAssertEqual(result.colophon.unifiedSpec?.format, .flac)
        XCTAssertNil(result.discs[0].tracks[0].specBadge)
        XCTAssertNil(result.colophon.averageDR14)
        XCTAssertEqual(result.colophon.spectralVerdict, .unscanned)
        XCTAssertEqual(result.localVersions.count, 2)
        let edition = try XCTUnwrap(result.localVersions.first { $0.year == 2015 })
        XCTAssertEqual(edition.title, remaster.album)
        XCTAssertEqual(edition.editionQualifier, "2015 Remaster")
        XCTAssertEqual(edition.catalogNumber, "SK-2")
        XCTAssertEqual(edition.sampleRateHz, 96_000)
        XCTAssertEqual(edition.bitDepth, 24)
        XCTAssertEqual(edition.trackIDs, [remaster.id])
        XCTAssertEqual(edition.totalDurationSeconds, 120)
        XCTAssertEqual(edition.averageDR14, 9)
        XCTAssertEqual(edition.spectralVerdict, .fakeHiRes)
    }

    func testLibrettoEnhancedInkAndFinalBoundary() throws {
        let lyrics = LyricsData(syncedLRC: "[00:01]<00:01>Sing <00:02>now\n[00:04]Again")
        let line = try XCTUnwrap(LibrettoLayout.stanzas(for: lyrics).first?.lines.first)
        XCTAssertEqual(line.words.map(\.text), ["Sing ", "now"])
        XCTAssertEqual(LibrettoInkProgress.wordFillFraction(wordIndex: 0, in: line, at: 0.9), 0)
        XCTAssertEqual(LibrettoInkProgress.wordFillFraction(wordIndex: 0, in: line, at: 1.25), 0.25)
        XCTAssertEqual(LibrettoInkProgress.wordFillFraction(wordIndex: 0, in: line, at: 2.5), 1)
        XCTAssertEqual(LibrettoInkProgress.wordFillFraction(wordIndex: 1, in: line, at: 3, nextLineStart: 4), 0.5)
        XCTAssertEqual(LibrettoInkProgress.wordFillFraction(wordIndex: 1, in: line, at: 3), 1)
        XCTAssertEqual(LibrettoInkProgress.wordFillFraction(wordIndex: -1, in: line, at: 3), 0)
    }

    func testLibrettoDiscreteAndPlainTextFallbacks() throws {
        for text in ["[00:01]Line", "[00:01]<00:01>A <00:01>B", "[00:01]<00:01>שלום <00:02>world"] {
            let line = try XCTUnwrap(LibrettoLayout.stanzas(for: LyricsData(syncedLRC: text)).first?.lines.first)
            XCTAssertTrue(line.usesDiscreteInk)
            XCTAssertEqual(LibrettoInkProgress.wordFillFraction(wordIndex: 0, in: line, at: 0.5), 0)
            XCTAssertEqual(LibrettoInkProgress.wordFillFraction(wordIndex: 0, in: line, at: 1.5), 1)
        }
        let plain = LibrettoLayout.stanzas(for: LyricsData(plainText: "One\r\nTwo\r\n\r\nThree"))
        XCTAssertEqual(plain.map { $0.lines.map(\.text) }, [["One", "Two"], ["Three"]])
        XCTAssertNil(plain[0].lines[0].timestampSeconds)
        XCTAssertEqual(LibrettoInkProgress.wordFillFraction(wordIndex: 0, in: plain[0].lines[0], at: 500), 0)
    }

    func testSignOffBlocker1ExistingV7DatabaseCreatesPracticeLoopsTableOnReopen() async throws {
        let dbURL = FileManager.default.temporaryDirectory.appendingPathComponent("v7_reopen_loops_\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: dbURL) }

        // Create a v7 database and simulate an older v7 file created before track_practice_loops existed.
        do {
            let db = try LibraryDatabase(url: dbURL)
            await db.close()
        }
        var rawHandle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &rawHandle), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(rawHandle, "DROP TABLE IF EXISTS track_practice_loops;", nil, nil, nil), SQLITE_OK)
        sqlite3_close(rawHandle)

        // Reopen through v7 fast path and confirm Named Practice Loops persist cleanly.
        let reopened = try LibraryDatabase(url: dbURL)
        let loop = TrackPracticeLoop(trackID: UUID(), trackPath: "/music/reopen.flac", name: "Bridge", startSeconds: 12.0, endSeconds: 24.5)
        try await reopened.upsertPracticeLoop(loop)
        let loaded = try await reopened.fetchPracticeLoops(forTrackID: loop.trackID, trackPath: loop.trackPath)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].name, "Bridge")
        await reopened.close()
    }

    func testSignOffBlockers4And5FreeTimelineSwitchAfterEntitlementLossAndFreeDocking() {
        // Blocker 4: Stored .minimalLine stays dormant while free user switches waveform -> miniSpectrum
        var stored = StudioWorkspaceExtensions(seekbarStyle: .minimalLine, lastFreeSeekbarStyle: .waveformBar)
        let baselineFree = stored.resolvedForEntitlement(hasStudioPass: false)
        XCTAssertEqual(baselineFree.seekbarStyle, .waveformBar)

        var editedFree = baselineFree
        editedFree.seekbarStyle = .miniSpectrum
        stored = stored.mergingFreeChanges(from: editedFree, baselineFree: baselineFree)
        XCTAssertEqual(stored.seekbarStyle, .minimalLine, "Dormant paid .minimalLine stays preserved for re-entitlement")
        XCTAssertEqual(stored.lastFreeSeekbarStyle, .miniSpectrum)
        XCTAssertEqual(stored.resolvedForEntitlement(hasStudioPass: false).seekbarStyle, .miniSpectrum)

        // Blocker 5: Screen-edge docking is free and survives entitlement loss and free merges
        XCTAssertFalse(StudioMiniPlayerDock.topEdge.isStudioPass)
        XCTAssertFalse(StudioMiniPlayerDock.bottomEdge.isStudioPass)
        let paidListening = StudioListeningPreferences(miniPlayerStyle: .microStrip, miniPlayerDock: .bottomEdge)
        let resolvedListening = paidListening.resolvedForEntitlement(hasStudioPass: false)
        XCTAssertEqual(resolvedListening.miniPlayerStyle, .standard)
        XCTAssertEqual(resolvedListening.miniPlayerDock, .bottomEdge)

        var editedListening = resolvedListening
        editedListening.miniPlayerDock = .topEdge
        let mergedListening = paidListening.mergingFreeChanges(from: editedListening, baselineFree: resolvedListening)
        XCTAssertEqual(mergedListening.miniPlayerDock, .topEdge)
        XCTAssertEqual(mergedListening.miniPlayerStyle, .microStrip, "Dormant paid mini-player skin stays preserved")
    }
}
