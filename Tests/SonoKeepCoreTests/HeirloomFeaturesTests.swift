import Foundation
import XCTest
@testable import SonoKeepCore

final class HeirloomFeaturesTests: XCTestCase {

    // MARK: - Helpers

    private func makeTempDirectory(prefix: String) throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. Digital Mixtape Exporter Tests

    func testDigitalMixtapeExporterWritesIdenticalAudioCoverM3U8AndLinerNotes() throws {
        let root = try makeTempDirectory(prefix: "SonoKeepMixtapeTest")
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceDir = root.appendingPathComponent("Source", isDirectory: true)
        let exportParent = root.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)

        let audioBytes1 = Data((0..<4096).map { UInt8($0 % 251) })
        let audioBytes2 = Data((0..<2048).map { UInt8(($0 * 7) % 239) })
        let file1 = sourceDir.appendingPathComponent("original-one.flac")
        let file2 = sourceDir.appendingPathComponent("original-two.m4a")
        try audioBytes1.write(to: file1)
        try audioBytes2.write(to: file2)

        let track1 = Track(
            filePath: file1.path,
            fileSize: Int64(audioBytes1.count),
            format: .flac,
            sampleRate: 96000,
            bitDepth: 24,
            durationSeconds: 222,
            isLossless: true,
            title: "Midnight / Echoes?",
            artists: ["Miles: Davis"],
            album: "Kind of Blue",
            year: 1959
        )
        let track2 = Track(
            filePath: file2.path,
            fileSize: Int64(audioBytes2.count),
            format: .alac,
            sampleRate: 44100,
            bitDepth: 16,
            durationSeconds: 185,
            isLossless: true,
            title: "Blue in Green",
            artists: ["Bill Evans"],
            album: "Portrait in Jazz",
            year: 1960
        )

