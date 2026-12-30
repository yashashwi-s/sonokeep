import AppKit
import CoreGraphics
import ImageIO
import PDFKit
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

final class UIV2RadioInsightsTests: XCTestCase {

    // MARK: - Helpers

    private func makeTrack(
        title: String = "Track",
        artist: String = "Artist",
        album: String = "Album",
        format: AudioFormat = .flac,
        sampleRate: Int = 44_100,
        bitDepth: Int = 16,
        fileSize: Int64 = 30_000_000,
        isLossless: Bool = true,
        isHiRes: Bool = false,
        dr: Int? = nil,
        playCount: Int = 0,
        spectralVerdict: SpectralVerdict? = nil,
        durationSeconds: Double = 240
    ) -> Track {
        Track(
            filePath: "/Music/\(artist)/\(album)/\(title).\(format.defaultFileExtension)",
            fileSize: fileSize,
            format: format,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            durationSeconds: durationSeconds,
            isLossless: isLossless,
            isHiRes: isHiRes,
            dynamicRangeDR: dr,
            title: title,
            artists: [artist],
            album: album,
            albumArtists: [artist],
            playCount: playCount,
            spectralVerdict: spectralVerdict?.rawValue
        )
    }

    private func pngPixelDimensionsAndDescription(from data: Data) -> (width: Int, height: Int, description: String?)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        let pngDict = props[kCGImagePropertyPNGDictionary] as? [CFString: Any]
        let desc = pngDict?[kCGImagePropertyPNGDescription] as? String
        return (w, h, desc)
    }

    // MARK: - 1. Collection Insights Bucket Aggregation

    func testCollectionInsightsAggregatesAllSixCardsAccurately() {
        let oneGB: Int64 = 1_073_741_824
        var tracks: [Track] = [
            // Format + Resolution + DR + Integrity + Storage
            makeTrack(title: "T1", artist: "Miles Davis", format: .flac, sampleRate: 44_100, bitDepth: 16, fileSize: oneGB, isLossless: true, dr: 14, playCount: 40, spectralVerdict: .verifiedLossless),
            makeTrack(title: "T2", artist: "Miles Davis", format: .flac, sampleRate: 48_000, bitDepth: 16, fileSize: oneGB, isLossless: true, dr: 11, playCount: 10, spectralVerdict: .upsampled44to48),
            makeTrack(title: "T3", artist: "Radiohead", format: .flac, sampleRate: 48_000, bitDepth: 24, fileSize: oneGB, isLossless: true, isHiRes: true, dr: 8, playCount: 25, spectralVerdict: .verifiedHiRes),
            makeTrack(title: "T4", artist: "Radiohead", format: .alac, sampleRate: 96_000, bitDepth: 24, fileSize: 2 * oneGB, isLossless: true, isHiRes: true, dr: 5, playCount: 5, spectralVerdict: .fakeHiRes),
            makeTrack(title: "T5", artist: "Aphex Twin", format: .dsf, sampleRate: 2_822_400, bitDepth: 1, fileSize: 3 * oneGB, isLossless: true, isHiRes: true, dr: 13, playCount: 60, spectralVerdict: .verifiedHiRes),
            makeTrack(title: "T6", artist: "Aphex Twin", format: .mp3, sampleRate: 44_100, bitDepth: 16, fileSize: 100_000_000, isLossless: false, dr: 6, playCount: 2, spectralVerdict: .lossy),
            makeTrack(title: "T7", artist: "Boards of Canada", format: .mp3, sampleRate: 44_100, bitDepth: 16, fileSize: 100_000_000, isLossless: false, dr: nil, playCount: 1, spectralVerdict: nil),
            makeTrack(title: "T8", artist: "Boards of Canada", format: .flac, sampleRate: 192_000, bitDepth: 24, fileSize: oneGB, isLossless: true, isHiRes: true, dr: 10, playCount: 3, spectralVerdict: .fakeLossless)
        ]

        // Add extra artists so we verify Top 10 cap
        for i in 1...12 {
            tracks.append(
                makeTrack(
                    title: "Extra \(i)",
                    artist: "Artist \(i)",
                    format: .aac,
                    sampleRate: 44_100,
                    bitDepth: 16,
                    fileSize: 10_000_000,
                    isLossless: false,
                    dr: 9,
                    playCount: i,
                    spectralVerdict: .unscanned
                )
            )
        }

        let snapshot = CollectionInsightsAggregator.compute(
            tracks: tracks,
            volumeFreeBytes: 500 * oneGB
        )

        XCTAssertEqual(snapshot.totalTrackCount, 20)

        // 1. Format (sorted descending by count: AAC 12, FLAC 4, MP3 2, ALAC 1, DSF 1)
        XCTAssertEqual(snapshot.formatBuckets.first?.format, .aac)
        XCTAssertEqual(snapshot.formatBuckets.first?.trackCount, 12)
        let flacBucket = snapshot.formatBuckets.first { $0.format == .flac }
        XCTAssertEqual(flacBucket?.trackCount, 4)

        // 2. Resolution buckets. Lossy files have no bit depth, so they are not CD quality.
        let resMap = Dictionary(uniqueKeysWithValues: snapshot.resolutionBuckets.map { ($0.kind, $0.trackCount) })
        XCTAssertEqual(resMap[.lossy], 14)         // T6 + T7 + 12 AAC
        XCTAssertEqual(resMap[.cd16_44], 1)        // T1
        XCTAssertEqual(resMap[.std16_48], 1)       // T2
        XCTAssertEqual(resMap[.hiRes24_48], 1)     // T3
        XCTAssertEqual(resMap[.hiRes24_96], 1)     // T4
        XCTAssertEqual(resMap[.hiRes24_192Plus], 2) // T5 (DSD) + T8 (192k)

        // 3. Dynamic Range buckets (DR<=6, 7-9, 10-12, 13+)
        let drMap = Dictionary(uniqueKeysWithValues: snapshot.dynamicRangeBuckets.map { ($0.kind, $0.trackCount) })
        XCTAssertEqual(snapshot.measuredDRTrackCount, 19)
        XCTAssertEqual(drMap[.drLow], 2)    // DR 5, 6
        XCTAssertEqual(drMap[.drMid], 13)   // DR 8 + 12x DR 9
        XCTAssertEqual(drMap[.drGood], 2)   // DR 10, 11
        XCTAssertEqual(drMap[.drHigh], 2)   // DR 13, 14
        XCTAssertTrue(DynamicRangeBucketKind.drLow.isCaution)
        XCTAssertFalse(DynamicRangeBucketKind.drGood.isCaution)

        // 4. Spectral Integrity (100% stacked bar + suspect count)
        XCTAssertEqual(snapshot.suspectFileCount, 3) // T2 upsampled, T4 fakeHiRes, T8 fakeLossless
        let totalPct = snapshot.integritySegments.reduce(0.0) { $0 + $1.percentage }
        XCTAssertEqual(totalPct, 100.0, accuracy: 0.01)
        XCTAssertEqual(snapshot.integritySegments.first?.rangeStart, 0.0)
        XCTAssertEqual(snapshot.integritySegments.last?.rangeEnd ?? 0, 100.0, accuracy: 0.01)

        XCTAssertEqual(snapshot.checkedFileCount, 7) // T1...T6 and T8 were scanned

        // Opening a bar shows exactly the tracks it counted.
        for bucket in snapshot.resolutionBuckets {
            let query = SearchQueryParser.parse(CollectionInsightsAggregator.searchQuery(forResolution: bucket.kind))
            XCTAssertEqual(tracks.filter { query.matches(track: $0) }.count, bucket.trackCount, "Resolution \(bucket.kind.displayLabel)")
        }
        for segment in snapshot.integritySegments {
            let query = SearchQueryParser.parse(CollectionInsightsAggregator.searchQuery(forIntegrity: segment.kind))
            XCTAssertEqual(tracks.filter { query.matches(track: $0) }.count, segment.trackCount, "Integrity \(segment.kind.displayLabel)")
        }

        // 5. Storage (sorted descending by bytes: FLAC 4GB, DSF 3GB, ALAC 2GB, MP3 200MB, AAC 120MB)
        XCTAssertEqual(snapshot.storageBuckets.first?.format, .flac)
        XCTAssertEqual(snapshot.storageBuckets.first?.gigabytes ?? 0, 4.0, accuracy: 0.01)
        XCTAssertEqual(snapshot.volumeFreeBytes, 500 * oneGB)

        // 6. Top Artists (capped at 10, sorted by plays vs tracks)
        XCTAssertEqual(snapshot.topArtistsByPlays.count, 10)
        XCTAssertEqual(snapshot.topArtistsByPlays.first?.artist, "Aphex Twin") // 62 plays
        XCTAssertEqual(snapshot.topArtistsByPlays[1].artist, "Miles Davis")    // 50 plays
        XCTAssertEqual(snapshot.topArtistsByTracks.count, 10)
        let topTrackCount = snapshot.topArtistsByTracks.first?.trackCount ?? 0
        XCTAssertEqual(topTrackCount, 2)
    }

    /// Twelve songs of a CUE sheet are one file of 600 MB, and were shown as 7 GB.
    func testSongsOfACueSheetShareOneFile() {
        let songs = (1...12).map { number -> Track in
            var song = makeTrack(title: "Song \(number)", fileSize: 600_000_000)
            song.filePath = "/Music/image.flac"
            song.cueSheetPath = "/Music/image.cue"
            song.cueTrackNumber = number
            return song
        }
        let snapshot = CollectionInsightsAggregator.compute(tracks: songs + [makeTrack(title: "Alone", fileSize: 30_000_000)])
        XCTAssertEqual(snapshot.totalLibraryBytes, 630_000_000)
        XCTAssertEqual(snapshot.storageBuckets.first?.totalBytes, 630_000_000)
        XCTAssertEqual(snapshot.formatBuckets.first?.trackCount, 13)
    }

    func testCheckedFilesWithoutAClearResultAreNotCalledUnscanned() {
        let snapshot = CollectionInsightsAggregator.compute(tracks: [
            makeTrack(title: "Checked", format: .flac, isLossless: true, isHiRes: false, dr: nil, spectralVerdict: .inconclusive),
            makeTrack(title: "New", format: .flac, isLossless: true, isHiRes: false, dr: nil, spectralVerdict: nil)
        ])
        XCTAssertEqual(snapshot.integritySegments.first { $0.kind == .inconclusive }?.trackCount, 1)
        XCTAssertEqual(snapshot.integritySegments.first { $0.kind == .unscanned }?.trackCount, 1)
        XCTAssertEqual(snapshot.checkedFileCount, 1)
    }

    // MARK: - 2. Bar-Click FocusFilterState Generation

    func testBarClickFocusFilterGeneration() {
        let mp3Track = makeTrack(title: "MP3 Track", format: .mp3, isLossless: false, isHiRes: false, dr: 8)
        let flacHiResTrack = makeTrack(title: "HiRes Track", format: .flac, sampleRate: 96_000, bitDepth: 24, isLossless: true, isHiRes: true, dr: 14)

        // Format bar click
        let (fmtTitle, fmtFilter) = CollectionInsightsAggregator.focusFilter(forFormat: .mp3)
        XCTAssertEqual(fmtTitle, "Format: MP3")
        XCTAssertEqual(fmtFilter.formats, [.mp3])
        XCTAssertTrue(fmtFilter.matches(mp3Track))
        XCTAssertFalse(fmtFilter.matches(flacHiResTrack))

        // Resolution bar click
        let (resTitle, resFilter) = CollectionInsightsAggregator.focusFilter(forResolution: .hiRes24_96)
        XCTAssertEqual(resTitle, "Resolution: 24/96")
        XCTAssertTrue(resFilter.onlyHiRes)
        XCTAssertTrue(resFilter.matches(flacHiResTrack))
        XCTAssertFalse(resFilter.matches(mp3Track))

        // Dynamic range bar click
        let (drTitle, drFilter) = CollectionInsightsAggregator.focusFilter(forDynamicRange: .drHigh)
        XCTAssertEqual(drTitle, "Dynamic Range: 13+")
        XCTAssertEqual(drFilter.minDR, 13)
        XCTAssertTrue(drFilter.matches(flacHiResTrack))
        XCTAssertFalse(drFilter.matches(mp3Track))

        // Storage bar click
        let (storageTitle, storageFilter) = CollectionInsightsAggregator.focusFilter(forStorageFormat: .flac)
        XCTAssertEqual(storageTitle, "Storage: FLAC")
        XCTAssertEqual(storageFilter.formats, [.flac])
        XCTAssertTrue(storageFilter.matches(flacHiResTrack))

        // Integrity bar click
        let (intTitle, intFilter) = CollectionInsightsAggregator.focusFilter(forIntegrity: .verifiedHiRes)
        XCTAssertEqual(intTitle, "Integrity: Hi-Res")
        XCTAssertTrue(intFilter.onlyHiRes)
        XCTAssertTrue(intFilter.onlyLossless)
    }

    // MARK: - 3. Year in Review <10h Gating & Fixed-Pixel Card Export PNG Dimensions

    @MainActor
    func testYearInReviewGatingAndExportPNGDimensions() {
        let service = YearInReviewService()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!

        let trackA = makeTrack(title: "Naima", artist: "John Coltrane", album: "Giant Steps", format: .flac, sampleRate: 96_000, bitDepth: 24, isLossless: true, isHiRes: true, dr: 13, durationSeconds: 300)
        let trackB = makeTrack(title: "So What", artist: "Miles Davis", album: "Kind of Blue", format: .flac, sampleRate: 44_100, bitDepth: 16, isLossless: true, isHiRes: false, dr: 12, durationSeconds: 360)

        let janDate = cal.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 22))!

        // Under 10 hours: 4 plays x 300s = 1200s = 0.33h
        let shortEvents = (0..<4).map { idx in
            PlayHistoryEntry(
                trackID: trackA.id,
                trackTitle: trackA.title,
                artistDisplay: trackA.primaryArtist,
                album: trackA.album,
                playedAt: janDate.addingTimeInterval(Double(idx * 600)),
                durationPlayedSeconds: 300
            )
        }
        let lockedReport = service.computeReport(
            year: 2026,
            playEvents: shortEvents,
            libraryTracks: [trackA, trackB],
            calendar: cal
        )
        XCTAssertFalse(YearInReviewGate.isUnlocked(report: lockedReport))
        XCTAssertLessThan(YearInReviewGate.progressFraction(report: lockedReport), 0.1)
        XCTAssertEqual(YearInReviewGate.unlockMessage, "Your Year in Review unlocks after 10 hours of listening.")

        // Over 10 hours: 150 plays x 300s = 45,000s = 12.5h
        let fullEvents = (0..<150).map { idx in
            let t = idx % 2 == 0 ? trackA : trackB
            return PlayHistoryEntry(
                trackID: t.id,
                trackTitle: t.title,
                artistDisplay: t.primaryArtist,
                album: t.album,
                playedAt: janDate.addingTimeInterval(Double(idx * 3600)),
                durationPlayedSeconds: 300
            )
        }
        let unlockedReport = service.computeReport(
            year: 2026,
            playEvents: fullEvents,
            libraryTracks: [trackA, trackB],
            verdictsByTrackID: [trackA.id: .verifiedHiRes, trackB.id: .verifiedLossless],
            calendar: cal
        )
        XCTAssertTrue(YearInReviewGate.isUnlocked(report: unlockedReport))
        XCTAssertEqual(YearInReviewGate.progressFraction(report: unlockedReport), 1.0, accuracy: 0.001)

        // Verify module clamping enforces minimum 3 modules
        let clampedConfig = YearInReviewExportConfiguration(
            preset: .square,
            theme: .paper,
            selectedModules: [.heroMetrics],
            hideTrackTitles: true
        )
        XCTAssertGreaterThanOrEqual(clampedConfig.selectedModules.count, 3)

        // Verify exact fixed-pixel PNG export dimensions & embedded PNG metadata for all 3 presets
        let expectedSizes: [(YearInReviewExportPreset, Int, Int)] = [
            (.story, 1080, 1920),
            (.square, 1080, 1080),
            (.wide, 1920, 1080)
        ]

        for (preset, expectedW, expectedH) in expectedSizes {
            let config = YearInReviewExportConfiguration(
                preset: preset,
                theme: .paper,
                selectedModules: Set(YearInReviewExportModule.allCases),
                hideTrackTitles: preset == .wide,
                bitPerfectPercent: 85.0
            )
            guard let pngData = YearInReviewCardExportRenderer.renderPNGData(
                report: unlockedReport,
                configuration: config
            ) else {
                XCTFail("Failed to render PNG for preset \(preset.displayName)")
                continue
            }
            guard let meta = pngPixelDimensionsAndDescription(from: pngData) else {
                XCTFail("Failed to decode PNG metadata for preset \(preset.displayName)")
                continue
            }
            XCTAssertEqual(meta.width, expectedW, "Width mismatch for \(preset.displayName)")
            XCTAssertEqual(meta.height, expectedH, "Height mismatch for \(preset.displayName)")
            XCTAssertNotNil(meta.description)
            XCTAssertTrue(meta.description?.contains("2026") == true)
            if preset == .wide {
                XCTAssertTrue(meta.description?.contains("Track titles hidden.") == true)
            }
        }
    }

    // MARK: - 4. Sonic Radio Mode Badge Text (<10k Fallback vs Analyzed Sonic Mode)

    func testSonicRadioModeBadgeTextAndPopoverLines() {
        // Under 10k library -> metadata fallback
        let under10k = SonicRadioModePresentation.resolve(
            totalLibraryCount: 4_200,
            analyzedVectorsCount: 4_200,
            preset: .sonicMix,
            seedHasVector: true
        )
        XCTAssertFalse(under10k.isSonicActive)
        XCTAssertEqual(under10k.badgeText, "METADATA RADIO · library under 10k tracks")
        XCTAssertTrue(under10k.showsAnalyzeAction)
        XCTAssertFalse(under10k.popoverLine1.contains("—"))
        XCTAssertFalse(under10k.popoverLine2.contains("–"))

        // 10k+ library with partial analysis (62%) -> metadata radio analysis %
        let partial = SonicRadioModePresentation.resolve(
            totalLibraryCount: 10_000,
            analyzedVectorsCount: 6_200,
            preset: .sonicMix,
            seedHasVector: true
        )
        XCTAssertFalse(partial.isSonicActive)
        XCTAssertEqual(partial.badgeText, "METADATA RADIO · analysis 62%")
        XCTAssertTrue(partial.showsAnalyzeAction)

        // 10k+ library fully analyzed -> SONIC on-device mode
        let sonic = SonicRadioModePresentation.resolve(
            totalLibraryCount: 15_000,
            analyzedVectorsCount: 12_345,
            preset: .sonicMix,
            seedHasVector: true
        )
        XCTAssertTrue(sonic.isSonicActive)
        XCTAssertEqual(sonic.badgeText, "SONIC · on-device · 12,345 analyzed")
        XCTAssertFalse(sonic.popoverLine1.contains("—"))

        // Metadata-driven presets work without a seed
        let neverPlayed = SonicRadioModePresentation.resolve(
            totalLibraryCount: 15_000,
            analyzedVectorsCount: 15_000,
            preset: .neverPlayed,
            seedHasVector: false
        )
        XCTAssertFalse(neverPlayed.isSonicActive)
        XCTAssertEqual(neverPlayed.badgeText, "METADATA RADIO · history mix")
    }

    // MARK: - 5. Digital Booklet Ordering (PDF pages first, then Front, Back, Booklet, Media, Other)

    @MainActor
    func testDigitalBookletLoaderOrdersPDFPagesThenArtworkKinds() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sonokeep-booklet-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Create a 2-page PDF
        let pdfDoc = PDFDocument()
        let img1 = NSImage(size: NSSize(width: 100, height: 100))
        img1.lockFocus()
        NSColor.gray.setFill()
        NSRect(x: 0, y: 0, width: 100, height: 100).fill()
        img1.unlockFocus()
        if let p1 = PDFPage(image: img1), let p2 = PDFPage(image: img1) {
            pdfDoc.insert(p1, at: 0)
            pdfDoc.insert(p2, at: 1)
        }
        let pdfURL = tempDir.appendingPathComponent("DigitalBooklet.pdf")
        XCTAssertTrue(pdfDoc.write(to: pdfURL))

        // Create images in unsorted order
        let tinyPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        try tinyPNG.write(to: tempDir.appendingPathComponent("promo_scan.png"))
        try tinyPNG.write(to: tempDir.appendingPathComponent("cd.png"))
        try tinyPNG.write(to: tempDir.appendingPathComponent("booklet_01.jpg"))
        try tinyPNG.write(to: tempDir.appendingPathComponent("back.jpg"))
        try tinyPNG.write(to: tempDir.appendingPathComponent("cover.jpg"))

        let items = DigitalBookletItemLoader.loadItems(in: tempDir)
        XCTAssertEqual(items.count, 7)

        // First 2 items must be PDF pages 0 and 1
        XCTAssertTrue(items[0].isPDFPage)
        XCTAssertEqual(items[0].label, "Page 1")
        XCTAssertTrue(items[1].isPDFPage)
        XCTAssertEqual(items[1].label, "Page 2")

        // Next 5 items must be strictly ordered: Front, Back, Booklet, Media, Other
        XCTAssertEqual(items[2].artworkKind, .frontCover)
        XCTAssertEqual(items[3].artworkKind, .backCover)
        XCTAssertEqual(items[4].artworkKind, .booklet)
        XCTAssertEqual(items[5].artworkKind, .media)
        XCTAssertEqual(items[6].artworkKind, .other)

        // The window reads the folder in the background and then opens the page asked for meanwhile.
        let session = DigitalBookletSession(albumDirectoryURL: tempDir, albumTitle: "Album", artistName: "Artist")
        XCTAssertTrue(session.isLoading)
        XCTAssertTrue(session.jumpToPDFPageIndex(1))
        await eventually { !session.isLoading }
        XCTAssertEqual(session.items, items)
        XCTAssertEqual(session.selectedIndex, 1)
    }
}
