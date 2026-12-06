import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class TagWorkbenchTests: XCTestCase {

    func testBatchEditAndMultiValueAndCustomFields() {
        let t1 = Track(filePath: "/music/01.flac", title: "Track 1", artists: ["Miles Davis"], genres: ["Jazz"])
        let t2 = Track(filePath: "/music/02.flac", title: "Track 2", artists: ["Miles Davis"], genres: ["Jazz", "Blues"])

        let changes = BatchTagChange(
            album: "Kind of Blue",
            genres: .add(["Modal Jazz"]),
            year: 1959,
            customFields: ["LABEL_EDITION": .replace(["Legacy 24-bit"])]
        )

        let (updated, preview) = TagWorkbench.batchEdit(tracks: [t1, t2], changes: changes)
        XCTAssertEqual(updated[0].album, "Kind of Blue")
        XCTAssertEqual(updated[0].genres, ["Jazz", "Modal Jazz"])
        XCTAssertEqual(updated[1].genres, ["Jazz", "Blues", "Modal Jazz"])
        XCTAssertEqual(updated[0].year, 1959)
        XCTAssertEqual(updated[0].customFields["LABEL_EDITION"], ["Legacy 24-bit"])
        XCTAssertEqual(preview.affectedTrackCount, 2)
        XCTAssertTrue(preview.entries.contains { $0.field == .custom && $0.customKey == "LABEL_EDITION" })

        // Test multi-value remove
        let (removed, _) = TagWorkbench.batchEdit(
            tracks: updated,
            changes: BatchTagChange(genres: .remove(["blues"]))
        )
        XCTAssertEqual(removed[1].genres, ["Jazz", "Modal Jazz"])
    }

    func testRegexFindReplaceWithCaptureGroups() throws {
        let t = Track(filePath: "/music/01.flac", title: "01 - So What (1959 Remaster)")
        let (updated, preview) = try TagWorkbench.regexFindReplace(
            tracks: [t],
            fields: [.title],
            pattern: #"^\d+\s*-\s*(.+?)\s*\((\d{4})\s+Remaster\)$"#,
            replacement: "$1 [$2]",
            caseSensitive: false
        )
        XCTAssertEqual(updated[0].title, "So What [1959]")
        XCTAssertEqual(preview.entries.count, 1)
        XCTAssertEqual(preview.entries[0].oldValue, "01 - So What (1959 Remaster)")
        XCTAssertEqual(preview.entries[0].newValue, "So What [1959]")
    }

    func testSmartMusicTitleCaseAndOtherCaseStyles() {
        let tracks = [
            Track(filePath: "/a.flac", title: "symphony no. ix in d minor (live at the uk ep)"),
            Track(filePath: "/b.flac", title: "dj shadow - don't fear the reaper [lp version]"),
            Track(filePath: "/c.flac", title: "a song of fire and ice: part iv")
        ]

        let (titled, preview) = TagWorkbench.normalizeCase(tracks: tracks, fields: [.title], style: .titleCase)
        XCTAssertEqual(titled[0].title, "Symphony No. IX in D Minor (Live at the UK EP)")
        XCTAssertEqual(titled[1].title, "DJ Shadow - Don't Fear the Reaper [LP Version]")
        XCTAssertEqual(titled[2].title, "A Song of Fire and Ice: Part IV")
        XCTAssertEqual(preview.affectedTrackCount, 3)

        let (sentenced, _) = TagWorkbench.normalizeCase(tracks: [tracks[0]], fields: [.title], style: .sentenceCase)
        XCTAssertEqual(sentenced[0].title, "Symphony no. Ix in d minor (live at the uk ep)")

        let (uppered, _) = TagWorkbench.normalizeCase(tracks: [tracks[0]], fields: [.title], style: .upperCase)
        XCTAssertEqual(uppered[0].title, tracks[0].title.localizedUppercase)

        let (lowered, _) = TagWorkbench.normalizeCase(tracks: titled, fields: [.title], style: .lowerCase)
        XCTAssertEqual(lowered[0].title, titled[0].title.localizedLowercase)
    }

    func testTrimAndUnicodeNFCNormalization() {
        // Decomposed e + combining acute accent (NFD) + zero-width space + multiple spaces + NBSP
        let decomposed = "  Caf\u{0065}\u{0301}\u{200B}   de\u{00A0}la  Lune \u{FEFF} "
        let t = Track(filePath: "/a.flac", title: decomposed)
        let (cleaned, preview) = TagWorkbench.trimAndNormalizeUnicode(tracks: [t], fields: [.title])
        XCTAssertEqual(cleaned[0].title, "Café de la Lune")
        XCTAssertEqual(cleaned[0].title, "Café de la Lune".precomposedStringWithCanonicalMapping)
        XCTAssertEqual(preview.entries.count, 1)
    }

    func testAutoNumberResetPerDisc() {
        let tracks = [
            Track(filePath: "/d1-1.flac", title: "A", discNumber: 1),
            Track(filePath: "/d1-2.flac", title: "B", discNumber: 1),
            Track(filePath: "/d2-1.flac", title: "C", discNumber: 2),
            Track(filePath: "/d2-2.flac", title: "D", discNumber: 2),
            Track(filePath: "/d2-3.flac", title: "E", discNumber: 2)
        ]

        let (numbered, preview) = TagWorkbench.autoNumber(
            tracks: tracks,
            startTrack: 1,
            resetPerDisc: true,
            setTrackTotals: true,
            setDiscNumbers: true
        )
        XCTAssertEqual(numbered.map(\.trackNumber), [1, 2, 1, 2, 3])
        XCTAssertEqual(numbered.map(\.trackTotal), [2, 2, 3, 3, 3])
        XCTAssertEqual(numbered.map(\.discTotal), [2, 2, 2, 2, 2])
        XCTAssertEqual(preview.affectedTrackCount, 5)
    }

    func testSplitArtistTitleAndSwap() throws {
        let tracks = [
            Track(filePath: "/1.mp3", title: "Pink Floyd - Time"),
            Track(filePath: "/2.mp3", title: "Miles Davis – Blue in Green"),
            Track(filePath: "/3.mp3", title: "Title First — Artist Second")
        ]

        let (splitNormal, _) = try TagWorkbench.splitArtistTitle(tracks: [tracks[0], tracks[1]], swap: false)
        XCTAssertEqual(splitNormal[0].artists, ["Pink Floyd"])
        XCTAssertEqual(splitNormal[0].title, "Time")
        XCTAssertEqual(splitNormal[1].artists, ["Miles Davis"])
        XCTAssertEqual(splitNormal[1].title, "Blue in Green")

        let (splitSwapped, _) = try TagWorkbench.splitArtistTitle(tracks: [tracks[2]], swap: true)
        XCTAssertEqual(splitSwapped[0].artists, ["Artist Second"])
        XCTAssertEqual(splitSwapped[0].title, "Title First")
    }

    func testCopyOrFormatFieldTemplateEngine() {
        let t = Track(
            filePath: "/music/03.flac",
            title: "Allegro",
            artists: ["Berlin Philharmonic"],
            album: "Beethoven 9",
            trackNumber: 3,
            discNumber: 1,
            year: 1963,
            composers: ["Ludwig van Beethoven"],
            work: "Symphony No. 9",
            customFields: ["LABEL": ["DG"]]
        )

        let (formatted, preview) = TagWorkbench.copyOrFormatField(
            tracks: [t],
            template: "%disc%-%track:02d% %work% - %title% [%year% %custom:LABEL%]",
            targetField: .grouping
        )
        XCTAssertEqual(formatted[0].grouping, "1-03 Symphony No. 9 - Allegro [1963 DG]")
        XCTAssertEqual(preview.entries.count, 1)
    }

    func testGenerateSortTagsAndPersonInversion() {
        let t1 = Track(
            filePath: "/1.flac",
            title: "The Long and Winding Road",
            artists: ["The Beatles"],
            album: "Let It Be",
            albumArtists: ["The Beatles"]
        )
        let t2 = Track(
            filePath: "/2.flac",
            title: "Symphony No. 5",
            artists: ["Miles Davis"],
            album: "A Love Supreme",
            composers: ["Ludwig van Beethoven"]
        )

        let (sorted, preview) = TagWorkbench.generateSortTags(tracks: [t1, t2], invertPersonNames: true)
        XCTAssertEqual(sorted[0].sortTitle, "Long and Winding Road, The")
        XCTAssertEqual(sorted[0].sortArtist, "Beatles, The")
        XCTAssertEqual(sorted[0].sortAlbumArtist, "Beatles, The")
        XCTAssertEqual(sorted[1].sortAlbum, "Love Supreme, A")
        XCTAssertEqual(sorted[1].sortArtist, "Davis, Miles")
        XCTAssertEqual(sorted[1].sortComposer, "Beethoven, Ludwig van")
        XCTAssertEqual(preview.affectedTrackCount, 2)
    }

    func testTagFromFilenamePattern() throws {
        let t = Track(filePath: "/Users/me/Music/Miles Davis/1959 - Kind of Blue/1-01 So What.flac")
        let (tagged, preview) = try TagWorkbench.tagFromFilename(
            tracks: [t],
            pattern: "%albumartist%/%year% - %album%/%disc%-%track% %title%"
        )
        XCTAssertEqual(tagged[0].albumArtists, ["Miles Davis"])
        XCTAssertEqual(tagged[0].year, 1959)
        XCTAssertEqual(tagged[0].album, "Kind of Blue")
        XCTAssertEqual(tagged[0].discNumber, 1)
        XCTAssertEqual(tagged[0].trackNumber, 1)
        XCTAssertEqual(tagged[0].title, "So What")
        XCTAssertTrue(preview.warnings.isEmpty)
        XCTAssertEqual(preview.affectedTrackCount, 1)
    }

    func testGenreCleanupEngineAnalyzeSuggestMergeAndSplit() {
        let tracks = [
            Track(filePath: "/1.flac", genres: ["hip hop"]),
            Track(filePath: "/2.flac", genres: ["Hip-Hop"]),
            Track(filePath: "/3.flac", genres: ["R & B"]),
            Track(filePath: "/4.flac", genres: ["Electronica"]),
            Track(filePath: "/5.flac", genres: ["Rock/Pop"]),
            Track(filePath: "/6.flac", genres: ["R&B"])
        ]

        let stats = GenreCleanupEngine.analyzeGenres(tracks: tracks)
        XCTAssertEqual(stats.count, 6)

        let suggestions = GenreCleanupEngine.suggestCleanups(tracks: tracks)
        XCTAssertTrue(suggestions.contains { $0.sourceGenre == "hip hop" && $0.suggestedTargets == ["Hip-Hop"] })
        XCTAssertTrue(suggestions.contains { $0.sourceGenre == "R & B" && $0.suggestedTargets == ["R&B"] })
        XCTAssertTrue(suggestions.contains { $0.sourceGenre == "Electronica" && $0.suggestedTargets == ["Electronic"] })
        XCTAssertTrue(suggestions.contains { $0.sourceGenre == "Rock/Pop" && $0.suggestedTargets == ["Rock", "Pop"] })

        let (merged, mergePreview) = GenreCleanupEngine.previewMerge(
            tracks: tracks,
            mapping: ["hip hop": "Hip-Hop", "R & B": "R&B", "Electronica": "Electronic"]
        )
        XCTAssertEqual(merged[0].genres, ["Hip-Hop"])
        XCTAssertEqual(merged[2].genres, ["R&B"])
        XCTAssertEqual(merged[3].genres, ["Electronic"])
        XCTAssertEqual(mergePreview.affectedTrackCount, 3)

        let (split, splitPreview) = GenreCleanupEngine.previewSplitDelimiters(tracks: merged, delimiters: ["/"])
        XCTAssertEqual(split[4].genres, ["Rock", "Pop"])
        XCTAssertEqual(split[5].genres, ["R&B"], "Atomic compound genre R&B must not be mangled")
        XCTAssertEqual(splitPreview.affectedTrackCount, 1)
    }

    func testFileOrganizerPreviewExecuteCollisionAndUndo() throws {
        let dir = try TestAudioFixtures.makeTempDirectory(prefix: "OrganizerTests")
        defer { try? FileManager.default.removeItem(at: dir) }

        let src1 = dir.appendingPathComponent("raw1.wav")
        let src2 = dir.appendingPathComponent("raw2.wav")
        try Data("audio1".utf8).write(to: src1)
        try Data("audio2".utf8).write(to: src2)

        // Intentionally include FAT32-unsafe characters ("AC/DC", "Title: Live?") AND a duplicate collision!
        let t1 = Track(filePath: src1.path, title: "Back in Black: Live?", album: "Back in Black", albumArtists: ["AC/DC"], trackNumber: 1, discNumber: 1, year: 1980)
        let t2 = Track(filePath: src2.path, title: "Back in Black: Live?", album: "Back in Black", albumArtists: ["AC/DC"], trackNumber: 1, discNumber: 1, year: 1980)

        let libRoot = dir.appendingPathComponent("Organized", isDirectory: true)
        let plan = FileOrganizer.previewOrganizePlan(
            tracks: [t1, t2],
            rootDirectory: libRoot,
            pattern: "%albumartist%/%year% - %album%/%disc%-%track:02d% %title%",
            fat32Safe: true
        )
        XCTAssertEqual(plan.count, 2)
        XCTAssertTrue(plan[0].destinationPath.hasSuffix("AC_DC/1980 - Back in Black/1-01 Back in Black_ Live_.wav"))
        XCTAssertTrue(plan[1].collisionResolved)
        XCTAssertTrue(plan[1].destinationPath.hasSuffix("1-01 Back in Black_ Live_ (2).wav"))

        let moves = plan.map(\.moveRecord)
        let executed = try FileOrganizer.executeMoves(moves)
        XCTAssertEqual(executed.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: plan[0].destinationPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: plan[1].destinationPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: src1.path))

        // Undo moves cleanly
        _ = try FileOrganizer.undoMoves(executed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: src1.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: src2.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: plan[0].destinationPath))
    }
}