        let coverBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46])
        let fixedDate = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01 UTC
        let request = DigitalMixtapeRequest(
            title: "Late Night: Vinyl Cuts / Vol. 1",
            creator: "Yash",
            dedicationNote: "For long winter drives with no phone signal.",
            tracks: [track1, track2],
            artworkData: coverBytes,
            includeM3U8: true,
            includeLinerNotes: true,
            createdAt: fixedDate
        )

        let result = try DigitalMixtapeExporter.export(request, into: exportParent)

        XCTAssertEqual(result.copiedTrackCount, 2)
        XCTAssertTrue(result.skippedMissingFiles.isEmpty)
        XCTAssertEqual(result.copiedTracks.count, 2)

        // Verify filenames are numbered, sanitized, and keep original extensions
        XCTAssertEqual(result.copiedTracks[0].exportedFilename, "01 - Miles Davis - Midnight Echoes.flac")
        XCTAssertEqual(result.copiedTracks[1].exportedFilename, "02 - Bill Evans - Blue in Green.m4a")

        // Verify exported audio files are byte-identical to originals and originals remain untouched
        let exportedBytes1 = try Data(contentsOf: result.copiedTracks[0].destinationURL)
        let exportedBytes2 = try Data(contentsOf: result.copiedTracks[1].destinationURL)
        XCTAssertEqual(exportedBytes1, audioBytes1)
        XCTAssertEqual(exportedBytes2, audioBytes2)
        XCTAssertEqual(try Data(contentsOf: file1), audioBytes1)
        XCTAssertEqual(try Data(contentsOf: file2), audioBytes2)

        // Verify cover.jpg
        let coverURL = try XCTUnwrap(result.coverURL)
        XCTAssertEqual(coverURL.lastPathComponent, "cover.jpg")
        XCTAssertEqual(try Data(contentsOf: coverURL), coverBytes)

        // Verify playlist.m3u8 uses relative paths and #EXTINF entries
        let m3u8URL = try XCTUnwrap(result.m3u8URL)
        XCTAssertEqual(m3u8URL.lastPathComponent, "playlist.m3u8")
        let m3u8Text = try String(contentsOf: m3u8URL, encoding: .utf8)
        XCTAssertTrue(m3u8Text.hasPrefix("#EXTM3U\n"))
        XCTAssertTrue(m3u8Text.contains("#EXTINF:222,Miles: Davis - Midnight / Echoes?\n"))
        XCTAssertTrue(m3u8Text.contains("01 - Miles Davis - Midnight Echoes.flac\n"))
        XCTAssertTrue(m3u8Text.contains("#EXTINF:185,Bill Evans - Blue in Green\n"))
        XCTAssertTrue(m3u8Text.contains("02 - Bill Evans - Blue in Green.m4a\n"))
        XCTAssertFalse(m3u8Text.contains(sourceDir.path), "playlist.m3u8 must use relative paths inside the mixtape folder")

        // Verify LINER_NOTES.txt includes title, creator, dedication note, durations, and formats
        let linerURL = try XCTUnwrap(result.linerNotesURL)
        XCTAssertEqual(linerURL.lastPathComponent, "LINER_NOTES.txt")
        let linerText = try String(contentsOf: linerURL, encoding: .utf8)
        XCTAssertTrue(linerText.contains("Late Night: Vinyl Cuts / Vol. 1"))
        XCTAssertTrue(linerText.contains("Curated by: Yash"))
        XCTAssertTrue(linerText.contains("For long winter drives with no phone signal."))
        XCTAssertTrue(linerText.contains("01. Miles: Davis - Midnight / Echoes? [3:42] (FLAC 24/96)"))
        XCTAssertTrue(linerText.contains("02. Bill Evans - Blue in Green [3:05] (ALAC 16/44.1)"))
        XCTAssertTrue(linerText.contains("Kind of Blue (1959)"))

        let expectedMinBytes = Int64(audioBytes1.count + audioBytes2.count + coverBytes.count)
        XCTAssertGreaterThan(result.totalBytes, expectedMinBytes)
    }

    func testDigitalMixtapeExporterHandlesMissingFilesGracefullyAndAvoidsFolderCollisions() throws {
        let root = try makeTempDirectory(prefix: "SonoKeepMixtapeMissingTest")
        defer { try? FileManager.default.removeItem(at: root) }

        let existingFile = root.appendingPathComponent("present.flac")
        let payload = Data("FLAC_SAMPLE_BYTES".utf8)
        try payload.write(to: existingFile)

        let validTrack = Track(
            filePath: existingFile.path,
            fileSize: Int64(payload.count),
            format: .flac,
            durationSeconds: 180,
            isLossless: true,
            title: "Present Track",
            artists: ["The Artist"]
        )
        let missingTrack = Track(
            filePath: root.appendingPathComponent("does-not-exist.flac").path,
            isOffline: true,
            format: .flac,
            durationSeconds: 200,
            title: "Offline Track",
            artists: ["Ghost Band"]
        )

        let request = DigitalMixtapeRequest(
            title: "Road Trip",
            tracks: [missingTrack, validTrack],
            includeM3U8: true,
            includeLinerNotes: true
        )

        let exportParent = root.appendingPathComponent("Out", isDirectory: true)
        let first = try DigitalMixtapeExporter.export(request, into: exportParent)
        XCTAssertEqual(first.copiedTrackCount, 1)
        XCTAssertEqual(first.skippedMissingFiles.count, 1)
        XCTAssertEqual(first.skippedMissingFiles[0].trackID, missingTrack.id)
        XCTAssertEqual(first.copiedTracks[0].exportedFilename, "01 - The Artist - Present Track.flac")
        XCTAssertNil(first.coverURL)

        // Exporting again with same title creates a collision-free sibling folder
        let second = try DigitalMixtapeExporter.export(request, into: exportParent)
        XCTAssertNotEqual(first.exportedFolderURL, second.exportedFolderURL)
        XCTAssertEqual(second.exportedFolderURL.lastPathComponent, "Road Trip (2)")

        // Empty track list throws clean error
        XCTAssertThrowsError(
            try DigitalMixtapeExporter.export(DigitalMixtapeRequest(title: "Empty", tracks: []), into: exportParent)
        ) { error in
            XCTAssertEqual(error as? DigitalMixtapeExportError, .emptyTrackList)
        }
    }

    // MARK: - 2. Streaming Playlist Matcher Tests

    func testStreamingPlaylistMatcherParsesExportifyCSVAndMatchesTiersInOrder() {
        let csv = """
        Track URI,Track Name,Artist Name(s),Album Name,Duration (ms)
        spotify:track:1,"September","Earth, Wind & Fire","The Best of Earth, Wind & Fire, Vol. 1",215000
        spotify:track:2,"Hoppípolla","Sigur Rós","Takk...",268000
        spotify:track:3,"Come Together - Remastered 2009","The Beatles","Abbey Road",259000
        spotify:track:4,"Say ""Hello"" to Heaven","Temple of the Dog","Temple of the Dog",382000
        spotify:track:5,"Comfortably Numbb","Pink Floydd","The Wall",382000
        spotify:track:6,"Unowned Song One","Boards of Canada","Music Has the Right to Children",240000
        spotify:track:7,"Unowned Song Two","Boards of Canada","Music Has the Right to Children",210000
        spotify:track:8,"Unowned Song One","Boards of Canada","Music Has the Right to Children (Disc 1)",240000
        spotify:track:9,"Floating","Julee Cruise","Floating into the Night",300000
        """

        let entries = StreamingPlaylistMatcher.parse(contents: csv, fileExtension: "csv")
        XCTAssertEqual(entries.count, 9)
        XCTAssertEqual(entries[0].artist, "Earth, Wind & Fire")
        XCTAssertEqual(entries[0].album, "The Best of Earth, Wind & Fire, Vol. 1")
        XCTAssertEqual(entries[0].durationMs, 215000)
        XCTAssertEqual(entries[3].title, #"Say "Hello" to Heaven"#)

        let tSeptember = Track(
            filePath: "/music/ewf/september.flac",
            format: .flac,
            durationSeconds: 215,
            isLossless: true,
            title: "September",
            artists: ["Earth, Wind & Fire"],
            album: "The Best of Earth, Wind & Fire, Vol. 1"
        )
        let tHoppipolla = Track(
            filePath: "/music/sigur/hoppipolla.flac",
            format: .flac,
            durationSeconds: 268,
            isLossless: true,
            title: "Hoppipolla",
            artists: ["Sigur Ros"],
            album: "Takk"
        )
        let tComeTogether = Track(
            filePath: "/music/beatles/come-together.flac",
            format: .flac,
            durationSeconds: 259,
            isLossless: true,
            title: "Come Together",
            artists: ["Beatles"],
            album: "Abbey Road"
        )
        let tTemple = Track(
            filePath: "/music/totd/say-hello.flac",
            format: .flac,
            durationSeconds: 382,
            isLossless: true,
            title: #"Say "Hello" to Heaven"#,
            artists: ["Temple of the Dog"],
            album: "Temple of the Dog"
        )
        let tComfortablyNumb = Track(
            filePath: "/music/floyd/comfortably-numb.flac",
            format: .flac,
            durationSeconds: 382,
            isLossless: true,
            title: "Comfortably Numb",
            artists: ["Pink Floyd"],
            album: "The Wall"
        )

        let report = StreamingPlaylistMatcher.match(
            entries: entries,
            against: [tComfortablyNumb, tTemple, tComeTogether, tHoppipolla, tSeptember],
            sourceName: "Spotify Favorites"
        )

        XCTAssertEqual(report.totalEntries, 9)
        XCTAssertEqual(report.matchedCount, 5)
        XCTAssertEqual(report.unmatchedCount, 4)

        // Matched tracks preserve original playlist order
        XCTAssertEqual(
            report.matchedTracks.map(\.id),
            [tSeptember.id, tHoppipolla.id, tComeTogether.id, tTemple.id, tComfortablyNumb.id]
        )

        XCTAssertEqual(report.items[0].confidence, .exact)
        XCTAssertEqual(report.items[1].confidence, .exact) // diacritic-folded exact match
        XCTAssertEqual(report.items[2].confidence, .strong) // remaster suffix + leading "The"
        XCTAssertEqual(report.items[3].confidence, .exact) // escaped CSV quotes
        XCTAssertEqual(report.items[4].confidence, .fuzzy) // edit distance fallback on title + artist
        XCTAssertEqual(report.items[5].confidence, .unmatched)

        // Missing albums deduplicate disc suffix & duplicate track rows
        XCTAssertEqual(report.missingAlbums.count, 2)
        let bocAlbum = report.missingAlbums.first { $0.artist == "Boards of Canada" }
        XCTAssertEqual(bocAlbum?.album, "Music Has the Right to Children")
        XCTAssertEqual(bocAlbum?.missingTracks.map(\.title), ["Unowned Song One", "Unowned Song Two"])

        // Markdown shopping checklist grouped by Artist -> Album -> missing tracks, zero tracking links
        let markdown = report.missingAlbumsChecklistMarkdown()
        XCTAssertTrue(markdown.contains("# Missing Albums Checklist: Spotify Favorites"))
        XCTAssertTrue(markdown.contains("## Boards of Canada"))
        XCTAssertTrue(markdown.contains("- [ ] **Music Has the Right to Children**"))
        XCTAssertTrue(markdown.contains("  - [ ] Unowned Song One"))
        XCTAssertTrue(markdown.contains("  - [ ] Unowned Song Two"))
        XCTAssertTrue(markdown.contains("## Julee Cruise"))
        XCTAssertTrue(markdown.contains("- [ ] **Floating into the Night**"))
        XCTAssertFalse(markdown.contains("http://"))
        XCTAssertFalse(markdown.contains("https://"))
    }

    func testStreamingPlaylistMatcherParsesM3U8AndPlainTextAndMatchesAlbumTitle() {
        let m3u8 = """
        #EXTM3U
        #EXTINF:325,Miles Davis - So What
        /Users/me/Music/01 So What.flac
        #EXTALB:Blue Train
        #EXTINF:643,John Coltrane - Blue Train
        /Users/me/Music/01 Blue Train.flac
        """
        let m3uEntries = StreamingPlaylistMatcher.parse(contents: m3u8, fileExtension: "m3u8")
        XCTAssertEqual(m3uEntries.count, 2)
        XCTAssertEqual(m3uEntries[0].artist, "Miles Davis")
        XCTAssertEqual(m3uEntries[0].title, "So What")
        XCTAssertEqual(m3uEntries[0].durationMs, 325_000)
        XCTAssertEqual(m3uEntries[1].album, "Blue Train")

        let plainText = """
        # Weekend list
        1. Radiohead - Reckoner
        2. Portishead - Glory Box
        """
        let plainEntries = StreamingPlaylistMatcher.parse(contents: plainText, fileExtension: "txt")
        XCTAssertEqual(plainEntries.count, 2)
        XCTAssertEqual(plainEntries[0].artist, "Radiohead")
        XCTAssertEqual(plainEntries[0].title, "Reckoner")
        XCTAssertEqual(plainEntries[1].artist, "Portishead")
        XCTAssertEqual(plainEntries[1].title, "Glory Box")

        // Album + title match even when track artist differs (e.g. compilation credit)
        let localColtrane = Track(
            filePath: "/music/coltrane/blue-train.flac",
            format: .flac,
            durationSeconds: 643,
            isLossless: true,
            title: "Blue Train",
            artists: ["John Coltrane Sextet"],
            album: "Blue Train"
        )
        let report = StreamingPlaylistMatcher.match(entries: m3uEntries, against: [localColtrane])
        XCTAssertEqual(report.matchedCount, 1)
        XCTAssertEqual(report.items[1].matchedTrack?.id, localColtrane.id)
        XCTAssertEqual(report.items[1].confidence, .strong)
    }

    // MARK: - 3. Local Album Notes Store Tests

    func testNoteWriteFailureDoesNotChangeDraftBaselineOrEraseUnreadableJournal() async throws {
        let directory = try makeTempDirectory(prefix: "NotesFailure")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("notes.json")
        let store = LocalAlbumNotesStore(storageURL: url)
        // The store keeps whole seconds, so what it holds is what counts.
        let stored = try await store.save(AlbumNoteRecord(albumKey: "a", albumTitle: "A", albumArtist: "Artist", note: "Original"))
        let note = try XCTUnwrap(stored)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        for operation in 0...2 {
            do {
                switch operation {
                case 0: try await store.delete(forKey: "a")
                case 1: try await store.save(albumKey: "a", albumTitle: "A", albumArtist: "Artist", note: "Replacement")
                default: try await store.save(albumKey: "a", albumTitle: "A", albumArtist: "Artist", note: " ")
                }
                XCTFail("Writing to a directory must fail")
            } catch {}
            let saved = await store.note(forKey: "a")
            XCTAssertEqual(saved, note)
        }

        try FileManager.default.removeItem(at: url)
        let unreadable = Data("Incomplete journal".utf8)
        try unreadable.write(to: url)
        let reopened = LocalAlbumNotesStore(storageURL: url)
        do {
            try await reopened.save(note)
            XCTFail("An unreadable journal must not be overwritten")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: url), unreadable)
    }

    func testLocalAlbumNotesStoreSaveReloadUpdateClearAndMarkdownExport() async throws {
        let root = try makeTempDirectory(prefix: "SonoKeepAlbumNotesTest")
        defer { try? FileManager.default.removeItem(at: root) }

        let jsonURL = root.appendingPathComponent("album-notes.json")
        let store = LocalAlbumNotesStore(storageURL: jsonURL)

        let trackDisc1 = Track(
            filePath: "/music/talk-talk/spirit-of-eden-01.flac",
            title: "The Rainbow",
            artists: ["Talk Talk"],
            album: "Spirit of Eden (Disc 1)",
            albumArtists: ["Talk Talk"]
        )
        let grouped = AlbumGrouper.group(tracks: [trackDisc1])
        XCTAssertEqual(grouped.count, 1)

        // Canonical key must match between Track and GroupedAlbum across macOS and iOS
        let keyFromTrack = LocalAlbumNotesStore.albumKey(for: trackDisc1)
        let keyFromAlbum = LocalAlbumNotesStore.albumKey(for: grouped[0])
        XCTAssertEqual(keyFromTrack, keyFromAlbum)

        let t1 = Date(timeIntervalSince1970: 1_760_000_000)
        let saved = try await store.save(
            albumKey: keyFromTrack,
            albumTitle: "Spirit of Eden (Disc 1)",
            albumArtist: "Talk Talk",
            note: "Listened straight through on a rainy Sunday afternoon.",
            acquiredNote: "Found original 1988 CD pressing in Kyoto, Oct 2025",
            updatedAt: t1
        )
        XCTAssertNotNil(saved)
        XCTAssertTrue(FileManager.default.fileExists(atPath: jsonURL.path))

        // Verify JSON file is human-readable UTF-8 containing the note text
        let rawJSON = try String(contentsOf: jsonURL, encoding: .utf8)
        XCTAssertTrue(rawJSON.contains("Spirit of Eden"))
        XCTAssertTrue(rawJSON.contains("Kyoto"))

        // Reload from disk using a completely fresh store instance
        let freshStore = LocalAlbumNotesStore(storageURL: jsonURL)
        let reloaded = await freshStore.note(for: grouped[0])
        XCTAssertEqual(reloaded?.albumKey, keyFromTrack)
        XCTAssertEqual(reloaded?.albumTitle, "Spirit of Eden")
        XCTAssertEqual(reloaded?.albumArtist, "Talk Talk")
        XCTAssertEqual(reloaded?.note, "Listened straight through on a rainy Sunday afternoon.")
        XCTAssertEqual(reloaded?.acquiredNote, "Found original 1988 CD pressing in Kyoto, Oct 2025")

        // Update existing note and add a second album
        let t2 = Date(timeIntervalSince1970: 1_765_000_000)
        try await freshStore.save(
            albumKey: keyFromTrack,
            albumTitle: "Spirit of Eden",
            albumArtist: "Talk Talk",
            note: "Still the best late-night headphone record I own.",
            acquiredNote: "Original 1988 CD pressing, Kyoto",
            updatedAt: t2
        )
        let secondKey = LocalAlbumNotesStore.albumKey(albumArtist: "Nujabes", albumTitle: "Modal Soul")
        try await freshStore.save(
            albumKey: secondKey,
            albumTitle: "Modal Soul",
            albumArtist: "Nujabes",
            note: "Gift from a college friend.",
            acquiredNote: "Bandcamp / Vinyl shop",
            updatedAt: t2
        )

        // Export Markdown archive and verify disk write
        let mdURL = try await freshStore.writeMarkdownArchive()
        XCTAssertEqual(mdURL.lastPathComponent, "album-notes.md")
        let mdText = try String(contentsOf: mdURL, encoding: .utf8)
        XCTAssertTrue(mdText.contains("# SonoKeep Album Notes"))
        XCTAssertTrue(mdText.contains("## Nujabes"))
        XCTAssertTrue(mdText.contains("### Modal Soul"))
        XCTAssertTrue(mdText.contains("## Talk Talk"))
        XCTAssertTrue(mdText.contains("### Spirit of Eden"))
        XCTAssertTrue(mdText.contains("Still the best late-night headphone record I own."))

        // Clearing via saving empty note + acquiredNote deletes the entry and persists
        let cleared = try await freshStore.save(
            albumKey: keyFromTrack,
            albumTitle: "Spirit of Eden",
            albumArtist: "Talk Talk",
            note: "   ",
            acquiredNote: "\n",
            updatedAt: Date()
        )
        XCTAssertNil(cleared)

        let thirdStore = LocalAlbumNotesStore(storageURL: jsonURL)
        let afterClear = await thirdStore.note(forKey: keyFromTrack)
        XCTAssertNil(afterClear)
        let remaining = await thirdStore.allNotes()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining[0].albumKey, secondKey)

        // Explicit delete clears final entry
        try await thirdStore.delete(forKey: secondKey)
        try await thirdStore.reloadFromDisk()
        let emptyList = await thirdStore.allNotes()
        XCTAssertTrue(emptyList.isEmpty)
    }
}
