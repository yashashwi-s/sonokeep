import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import SQLite3
import UniformTypeIdentifiers
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

@MainActor
final class ReadOnlyEditPreservationTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepROEditPreservation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Helpers

    private func makeSolidPNG(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw XCTSkip("Failed to create CGContext")
        }
        ctx.setFillColor(red: CGFloat(r) / 255.0, green: CGFloat(g) / 255.0, blue: CGFloat(b) / 255.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage() else {
            throw XCTSkip("Failed to render CGImage")
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            throw XCTSkip("Failed to create CGImageDestination")
        }
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private func writeTaggedWAV(
        to url: URL,
        title: String,
        artist: String = "Miles Davis",
        album: String = "Kind of Blue",
        albumArtist: String? = nil,
        genre: String = "Jazz",
        year: Int? = 1959,
        comment: String? = nil,
        trackNumber: Int? = 1,
        artworks: [EmbeddedArtwork] = []
    ) throws {
        let sampleRate = 44_100
        let channels = 2
        let bitDepth = 16
        let frameCount = 4_410
        let blockAlign = channels * (bitDepth / 8)
        let dataSize = frameCount * blockAlign

        var wav = Data(capacity: 44 + dataSize)
        func appendU32(_ v: UInt32) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 4)) }
        func appendU16(_ v: UInt16) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 2)) }

        wav.append(contentsOf: "RIFF".utf8)
        appendU32(UInt32(36 + dataSize))
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        appendU32(16)
        appendU16(1)
        appendU16(UInt16(channels))
        appendU32(UInt32(sampleRate))
        appendU32(UInt32(sampleRate * blockAlign))
        appendU16(UInt16(blockAlign))
        appendU16(UInt16(bitDepth))
        wav.append(contentsOf: "data".utf8)
        appendU32(UInt32(dataSize))
        wav.append(Data(count: dataSize))

        let resolvedAlbumArtist = albumArtist ?? artist
        let track = Track(
            filePath: url.path,
            format: .wav,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            channels: channels,
            durationSeconds: 0.1,
            isLossless: true,
            title: title,
            artists: artist.isEmpty ? [] : [artist],
            album: album,
            albumArtists: resolvedAlbumArtist.isEmpty ? [] : [resolvedAlbumArtist],
            genres: genre.isEmpty ? [] : [genre],
            trackNumber: trackNumber,
            discNumber: 1,
            year: year,
            comment: comment
        )
        let tagged = try MetadataIO.serializeUpdatedFile(
            originalData: wav,
            fileExtension: "wav",
            track: track,
            artworks: artworks
        )
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try tagged.write(to: url, options: .atomic)
    }

    private func bumpModificationDate(at url: URL, bySeconds delta: TimeInterval) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let current = (attrs[.modificationDate] as? Date) ?? Date()
        try FileManager.default.setAttributes([.modificationDate: current.addingTimeInterval(delta)], ofItemAtPath: url.path)
    }

    private func sha256Hex(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func fetchTrackOrFail(_ db: LibraryDatabase, id: UUID, file: StaticString = #filePath, line: UInt = #line) async throws -> Track {
        let track = try await db.fetchTrack(id: id)
        return try XCTUnwrap(track, file: file, line: line)
    }

    private func makeAppState(folderName: String) async throws -> AppState {
        let appDataDir = tempDir.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: appDataDir, withIntermediateDirectories: true)
        let state = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()
        XCTAssertEqual(state.preferences.tagWritePolicy, .neverModifyFiles, "Default mode must be Read-Only")
        return state
    }

    // MARK: - 1. TrackMetadataField, diffEditableFields & Legacy JSON Codable Backwards Compat

    func testTrackMetadataFieldDiffAndCodableBackwardCompat() throws {
        // Decode a pre-v5 Track JSON missing `userEditedFields` and `hasLegacyMetadataGuard`
        let base = Track(
            filePath: "/Music/legacy.flac",
            format: .flac,
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            genres: ["Jazz"],
            year: 1959
        )
        let encoded = try JSONEncoder().encode(base)
        var jsonObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        jsonObj.removeValue(forKey: "userEditedFields")
        jsonObj.removeValue(forKey: "hasLegacyMetadataGuard")
        let legacyData = try JSONSerialization.data(withJSONObject: jsonObj)

        let decoded = try JSONDecoder().decode(Track.self, from: legacyData)
        XCTAssertEqual(decoded.id, base.id)
        XCTAssertEqual(decoded.title, "So What")
        XCTAssertTrue(decoded.userEditedFields.isEmpty)
        XCTAssertFalse(decoded.hasLegacyMetadataGuard)

        // Verify diffEditableFields detects every required editable field cleanly
        var edited = base
        edited.title = "So What (Remastered)"
        edited.artists = ["Miles Davis Sextet"]
        edited.albumArtists = ["Miles Davis"]
        edited.album = "Kind of Blue (Legacy Edition)"
        edited.composers = ["Miles Davis"]
        edited.conductors = ["Gil Evans"]
        edited.orchestra = "Columbia Studio Orchestra"
        edited.work = "Modal Suite"
        edited.movement = "I. Allegro"
        edited.movementNumber = 1
        edited.movementTotal = 3
        edited.genres = ["Modal Jazz", "Hard Bop"]
        edited.year = 1997
        edited.trackNumber = 2
        edited.trackTotal = 5
        edited.discNumber = 1
        edited.discTotal = 2
        edited.comment = "Collector transfer"
        edited.bpm = 136
        edited.grouping = "Classic Jazz"
        edited.lyricsPlain = "Instrumental"
        edited.artworkHash = "abc123"
        edited.hasFrontCover = true
        edited.customFields = ["EDITION": ["Mono"]]

        let diff = Track.diffEditableFields(from: base, to: edited)
        let expected: Set<String> = [
            TrackMetadataField.title.rawValue,
            TrackMetadataField.artist.rawValue,
            TrackMetadataField.artists.rawValue,
            TrackMetadataField.album.rawValue,
            TrackMetadataField.composer.rawValue,
            TrackMetadataField.conductor.rawValue,
            TrackMetadataField.orchestra.rawValue,
            TrackMetadataField.work.rawValue,
            TrackMetadataField.movement.rawValue,
            TrackMetadataField.movementNumber.rawValue,
            TrackMetadataField.movementTotal.rawValue,
            TrackMetadataField.genre.rawValue,
            TrackMetadataField.genres.rawValue,
            TrackMetadataField.year.rawValue,
            TrackMetadataField.trackNumber.rawValue,
            TrackMetadataField.trackTotal.rawValue,
            TrackMetadataField.discNumber.rawValue,
            TrackMetadataField.discTotal.rawValue,
            TrackMetadataField.comment.rawValue,
            TrackMetadataField.bpm.rawValue,
            TrackMetadataField.grouping.rawValue,
            TrackMetadataField.lyrics.rawValue,
            TrackMetadataField.artwork.rawValue,
            TrackMetadataField.customTags.rawValue
        ]
        XCTAssertTrue(expected.isSubset(of: diff))
        XCTAssertFalse(diff.contains(TrackMetadataField.albumArtist.rawValue), "Unchanged albumArtist must not appear in diff")

        // Verify blob-omitted projection does NOT falsely flag lyrics as edited
        var withLyrics = base
        withLyrics.lyricsPlain = "Real lyrics text"
        var omittedProjection = base
        omittedProjection.title = "New Title Only"
        omittedProjection.lyricsPlain = nil
        omittedProjection.lyricsSyncedLRC = nil
        omittedProjection.hasLyricsFlag = true

        let omittedDiff = Track.diffEditableFields(from: withLyrics, to: omittedProjection)
        XCTAssertEqual(omittedDiff, [TrackMetadataField.title.rawValue])
    }

    // MARK: - 2. Read-Only Tag Edits Survive Rescan While Unedited Fields Update From Disk

    func testReadOnlyTagEditSurvivesRescanWhileUneditedFieldsUpdateFromDisk() async throws {
        let state = try await makeAppState(folderName: "AppData_ROTagRescan")
        defer { Task { await state.database.close() } }

        let musicDir = tempDir.appendingPathComponent("Music_ROTagRescan", isDirectory: true)
        let wavURL = musicDir.appendingPathComponent("01_SoWhat.wav")
        try writeTaggedWAV(
            to: wavURL,
            title: "Disk Title",
            artist: "Miles Davis",
            album: "Disk Album",
            genre: "Jazz",
            year: 1959,
            comment: "Disk Comment"
        )
        let originalDiskHash = try sha256Hex(of: wavURL)

        let source = LibrarySource(name: "Test Music", rootPath: musicDir.path, managementMode: .nonDestructive)
        try await state.database.upsertSource(source)
        await state.scanSource(source)

        let scanned = try XCTUnwrap(state.allTracks.first(where: { $0.filePath == wavURL.path }))
        XCTAssertEqual(scanned.title, "Disk Title")
        XCTAssertTrue(scanned.userEditedFields.isEmpty)
        XCTAssertFalse(scanned.hasLegacyMetadataGuard)

        // Edit ONLY title & genres in Read-Only mode
        var edited = scanned
        edited.title = "My Curated Title"
        edited.genres = ["Modal Jazz", "Cool Jazz"]
        let ok = await state.commitTagEdits(updatedTracks: [edited], operationName: "Edit Title & Genres")
        XCTAssertTrue(ok)

        // Disk file MUST remain byte-identical in Read-Only mode
        XCTAssertEqual(try sha256Hex(of: wavURL), originalDiskHash)

        let afterEdit = try await fetchTrackOrFail(state.database, id: scanned.id)
        XCTAssertEqual(afterEdit.title, "My Curated Title")
        XCTAssertEqual(afterEdit.genres, ["Modal Jazz", "Cool Jazz"])
        XCTAssertTrue(afterEdit.userEditedFields.contains(TrackMetadataField.title.rawValue))
        XCTAssertTrue(afterEdit.userEditedFields.contains(TrackMetadataField.genre.rawValue))
        XCTAssertTrue(afterEdit.userEditedFields.contains(TrackMetadataField.genres.rawValue))
        XCTAssertFalse(afterEdit.userEditedFields.contains(TrackMetadataField.album.rawValue))
        XCTAssertFalse(afterEdit.userEditedFields.contains(TrackMetadataField.comment.rawValue))

        // Externally modify the file on disk (different album, year, comment, AND a new disk title) + bump mtime
        try writeTaggedWAV(
            to: wavURL,
            title: "External Disk Title",
            artist: "Miles Davis",
            album: "Updated Disk Album",
            genre: "Blues",
            year: 1960,
            comment: "Updated Disk Comment"
        )
        try bumpModificationDate(at: wavURL, bySeconds: 15)

        // Full rescan re-reads the modified file
        await state.scanSource(source)

        let afterRescan = try await fetchTrackOrFail(state.database, id: scanned.id)
        XCTAssertEqual(afterRescan.title, "My Curated Title", "Read-only edited title MUST survive rescan")
        XCTAssertEqual(afterRescan.genres, ["Modal Jazz", "Cool Jazz"], "Read-only edited genres MUST survive rescan")
        XCTAssertEqual(afterRescan.album, "Updated Disk Album", "Unedited album MUST update from modified file")
        XCTAssertEqual(afterRescan.year, 1960, "Unedited year MUST update from modified file")
        XCTAssertEqual(afterRescan.comment, "Updated Disk Comment", "Unedited comment MUST update from modified file")
    }

    // MARK: - 3. Read-Only Cover Replacement & Cover Removal Survive Rescan AND Folder Watcher

    func testReadOnlyCoverReplacementAndRemovalSurviveRescanAndFolderWatcher() async throws {
        let state = try await makeAppState(folderName: "AppData_ROCoverRescan")
        defer { Task { await state.database.close() } }

        let coverAData = try makeSolidPNG(width: 64, height: 64, r: 220, g: 40, b: 40)
        let coverAInfo = try XCTUnwrap(ArtworkManager.inspectImage(coverAData))
        let coverBData = try makeSolidPNG(width: 96, height: 96, r: 30, g: 90, b: 220)
        let coverBInfo = try XCTUnwrap(ArtworkManager.inspectImage(coverBData))

        let musicDir = tempDir.appendingPathComponent("Music_ROCoverRescan", isDirectory: true)
        let wavURL = musicDir.appendingPathComponent("01_CoverTrack.wav")
        let embeddedCoverA = EmbeddedArtwork(
            kind: .frontCover,
            mimeType: coverAInfo.mimeType,
            width: coverAInfo.width,
            height: coverAInfo.height,
            data: coverAData
        )
        try writeTaggedWAV(to: wavURL, title: "Cover Test", artworks: [embeddedCoverA])
        let originalDiskHash = try sha256Hex(of: wavURL)

        let source = LibrarySource(name: "Cover Source", rootPath: musicDir.path, managementMode: .nonDestructive)
        try await state.database.upsertSource(source)
        await state.scanSource(source)

        let scanned = try XCTUnwrap(state.allTracks.first(where: { $0.filePath == wavURL.path }))
        XCTAssertEqual(scanned.artworkHash, coverAInfo.sha256)
        XCTAssertTrue(scanned.hasFrontCover)

        // Replace cover in Read-Only mode with Cover B
        let candidateB = CoverMatchCandidate(
            id: "cand-b",
            source: .localFile,
            albumTitle: "Kind of Blue",
            artistName: "Miles Davis",
            width: coverBInfo.width,
            height: coverBInfo.height,
            mimeType: coverBInfo.mimeType,
            imageData: coverBData,
            sha256: coverBInfo.sha256
        )
        let tx = await state.applyCoverCandidate(candidateB, scope: .tracks([scanned.id]))
        XCTAssertNotNil(tx)
        XCTAssertEqual(try sha256Hex(of: wavURL), originalDiskHash, "File must stay untouched in Read-Only mode")

        let afterCoverB = try await fetchTrackOrFail(state.database, id: scanned.id)
        XCTAssertEqual(afterCoverB.artworkHash, coverBInfo.sha256)
        XCTAssertTrue(afterCoverB.userEditedFields.contains(TrackMetadataField.artwork.rawValue))

        // Bump mtime + rescan -> Cover B must NOT be overwritten by embedded Cover A
        try bumpModificationDate(at: wavURL, bySeconds: 10)
        await state.scanSource(source)
        let afterScanCoverB = try await fetchTrackOrFail(state.database, id: scanned.id)
        XCTAssertEqual(afterScanCoverB.artworkHash, coverBInfo.sha256, "Read-only cover MUST survive rescan")
        XCTAssertEqual(afterScanCoverB.artworkWidth, coverBInfo.width)

        // Bump mtime + folder watcher event -> Cover B must STILL survive
        try bumpModificationDate(at: wavURL, bySeconds: 15)
        await state.handleFileWatchEvent(.modified(url: wavURL, sourceID: source.id))
        let afterWatcherCoverB = try await fetchTrackOrFail(state.database, id: scanned.id)
        XCTAssertEqual(afterWatcherCoverB.artworkHash, coverBInfo.sha256, "Read-only cover MUST survive folder watcher re-read")

        // Now REMOVE cover completely in Read-Only mode -> rescan & watcher must NOT resurrect embedded Cover A
        var removedCoverTrack = afterWatcherCoverB
        removedCoverTrack.artworkHash = nil
        removedCoverTrack.artworkWidth = 0
        removedCoverTrack.artworkHeight = 0
        removedCoverTrack.hasFrontCover = false
        let removedOK = await state.commitTagEdits(updatedTracks: [removedCoverTrack], operationName: "Remove Front Cover")
        XCTAssertTrue(removedOK)

        try bumpModificationDate(at: wavURL, bySeconds: 20)
        await state.scanSource(source)
        let afterScanRemoved = try await fetchTrackOrFail(state.database, id: scanned.id)
        XCTAssertNil(afterScanRemoved.artworkHash, "Removed cover must NOT resurrect on rescan")
        XCTAssertFalse(afterScanRemoved.hasFrontCover)
        XCTAssertTrue(afterScanRemoved.userEditedFields.contains(TrackMetadataField.artwork.rawValue))

        try bumpModificationDate(at: wavURL, bySeconds: 25)
        await state.handleFileWatchEvent(.modified(url: wavURL, sourceID: source.id))
        let afterWatcherRemoved = try await fetchTrackOrFail(state.database, id: scanned.id)
        XCTAssertNil(afterWatcherRemoved.artworkHash, "Removed cover must NOT resurrect on folder watcher event")
        XCTAssertFalse(afterWatcherRemoved.hasFrontCover)
    }

    // MARK: - 4. Undo & Redo Cleanly Update userEditedFields & Future Rescan Behavior

    func testUndoAndRedoRestoreUserEditedFieldsForFutureRescans() async throws {
        let state = try await makeAppState(folderName: "AppData_ROUndoRedo")
        defer { Task { await state.database.close() } }

        let undoManager = UndoManager()
        state.undoManager = undoManager

        let musicDir = tempDir.appendingPathComponent("Music_ROUndoRedo", isDirectory: true)
        let wavURL = musicDir.appendingPathComponent("01_UndoTrack.wav")
        try writeTaggedWAV(to: wavURL, title: "Original Title")

        let source = LibrarySource(name: "Undo Source", rootPath: musicDir.path, managementMode: .nonDestructive)
        try await state.database.upsertSource(source)
        await state.scanSource(source)

        let scanned = try XCTUnwrap(state.allTracks.first(where: { $0.filePath == wavURL.path }))
        var edited = scanned
        edited.title = "Edited In Read-Only"
        let committed = await state.commitTagEdits(updatedTracks: [edited], operationName: "Rename Track")
        XCTAssertTrue(committed)

        let afterCommit = try await fetchTrackOrFail(state.database, id: scanned.id)
        XCTAssertEqual(afterCommit.title, "Edited In Read-Only")
        XCTAssertTrue(afterCommit.userEditedFields.contains(TrackMetadataField.title.rawValue))

        // Undo via UndoManager
        XCTAssertTrue(undoManager.canUndo)
        undoManager.undo()
        for _ in 0..<50 {
            if state.tracksByID[scanned.id]?.title == "Original Title" { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        let afterUndo = try await fetchTrackOrFail(state.database, id: scanned.id)
        XCTAssertEqual(afterUndo.title, "Original Title")
        XCTAssertFalse(afterUndo.userEditedFields.contains(TrackMetadataField.title.rawValue), "Undo must clear title from userEditedFields")

        // Redo via UndoManager -> restores edited title AND userEditedFields so rescan preserves it again
        XCTAssertTrue(undoManager.canRedo)
        undoManager.redo()
        for _ in 0..<50 {
            if state.tracksByID[scanned.id]?.title == "Edited In Read-Only" { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let afterRedo = try await fetchTrackOrFail(state.database, id: scanned.id)
        XCTAssertEqual(afterRedo.title, "Edited In Read-Only")
        XCTAssertTrue(afterRedo.userEditedFields.contains(TrackMetadataField.title.rawValue), "Redo must restore title in userEditedFields")

        // Undo once more via restoreTagTransaction directly, then verify external disk edit takes effect on rescan
        let latestTx = try XCTUnwrap(state.tagTransactions.first(where: { !$0.isRestored }))
        let restored = await state.restoreTagTransaction(latestTx)
        XCTAssertTrue(restored)

        try writeTaggedWAV(to: wavURL, title: "Updated External Title")
        try bumpModificationDate(at: wavURL, bySeconds: 20)
        await state.scanSource(source)

        let afterExternalRescan = try await fetchTrackOrFail(state.database, id: scanned.id)
        XCTAssertEqual(afterExternalRescan.title, "Updated External Title", "After Undo clears userEditedFields, rescan should reflect disk")
    }

    // MARK: - 5. Safe Tag Writing Clears Written Fields & Legacy Guard; CUE Tracks Keep Overrides

    func testSafeTagWritingClearsWrittenFieldsAndLegacyGuardWhileCUEKeepsOverrides() async throws {
        let state = try await makeAppState(folderName: "AppData_SafeWriteClear")
        defer { Task { await state.database.close() } }

        let musicDir = tempDir.appendingPathComponent("Music_SafeWriteClear", isDirectory: true)
        let wavURL = musicDir.appendingPathComponent("01_SafeWrite.wav")
        try writeTaggedWAV(to: wavURL, title: "Initial Title", comment: "Initial Comment")

        let source = LibrarySource(name: "SafeWrite Source", rootPath: musicDir.path, managementMode: .nonDestructive)
        try await state.database.upsertSource(source)
        await state.scanSource(source)

        var track = try XCTUnwrap(state.allTracks.first(where: { $0.filePath == wavURL.path }))
        // Simulate upgraded legacy guard + read-only edits to title & artwork
        track.hasLegacyMetadataGuard = true
        track.userEditedFields = [TrackMetadataField.title.rawValue, TrackMetadataField.artwork.rawValue]
        track.title = "Library-Only Title"
        let coverData = try makeSolidPNG(width: 64, height: 64, r: 10, g: 180, b: 90)
        let coverInfo = try XCTUnwrap(ArtworkManager.inspectImage(coverData))
        try await state.database.saveArtwork(
            hash: coverInfo.sha256,
            mimeType: coverInfo.mimeType,
            width: coverInfo.width,
            height: coverInfo.height,
            data: coverData
        )
        track.artworkHash = coverInfo.sha256
        track.artworkWidth = coverInfo.width
        track.artworkHeight = coverInfo.height
        track.hasFrontCover = true
        try await state.database.upsertTrack(track)
        await state.reloadTracksFromDatabase()

        // Switch to Safe Tag Writing mode and write tags (without embedding artwork)
        state.preferences.tagWritePolicy = .canWriteTags
        var diskEdited = track
        diskEdited.title = "Written To Disk Title"
        let wroteTags = await state.commitTagEdits(updatedTracks: [diskEdited], operationName: "Write Tags To Disk")
        XCTAssertTrue(wroteTags)

        let afterTagWrite = try await fetchTrackOrFail(state.database, id: track.id)
        XCTAssertFalse(afterTagWrite.hasLegacyMetadataGuard, "Safe Tag Writing must clear hasLegacyMetadataGuard")
        XCTAssertFalse(afterTagWrite.userEditedFields.contains(TrackMetadataField.title.rawValue), "Written tag field must be cleared")
        XCTAssertTrue(afterTagWrite.userEditedFields.contains(TrackMetadataField.artwork.rawValue), "Un-embedded read-only cover must stay protected until embedded")

        // Now embed cover in Safe Tag Writing mode -> artwork override also clears!
        let candidate = CoverMatchCandidate(
            id: "cand-embed",
            source: .localFile,
            albumTitle: "Kind of Blue",
            artistName: "Miles Davis",
            width: coverInfo.width,
            height: coverInfo.height,
            mimeType: coverInfo.mimeType,
            imageData: coverData,
            sha256: coverInfo.sha256
        )
        let embedTx = await state.applyCoverCandidate(candidate, scope: .tracks([track.id]), embedIntoFiles: true)
        XCTAssertNotNil(embedTx)

        let afterEmbed = try await fetchTrackOrFail(state.database, id: track.id)
        XCTAssertTrue(afterEmbed.userEditedFields.isEmpty, "Embedding cover in Safe Tag Writing must clear artwork from userEditedFields")
        XCTAssertFalse(afterEmbed.hasLegacyMetadataGuard)

        // CUE virtual track edited even under Safe Tag Writing stays library-only and records userEditedFields
        let cueAudioURL = musicDir.appendingPathComponent("album_image.wav")
        try writeTaggedWAV(to: cueAudioURL, title: "Album Image")
        let cueSheetURL = musicDir.appendingPathComponent("album_image.cue")
        let cueText = """
        PERFORMER "Bill Evans"
        TITLE "Waltz for Debby"
        FILE "album_image.wav" WAVE
          TRACK 01 AUDIO
            TITLE "My Foolish Heart"
            PERFORMER "Bill Evans"
            INDEX 01 00:00:00
        """
        try cueText.write(to: cueSheetURL, atomically: true, encoding: .utf8)
        await state.scanSource(source)

        var cueTrack = try XCTUnwrap(state.allTracks.first(where: { $0.cueSheetPath == cueSheetURL.path }))
        cueTrack.title = "My Foolish Heart (Live Take)"
        let cueOK = await state.commitTagEdits(updatedTracks: [cueTrack], operationName: "Edit CUE Title")
        XCTAssertTrue(cueOK)

        let afterCueEdit = try await fetchTrackOrFail(state.database, id: cueTrack.id)
        XCTAssertTrue(afterCueEdit.userEditedFields.contains(TrackMetadataField.title.rawValue))

        try bumpModificationDate(at: cueSheetURL, bySeconds: 15)
        await state.scanSource(source)
        let afterCueRescan = try await fetchTrackOrFail(state.database, id: cueTrack.id)
        XCTAssertEqual(afterCueRescan.title, "My Foolish Heart (Live Take)", "CUE read-only edit must survive CUE rescan")
    }

    // MARK: - 6. Pre-Migration SQLite Backup & Schema v4 -> v5 Backfill + Legacy Guard

    func testPreMigrationBackupAndV4ToV5UpgradeBackfillAndLegacyGuard() async throws {
        let dbURL = tempDir.appendingPathComponent("SonoKeepV4Upgrade.sqlite")
        let backupURL = LibraryDatabase.preMigrationBackupURL(for: dbURL, targetVersion: 5)
        XCTAssertEqual(backupURL.lastPathComponent, "SonoKeepV4Upgrade.pre-v5-backup.sqlite")

        let trackEditedID = UUID()
        let trackUndoneID = UUID()
        let trackNoHistoryID = UUID()
        let txActiveID = UUID()
        let txRestoredID = UUID()

        // Create an authentic Schema v4 database using raw SQLite3 (without v5 columns)
        var rawHandle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &rawHandle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        let h = try XCTUnwrap(rawHandle)

        let prevEditedTrack = Track(
            id: trackEditedID,
            filePath: "/Music/track1.flac",
            format: .flac,
            title: "Original V4 Title",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            genres: ["Jazz"],
            year: 1959
        )
        let prevEditedJSON = String(data: try JSONEncoder().encode(prevEditedTrack), encoding: .utf8)!
            .replacingOccurrences(of: "'", with: "''")

        let prevUndoneTrack = Track(
            id: trackUndoneID,
            filePath: "/Music/track2.flac",
            format: .flac,
            title: "Before Undone Edit",
            artists: ["John Coltrane"],
            album: "Blue Train",
            albumArtists: ["John Coltrane"],
            genres: ["Jazz"],
            year: 1957
        )
        let prevUndoneJSON = String(data: try JSONEncoder().encode(prevUndoneTrack), encoding: .utf8)!
            .replacingOccurrences(of: "'", with: "''")

        let v4SeedSQL = """
        PRAGMA journal_mode = WAL;
        CREATE TABLE schema_version (version INTEGER PRIMARY KEY, applied_at REAL NOT NULL);
        INSERT INTO schema_version(version, applied_at) VALUES (4, 1700000000);

        CREATE TABLE tracks (
            id TEXT PRIMARY KEY,
            source_id TEXT,
            file_path TEXT NOT NULL,
            volume_uuid TEXT,
            relative_path TEXT,
            is_offline INTEGER NOT NULL DEFAULT 0,
            file_size INTEGER NOT NULL DEFAULT 0,
            file_hash TEXT,
            audio_fingerprint TEXT,
            date_added REAL NOT NULL,
            date_modified REAL NOT NULL,
            is_corrupt INTEGER NOT NULL DEFAULT 0,
            corruption_reason TEXT,
            format TEXT NOT NULL,
            tag_types_json TEXT NOT NULL,
            codec_name TEXT NOT NULL,
            sample_rate INTEGER NOT NULL DEFAULT 44100,
            bit_depth INTEGER NOT NULL DEFAULT 16,
            channels INTEGER NOT NULL DEFAULT 2,
            bitrate_kbps INTEGER NOT NULL DEFAULT 0,
            duration_seconds REAL NOT NULL DEFAULT 0,
            is_lossless INTEGER NOT NULL DEFAULT 0,
            is_hires INTEGER NOT NULL DEFAULT 0,
            cue_sheet_path TEXT,
            cue_track_number INTEGER,
            cue_start_seconds REAL,
            cue_end_seconds REAL,
            replaygain_track_db REAL,
            replaygain_track_peak REAL,
            replaygain_album_db REAL,
            replaygain_album_peak REAL,
            dynamic_range_dr INTEGER,
            peak_to_loudness_ratio REAL,
            waveform_blob BLOB,
            artwork_hash TEXT,
            artwork_width INTEGER NOT NULL DEFAULT 0,
            artwork_height INTEGER NOT NULL DEFAULT 0,
            has_front_cover INTEGER NOT NULL DEFAULT 0,
            has_back_cover INTEGER NOT NULL DEFAULT 0,
            has_booklet INTEGER NOT NULL DEFAULT 0,
            lyrics_plain TEXT,
            lyrics_synced_lrc TEXT,
            title TEXT NOT NULL,
            artists_json TEXT NOT NULL,
            album TEXT NOT NULL,
            album_artists_json TEXT NOT NULL,
            genres_json TEXT NOT NULL,
            track_number INTEGER,
            track_total INTEGER,
            disc_number INTEGER,
            disc_total INTEGER,
            year INTEGER,
            original_year INTEGER,
            release_date TEXT,
            comment TEXT,
            grouping TEXT,
            copyright TEXT,
            isrc TEXT,
            barcode TEXT,
            catalog_number TEXT,
            record_label TEXT,
            bpm INTEGER,
            musical_key TEXT,
            is_compilation INTEGER NOT NULL DEFAULT 0,
            is_gapless INTEGER NOT NULL DEFAULT 0,
            sort_title TEXT,
            sort_artist TEXT,
            sort_album TEXT,
            sort_album_artist TEXT,
            sort_composer TEXT,
            composers_json TEXT NOT NULL,
            work TEXT,
            movement TEXT,
            movement_number INTEGER,
            movement_total INTEGER,
            conductors_json TEXT NOT NULL,
            performers_json TEXT NOT NULL,
            orchestra TEXT,
            moods_json TEXT NOT NULL,
            styles_json TEXT NOT NULL,
            custom_fields_json TEXT NOT NULL,
            mb_track_id TEXT,
            mb_recording_id TEXT,
            mb_release_id TEXT,
            mb_artist_id TEXT,
            discogs_release_id TEXT,
            rating INTEGER NOT NULL DEFAULT 0,
            play_count INTEGER NOT NULL DEFAULT 0,
            skip_count INTEGER NOT NULL DEFAULT 0,
            last_played REAL,
            is_loved INTEGER NOT NULL DEFAULT 0,
            artist_display TEXT NOT NULL,
            album_artist_display TEXT NOT NULL,
            genre_display TEXT NOT NULL,
            composer_display TEXT NOT NULL,
            effective_sort_title TEXT NOT NULL,
            effective_sort_album TEXT NOT NULL,
            effective_sort_artist TEXT NOT NULL,
            effective_sort_album_artist TEXT NOT NULL,
            effective_sort_composer TEXT NOT NULL,
            spectral_verdict TEXT,
            effective_cutoff_hz REAL,
            resume_position_seconds REAL,
            album_type TEXT
        );

        CREATE TABLE saved_layouts (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            layout_json TEXT NOT NULL,
            is_built_in INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE tag_transactions (
            id TEXT PRIMARY KEY,
            operation_name TEXT NOT NULL,
            created_at REAL NOT NULL,
            file_moves_json TEXT NOT NULL,
            is_restored INTEGER NOT NULL DEFAULT 0,
            write_policy_at_commit TEXT NOT NULL DEFAULT 'neverModifyFiles',
            modified_files_on_disk INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE tag_snapshots (
            id TEXT PRIMARY KEY,
            transaction_id TEXT NOT NULL REFERENCES tag_transactions(id) ON DELETE CASCADE,
            track_id TEXT NOT NULL,
            file_path TEXT NOT NULL,
            created_at REAL NOT NULL,
            operation_name TEXT NOT NULL,
            previous_track_json TEXT NOT NULL,
            raw_tag_backup_path TEXT
        );

        INSERT INTO tracks (
            id, file_path, is_offline, file_size, date_added, date_modified, is_corrupt,
            format, tag_types_json, codec_name, sample_rate, bit_depth, channels, bitrate_kbps, duration_seconds,
            is_lossless, is_hires, artwork_hash, artwork_width, artwork_height, has_front_cover, has_back_cover, has_booklet,
            title, artists_json, album, album_artists_json, genres_json, year, is_compilation, is_gapless,
            composers_json, conductors_json, performers_json, moods_json, styles_json, custom_fields_json,
            rating, play_count, skip_count, is_loved,
            artist_display, album_artist_display, genre_display, composer_display,
            effective_sort_title, effective_sort_album, effective_sort_artist, effective_sort_album_artist, effective_sort_composer
        ) VALUES
        (
            '\(trackEditedID.uuidString)', '/Music/track1.flac', 0, 1000, 1700000000, 1700000000, 0,
            'flac', '["vorbis"]', 'FLAC', 44100, 16, 2, 900, 200.0,
            1, 0, 'custom-cover-hash-1', 500, 500, 1, 0, 0,
            'User Edited V4 Title', '["Miles Davis"]', 'Kind of Blue', '["Miles Davis"]', '["Jazz"]', 1959, 0, 0,
            '[]', '[]', '[]', '[]', '[]', '{}',
            80, 3, 0, 1,
            'Miles Davis', 'Miles Davis', 'Jazz', '',
            'User Edited V4 Title', 'Kind of Blue', 'Miles Davis', 'Miles Davis', ''
        ),
        (
            '\(trackUndoneID.uuidString)', '/Music/track2.flac', 0, 1000, 1700000000, 1700000000, 0,
            'flac', '["vorbis"]', 'FLAC', 44100, 16, 2, 900, 200.0,
            1, 0, NULL, 0, 0, 0, 0, 0,
            'Different After Undone', '["John Coltrane"]', 'Blue Train', '["John Coltrane"]', '["Jazz"]', 1957, 0, 0,
            '[]', '[]', '[]', '[]', '[]', '{}',
            0, 0, 0, 0,
            'John Coltrane', 'John Coltrane', 'Jazz', '',
            'Different After Undone', 'Blue Train', 'John Coltrane', 'John Coltrane', ''
        ),
        (
            '\(trackNoHistoryID.uuidString)', '/Music/track3.flac', 0, 1000, 1700000000, 1700000000, 0,
            'flac', '["vorbis"]', 'FLAC', 44100, 16, 2, 900, 200.0,
            1, 0, 'legacy-build4-cover', 600, 600, 1, 0, 0,
            'Build 4 Curated Title', '["Build 4 Artist"]', 'Build 4 Album', '["Build 4 Artist"]', '["Ambient"]', 2020, 0, 0,
            '[]', '[]', '[]', '[]', '[]', '{}',
            100, 5, 0, 1,
            'Build 4 Artist', 'Build 4 Artist', 'Ambient', '',
            'Build 4 Curated Title', 'Build 4 Album', 'Build 4 Artist', 'Build 4 Artist', ''
        );

        INSERT INTO tag_transactions (id, operation_name, created_at, file_moves_json, is_restored, write_policy_at_commit, modified_files_on_disk)
        VALUES
            ('\(txActiveID.uuidString)', 'Edit V4 Title', 1700000100, '[]', 0, 'neverModifyFiles', 0),
            ('\(txRestoredID.uuidString)', 'Undone V4 Edit', 1700000200, '[]', 1, 'neverModifyFiles', 0);

        INSERT INTO tag_snapshots (id, transaction_id, track_id, file_path, created_at, operation_name, previous_track_json, raw_tag_backup_path)
        VALUES
            ('\(UUID().uuidString)', '\(txActiveID.uuidString)', '\(trackEditedID.uuidString)', '/Music/track1.flac', 1700000100, 'Edit V4 Title', '\(prevEditedJSON)', NULL),
            ('\(UUID().uuidString)', '\(txRestoredID.uuidString)', '\(trackUndoneID.uuidString)', '/Music/track2.flac', 1700000200, 'Undone V4 Edit', '\(prevUndoneJSON)', NULL);
        """

        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(h, v4SeedSQL, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "unknown"
            if let errMsg { sqlite3_free(errMsg) }
            sqlite3_close_v2(h)
            XCTFail("Failed to seed v4 DB: \(msg)")
            return
        }
        sqlite3_close_v2(h)

        // Opening with LibraryDatabase triggers pre-v5 backup + v4 -> v5 migration
        let db = try LibraryDatabase(url: dbURL)
        defer { Task { await db.close() } }

        // 1. Verify pre-migration backup exists, passes quick_check, and is still schema v4 with all 3 rows
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path), "Pre-v5 backup MUST be created beside DB")
        var backupHandle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(backupURL.path, &backupHandle, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        let bh = try XCTUnwrap(backupHandle)
        defer { sqlite3_close_v2(bh) }

        var checkStmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(bh, "PRAGMA quick_check;", -1, &checkStmt, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(checkStmt), SQLITE_ROW)
        XCTAssertEqual(String(cString: sqlite3_column_text(checkStmt, 0)), "ok")
        sqlite3_finalize(checkStmt)

        var verStmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(bh, "SELECT MAX(version) FROM schema_version;", -1, &verStmt, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(verStmt), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(verStmt, 0), 4, "Backup must capture exact pre-v5 state")
        sqlite3_finalize(verStmt)

        var cntStmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(bh, "SELECT COUNT(*) FROM tracks;", -1, &cntStmt, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(cntStmt), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(cntStmt, 0), 3)
        sqlite3_finalize(cntStmt)

        // 2. Verify migrated DB backfilled userEditedFields and marked all pre-existing tracks with legacy guard
        let migratedEdited = try await fetchTrackOrFail(db, id: trackEditedID)
        XCTAssertTrue(migratedEdited.userEditedFields.contains(TrackMetadataField.title.rawValue), "Active v4 snapshot diff must backfill title")
        XCTAssertTrue(migratedEdited.userEditedFields.contains(TrackMetadataField.artwork.rawValue), "Active v4 snapshot diff must backfill artwork")
        XCTAssertTrue(migratedEdited.hasLegacyMetadataGuard)

        let migratedUndone = try await fetchTrackOrFail(db, id: trackUndoneID)
        XCTAssertFalse(migratedUndone.userEditedFields.contains(TrackMetadataField.title.rawValue), "Restored/undone v4 snapshot must NOT backfill userEditedFields")
        XCTAssertTrue(migratedUndone.hasLegacyMetadataGuard)

        let migratedNoHistory = try await fetchTrackOrFail(db, id: trackNoHistoryID)
        XCTAssertTrue(migratedNoHistory.userEditedFields.isEmpty)
        XCTAssertTrue(migratedNoHistory.hasLegacyMetadataGuard, "Pre-existing Build 4 track without snapshot history MUST have legacy_metadata_guard = 1")

        // 3. Verify legacy metadata guard preserves non-empty Build 4 DB values while updating empty & technical fields from disk
        var diskRead = Track(
            filePath: "/Music/track3.flac",
            fileSize: 99_999,
            dateModified: Date(timeIntervalSince1970: 1_800_000_000),
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            bitrateKbps: 2800,
            durationSeconds: 312.5,
            isLossless: true,
            isHiRes: true,
            artworkHash: "disk-embedded-cover",
            artworkWidth: 300,
            artworkHeight: 300,
            hasFrontCover: true,
            title: "Original Disk Title",
            artists: ["Original Disk Artist"],
            album: "Original Disk Album",
            albumArtists: ["Original Disk Artist"],
            genres: ["Rock"],
            year: 1995,
            comment: "Fresh Disk Comment"
        )
        AppState.preserveDBMetadata(from: migratedNoHistory, into: &diskRead, readOnlyMode: true)
        XCTAssertEqual(diskRead.title, "Build 4 Curated Title", "Legacy guard must preserve non-empty DB title")
        XCTAssertEqual(diskRead.artists, ["Build 4 Artist"], "Legacy guard must preserve non-empty DB artist")
        XCTAssertEqual(diskRead.album, "Build 4 Album", "Legacy guard must preserve non-empty DB album")
        XCTAssertEqual(diskRead.genres, ["Ambient"], "Legacy guard must preserve non-empty DB genre")
        XCTAssertEqual(diskRead.year, 2020, "Legacy guard must preserve non-empty DB year")
        XCTAssertEqual(diskRead.artworkHash, "legacy-build4-cover", "Legacy guard must preserve non-empty DB artworkHash")
        XCTAssertEqual(diskRead.comment, "Fresh Disk Comment", "Empty DB comment should still populate from disk")
        XCTAssertEqual(diskRead.sampleRate, 96_000, "Technical audio fields must update from disk")
        XCTAssertEqual(diskRead.bitrateKbps, 2800, "Technical bitrate must update from disk")
        XCTAssertEqual(diskRead.durationSeconds, 312.5, accuracy: 0.01)

        // 4. Verify brand-new v5 DB does NOT create a pre-v5 backup and defaults legacy guard to false
        let freshURL = tempDir.appendingPathComponent("FreshV5.sqlite")
        let freshDB = try LibraryDatabase(url: freshURL)
        defer { Task { await freshDB.close() } }
        XCTAssertFalse(FileManager.default.fileExists(atPath: LibraryDatabase.preMigrationBackupURL(for: freshURL, targetVersion: 5).path))
        let freshTrack = Track(filePath: "/Music/new.flac", format: .flac, title: "Brand New")
        try await freshDB.upsertTrack(freshTrack)
        let fetchedFresh = try await fetchTrackOrFail(freshDB, id: freshTrack.id)
        XCTAssertFalse(fetchedFresh.hasLegacyMetadataGuard)
    }

    // MARK: - 7. Artwork Cleanup Safety Protects Undo & Redo Snapshot Covers

    func testPruneOrphanedArtworkProtectsUndoAndRedoSnapshotCovers() async throws {
        let state = try await makeAppState(folderName: "AppData_ArtworkPruneSafety")
        defer { Task { await state.database.close() } }

        let coverAData = try makeSolidPNG(width: 48, height: 48, r: 200, g: 20, b: 20)
        let coverAInfo = try XCTUnwrap(ArtworkManager.inspectImage(coverAData))
        let coverBData = try makeSolidPNG(width: 48, height: 48, r: 20, g: 200, b: 20)
        let coverBInfo = try XCTUnwrap(ArtworkManager.inspectImage(coverBData))
        let orphanData = try makeSolidPNG(width: 48, height: 48, r: 20, g: 20, b: 200)
        let orphanInfo = try XCTUnwrap(ArtworkManager.inspectImage(orphanData))

        try await state.database.saveArtwork(hash: coverAInfo.sha256, mimeType: coverAInfo.mimeType, width: 48, height: 48, data: coverAData)
        try await state.database.saveArtwork(hash: orphanInfo.sha256, mimeType: orphanInfo.mimeType, width: 48, height: 48, data: orphanData)

        let track = Track(
            filePath: tempDir.appendingPathComponent("prune_test.wav").path,
            format: .wav,
            artworkHash: coverAInfo.sha256,
            artworkWidth: 48,
            artworkHeight: 48,
            hasFrontCover: true,
            title: "Artwork Safety",
            artists: ["Artist"],
            album: "Album"
        )
        try await state.database.upsertTrack(track)
        await state.reloadTracksFromDatabase()

        // Replace Cover A -> Cover B in read-only mode
        let candB = CoverMatchCandidate(
            id: "cand-prune-b",
            source: .localFile,
            albumTitle: "Album",
            artistName: "Artist",
            width: 48,
            height: 48,
            mimeType: coverBInfo.mimeType,
            imageData: coverBData,
            sha256: coverBInfo.sha256
        )
        let appliedTx = await state.applyCoverCandidate(candB, scope: .tracks([track.id]))
        let tx = try XCTUnwrap(appliedTx)

        // Prune orphaned artwork: ONLY `orphanInfo` should be deleted; Cover A (undo snapshot) & Cover B (active) MUST stay!
        let prunedFirst = try await state.database.pruneOrphanedArtwork()
        XCTAssertEqual(prunedFirst, 1, "Only genuinely unreferenced orphan artwork should be pruned")
        let cachedA = try await state.database.fetchArtwork(hash: coverAInfo.sha256)
        let cachedB = try await state.database.fetchArtwork(hash: coverBInfo.sha256)
        let cachedOrphan = try await state.database.fetchArtwork(hash: orphanInfo.sha256)
        XCTAssertNotNil(cachedA, "Undoable previous cover in tag_snapshots MUST NOT be pruned")
        XCTAssertNotNil(cachedB, "Active cover MUST NOT be pruned")
        XCTAssertNil(cachedOrphan, "Unreferenced orphan cover MUST be pruned")

        // Undo cover change -> Track reverts to Cover A; Cover B (referenced in updated_track_json for Redo) MUST also remain protected
        let undone = await state.restoreTagTransaction(tx)
        XCTAssertTrue(undone)
        let prunedAfterUndo = try await state.database.pruneOrphanedArtwork()
        XCTAssertEqual(prunedAfterUndo, 0)
        let cachedAAfterUndo = try await state.database.fetchArtwork(hash: coverAInfo.sha256)
        let cachedBAfterUndo = try await state.database.fetchArtwork(hash: coverBInfo.sha256)
        XCTAssertNotNil(cachedAAfterUndo)
        XCTAssertNotNil(cachedBAfterUndo)
    }

    // MARK: - 8. M2: Build 4 Safe Tag Writing Transaction (`modified_files_on_disk = 1`) Must NOT Pin `user_edited_fields`

    func testM2Build4SafeTagWritingTransactionDoesNotPinUserEditedFields() async throws {
        let dbURL = tempDir.appendingPathComponent("V4SafeWriteMigration.sqlite")
        var rawHandle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &rawHandle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        let h = try XCTUnwrap(rawHandle)

        let diskWrittenTrackID = UUID()
        let libraryOnlyTrackID = UUID()
        let txSafeWriteID = UUID()
        let txLibraryOnlyID = UUID()

        let encoder = JSONEncoder()
        let prevSafeWriteJSON = String(
            data: try encoder.encode(Track(
                id: diskWrittenTrackID,
                filePath: "/Music/safe_written.flac",
                format: .flac,
                title: "Pre-Write Disk Title",
                artists: ["Artist"],
                album: "Album"
            )),
            encoding: .utf8
        )!.replacingOccurrences(of: "'", with: "''")

        let prevLibraryOnlyJSON = String(
            data: try encoder.encode(Track(
                id: libraryOnlyTrackID,
                filePath: "/Music/lib_only.flac",
                format: .flac,
                title: "Original Library Only Title",
                artists: ["Artist"],
                album: "Album"
            )),
            encoding: .utf8
        )!.replacingOccurrences(of: "'", with: "''")

        var prefs = AppPreferences()
        prefs.tagWritePolicy = .canWriteTags
        let prefsJSON = String(data: try encoder.encode(prefs), encoding: .utf8)!.replacingOccurrences(of: "'", with: "''")

        let seedSQL = """
        PRAGMA journal_mode = WAL;
        CREATE TABLE schema_version (version INTEGER PRIMARY KEY, applied_at REAL NOT NULL);
        INSERT INTO schema_version(version, applied_at) VALUES (4, 1700000000);

        CREATE TABLE app_preferences (key TEXT PRIMARY KEY, value_json TEXT NOT NULL, updated_at REAL NOT NULL);
        INSERT INTO app_preferences(key, value_json, updated_at) VALUES ('app_preferences', '\(prefsJSON)', 1700000000);

        CREATE TABLE tracks (
            id TEXT PRIMARY KEY, source_id TEXT, file_path TEXT NOT NULL, volume_uuid TEXT, relative_path TEXT,
            is_offline INTEGER NOT NULL DEFAULT 0, file_size INTEGER NOT NULL DEFAULT 0, file_hash TEXT, audio_fingerprint TEXT,
            date_added REAL NOT NULL, date_modified REAL NOT NULL, is_corrupt INTEGER NOT NULL DEFAULT 0, corruption_reason TEXT,
            format TEXT NOT NULL, tag_types_json TEXT NOT NULL, codec_name TEXT NOT NULL,
            sample_rate INTEGER NOT NULL DEFAULT 44100, bit_depth INTEGER NOT NULL DEFAULT 16, channels INTEGER NOT NULL DEFAULT 2,
            bitrate_kbps INTEGER NOT NULL DEFAULT 0, duration_seconds REAL NOT NULL DEFAULT 0,
            is_lossless INTEGER NOT NULL DEFAULT 0, is_hires INTEGER NOT NULL DEFAULT 0,
            cue_sheet_path TEXT, cue_track_number INTEGER, cue_start_seconds REAL, cue_end_seconds REAL,
            replaygain_track_db REAL, replaygain_track_peak REAL, replaygain_album_db REAL, replaygain_album_peak REAL,
            dynamic_range_dr INTEGER, peak_to_loudness_ratio REAL, waveform_blob BLOB,
            artwork_hash TEXT, artwork_width INTEGER NOT NULL DEFAULT 0, artwork_height INTEGER NOT NULL DEFAULT 0,
            has_front_cover INTEGER NOT NULL DEFAULT 0, has_back_cover INTEGER NOT NULL DEFAULT 0, has_booklet INTEGER NOT NULL DEFAULT 0,
            lyrics_plain TEXT, lyrics_synced_lrc TEXT,
            title TEXT NOT NULL, artists_json TEXT NOT NULL, album TEXT NOT NULL, album_artists_json TEXT NOT NULL, genres_json TEXT NOT NULL,
            track_number INTEGER, track_total INTEGER, disc_number INTEGER, disc_total INTEGER, year INTEGER, original_year INTEGER,
            release_date TEXT, comment TEXT, grouping TEXT, copyright TEXT, isrc TEXT, barcode TEXT, catalog_number TEXT, record_label TEXT,
            bpm INTEGER, musical_key TEXT, is_compilation INTEGER NOT NULL DEFAULT 0, is_gapless INTEGER NOT NULL DEFAULT 0,
            sort_title TEXT, sort_artist TEXT, sort_album TEXT, sort_album_artist TEXT, sort_composer TEXT,
            composers_json TEXT NOT NULL, work TEXT, movement TEXT, movement_number INTEGER, movement_total INTEGER,
            conductors_json TEXT NOT NULL, performers_json TEXT NOT NULL, orchestra TEXT,
            moods_json TEXT NOT NULL, styles_json TEXT NOT NULL, custom_fields_json TEXT NOT NULL,
            mb_track_id TEXT, mb_recording_id TEXT, mb_release_id TEXT, mb_artist_id TEXT, discogs_release_id TEXT,
            rating INTEGER NOT NULL DEFAULT 0, play_count INTEGER NOT NULL DEFAULT 0, skip_count INTEGER NOT NULL DEFAULT 0,
            last_played REAL, is_loved INTEGER NOT NULL DEFAULT 0,
            artist_display TEXT NOT NULL, album_artist_display TEXT NOT NULL, genre_display TEXT NOT NULL, composer_display TEXT NOT NULL,
            effective_sort_title TEXT NOT NULL, effective_sort_album TEXT NOT NULL, effective_sort_artist TEXT NOT NULL,
            effective_sort_album_artist TEXT NOT NULL, effective_sort_composer TEXT NOT NULL,
            spectral_verdict TEXT, effective_cutoff_hz REAL, resume_position_seconds REAL, album_type TEXT
        );

        CREATE TABLE tag_transactions (
            id TEXT PRIMARY KEY, operation_name TEXT NOT NULL, created_at REAL NOT NULL, file_moves_json TEXT NOT NULL,
            is_restored INTEGER NOT NULL DEFAULT 0, write_policy_at_commit TEXT NOT NULL DEFAULT 'canWriteTags',
            modified_files_on_disk INTEGER NOT NULL DEFAULT 1
        );

        CREATE TABLE tag_snapshots (
            id TEXT PRIMARY KEY, transaction_id TEXT NOT NULL REFERENCES tag_transactions(id) ON DELETE CASCADE,
            track_id TEXT NOT NULL, file_path TEXT NOT NULL, created_at REAL NOT NULL, operation_name TEXT NOT NULL,
            previous_track_json TEXT NOT NULL, raw_tag_backup_path TEXT
        );

        INSERT INTO tracks (
            id, file_path, is_offline, file_size, date_added, date_modified, is_corrupt,
            format, tag_types_json, codec_name, sample_rate, bit_depth, channels, bitrate_kbps, duration_seconds,
            is_lossless, is_hires, artwork_hash, artwork_width, artwork_height, has_front_cover, has_back_cover, has_booklet,
            title, artists_json, album, album_artists_json, genres_json, year, is_compilation, is_gapless,
            composers_json, conductors_json, performers_json, moods_json, styles_json, custom_fields_json,
            rating, play_count, skip_count, is_loved,
            artist_display, album_artist_display, genre_display, composer_display,
            effective_sort_title, effective_sort_album, effective_sort_artist, effective_sort_album_artist, effective_sort_composer
        ) VALUES
        (
            '\(diskWrittenTrackID.uuidString)', '/Music/safe_written.flac', 0, 1000, 1700000000, 1700000000, 0,
            'flac', '["vorbis"]', 'FLAC', 44100, 16, 2, 900, 200.0,
            1, 0, NULL, 0, 0, 0, 0, 0,
            'Written To Disk Title', '["Artist"]', 'Album', '["Artist"]', '["Jazz"]', 2020, 0, 0,
            '[]', '[]', '[]', '[]', '[]', '{}',
            0, 0, 0, 0, 'Artist', 'Artist', 'Jazz', '',
            'Written To Disk Title', 'Album', 'Artist', 'Artist', ''
        ),
        (
            '\(libraryOnlyTrackID.uuidString)', '/Music/lib_only.flac', 0, 1000, 1700000000, 1700000000, 0,
            'flac', '["vorbis"]', 'FLAC', 44100, 16, 2, 900, 200.0,
            1, 0, NULL, 0, 0, 0, 0, 0,
            'Edited Library Only Title', '["Artist"]', 'Album', '["Artist"]', '["Jazz"]', 2020, 0, 0,
            '[]', '[]', '[]', '[]', '[]', '{}',
            0, 0, 0, 0, 'Artist', 'Artist', 'Jazz', '',
            'Edited Library Only Title', 'Album', 'Artist', 'Artist', ''
        );

        INSERT INTO tag_transactions (id, operation_name, created_at, file_moves_json, is_restored, write_policy_at_commit, modified_files_on_disk)
        VALUES
            ('\(txSafeWriteID.uuidString)', 'Safe Disk Write', 1700000100, '[]', 0, 'canWriteTags', 1),
            ('\(txLibraryOnlyID.uuidString)', 'Library Only Edit', 1700000200, '[]', 0, 'neverModifyFiles', 0);

        INSERT INTO tag_snapshots (id, transaction_id, track_id, file_path, created_at, operation_name, previous_track_json, raw_tag_backup_path)
        VALUES
            ('\(UUID().uuidString)', '\(txSafeWriteID.uuidString)', '\(diskWrittenTrackID.uuidString)', '/Music/safe_written.flac', 1700000100, 'Safe Disk Write', '\(prevSafeWriteJSON)', NULL),
            ('\(UUID().uuidString)', '\(txLibraryOnlyID.uuidString)', '\(libraryOnlyTrackID.uuidString)', '/Music/lib_only.flac', 1700000200, 'Library Only Edit', '\(prevLibraryOnlyJSON)', NULL);
        """

        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(h, seedSQL, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "unknown"
            if let errMsg { sqlite3_free(errMsg) }
            sqlite3_close_v2(h)
            XCTFail("Failed to seed v4 DB: \(msg)")
            return
        }
        sqlite3_close_v2(h)

        let db = try LibraryDatabase(url: dbURL)
        defer { Task { await db.close() } }

        let diskWritten = try await fetchTrackOrFail(db, id: diskWrittenTrackID)
        XCTAssertTrue(diskWritten.userEditedFields.isEmpty, "M2: Safe Tag Writing tx (modified_files_on_disk = 1) must NOT pin user_edited_fields")
        XCTAssertFalse(diskWritten.hasLegacyMetadataGuard, "H1: Upgraded Build 4 Safe Tag Writing library must NOT set legacy_metadata_guard on standalone tracks")

        let libraryOnly = try await fetchTrackOrFail(db, id: libraryOnlyTrackID)
        XCTAssertTrue(libraryOnly.userEditedFields.contains(TrackMetadataField.title.rawValue), "Library-only tx (modified_files_on_disk = 0) must still backfill user_edited_fields")
    }

    // MARK: - 9. H1: Legacy Guard Auto-Clears on Matching Rescan & Preserves Differing Read-Only Edits

    func testH1LegacyGuardClearsOnMatchingRescanAndPreservesDifferingReadOnlyEdit() async throws {
        let musicDir = tempDir.appendingPathComponent("H1Music", isDirectory: true)
        try FileManager.default.createDirectory(at: musicDir, withIntermediateDirectories: true)

        let untouchedURL = musicDir.appendingPathComponent("untouched.wav")
        let editedURL = musicDir.appendingPathComponent("edited.wav")
        try writeTaggedWAV(to: untouchedURL, title: "Untouched Original", artist: "Bill Evans", album: "Waltz for Debby", genre: "Jazz", year: 1961)
        try writeTaggedWAV(to: editedURL, title: "Disk Title Before Edit", artist: "Bill Evans", album: "Waltz for Debby", genre: "Jazz", year: 1961)

        let state = try await makeAppState(folderName: "AppData_H1LegacyGuardClear")
        defer { Task { await state.database.close() } }

        let source = LibrarySource(name: "H1 Source", rootPath: musicDir.path, watchEnabled: false)
        try await state.database.upsertSource(source)
        state.sources = [source]
        await state.scanSource(source)

        var untouched = try XCTUnwrap(state.allTracks.first(where: { $0.filePath == untouchedURL.path }))
        var edited = try XCTUnwrap(state.allTracks.first(where: { $0.filePath == editedURL.path }))

        // Simulate Build 4 upgraded state: both tracks have `hasLegacyMetadataGuard = true` and empty `userEditedFields`,
        // where `edited` carries an un-snapshotted Build 4 read-only title edit.
        untouched.hasLegacyMetadataGuard = true
        edited.hasLegacyMetadataGuard = true
        edited.title = "Build 4 Unsnapshotted Read-Only Title"
        try await state.database.upsertTracks([untouched, edited])
        await state.reloadTracksFromDatabase()

        // First rescan: untouched matches disk -> legacy_metadata_guard auto-clears to false;
        // edited differs from disk -> Build 4 read-only title is preserved!
        await state.scanSource(source)
        let untouchedAfterScan1 = try await fetchTrackOrFail(state.database, id: untouched.id)
        let editedAfterScan1 = try await fetchTrackOrFail(state.database, id: edited.id)

        XCTAssertFalse(untouchedAfterScan1.hasLegacyMetadataGuard, "H1: Matching disk tags + cover must automatically clear legacy_metadata_guard")
        XCTAssertEqual(untouchedAfterScan1.title, "Untouched Original")
        XCTAssertEqual(editedAfterScan1.title, "Build 4 Unsnapshotted Read-Only Title", "H1: Differing Build 4 read-only edit must NEVER be lost on rescan")
        XCTAssertTrue(editedAfterScan1.hasLegacyMetadataGuard)

        // Subsequent external retag (e.g. Mp3tag/Picard) on untouched track MUST now update normally!
        try writeTaggedWAV(to: untouchedURL, title: "Retagged Externally In Mp3tag", artist: "Bill Evans", album: "Waltz for Debby", genre: "Post-Bop", year: 1961)
        let futureDate = Date().addingTimeInterval(60)
        try FileManager.default.setAttributes([.modificationDate: futureDate], ofItemAtPath: untouchedURL.path)
        try FileManager.default.setAttributes([.modificationDate: futureDate], ofItemAtPath: editedURL.path)

        await state.scanSource(source)
        let untouchedAfterScan2 = try await fetchTrackOrFail(state.database, id: untouched.id)
        let editedAfterScan2 = try await fetchTrackOrFail(state.database, id: edited.id)

        XCTAssertEqual(untouchedAfterScan2.title, "Retagged Externally In Mp3tag", "Cleared legacy_metadata_guard must allow normal external retag sync")
        XCTAssertEqual(untouchedAfterScan2.genres, ["Post-Bop"])
        XCTAssertEqual(editedAfterScan2.title, "Build 4 Unsnapshotted Read-Only Title", "Differing Build 4 edit must remain protected across future rescans")
    }

    // MARK: - 10. H1: `resyncTracksFromDisk` Updates Standalone & CUE Sub-Tracks + Context Menu Action

    func testH1ResyncTracksFromDiskUpdatesStandaloneAndCueSubTracksAndExposesContextMenuAction() async throws {
        let musicDir = tempDir.appendingPathComponent("H1ResyncCueAndStandalone", isDirectory: true)
        try FileManager.default.createDirectory(at: musicDir, withIntermediateDirectories: true)

        let standaloneURL = musicDir.appendingPathComponent("standalone.wav")
        try writeTaggedWAV(to: standaloneURL, title: "Standalone Disk V1", artist: "Miles Davis", album: "Sketches", genre: "Jazz", year: 1960)

        let cueBackingURL = musicDir.appendingPathComponent("concert.wav")
        try writeTaggedWAV(to: cueBackingURL, title: "WHOLE BACKING FILE TITLE", artist: "Backing Artist", album: "Concert Image", genre: "Classical", year: 1975)

        let cueURL = musicDir.appendingPathComponent("concert.cue")
        let cueV1 = """
        PERFORMER "Keith Jarrett"
        TITLE "The Koln Concert"
        FILE "concert.wav" WAVE
          TRACK 01 AUDIO
            TITLE "Part I"
            PERFORMER "Keith Jarrett"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Part IIa"
            PERFORMER "Keith Jarrett"
            INDEX 01 00:00:02
        """
        try cueV1.write(to: cueURL, atomically: true, encoding: .utf8)

        let state = try await makeAppState(folderName: "AppData_H1Resync")
        defer { Task { await state.database.close() } }

        let source = LibrarySource(name: "Resync Source", rootPath: musicDir.path, watchEnabled: false)
        try await state.database.upsertSource(source)
        state.sources = [source]
        await state.scanSource(source)

        let standalone = try XCTUnwrap(state.allTracks.first(where: { $0.filePath == standaloneURL.path && $0.cueSheetPath == nil }))
        let cueTrack1 = try XCTUnwrap(state.allTracks.first(where: { $0.cueSheetPath != nil && $0.cueTrackNumber == 1 }))
        let cueTrack2 = try XCTUnwrap(state.allTracks.first(where: { $0.cueSheetPath != nil && $0.cueTrackNumber == 2 }))
        let originalCue2Start = cueTrack2.cueStartSeconds

        // Apply library-only edits to both standalone and CUE track 2
        var editedStandalone = standalone
        editedStandalone.title = "My Library-Only Standalone Override"
        var editedCue2 = cueTrack2
        editedCue2.title = "My Library-Only CUE Override"
        _ = await state.commitTagEdits(updatedTracks: [editedStandalone, editedCue2], operationName: "Library Overrides")

        // Verify unified TrackContextMenuDescriptor exposes "Reload Tags from File"
        let menuContext = TrackContextMenuContext.forTracks(
            primary: editedCue2,
            targets: [editedStandalone, editedCue2],
            destination: .allTracks,
            manualPlaylists: [],
            visibleColumnIDs: ["title", "artist"],
            resumeThresholdMinutes: 15
        )
        let menuItems = TrackContextMenuDescriptor.build(context: menuContext)
        let reloadItem = menuItems.first(where: { $0.action == .reloadTagsFromFile })
        XCTAssertNotNil(reloadItem, "Unified right-click Track Context Menu must include Reload Tags from File")
        XCTAssertEqual(reloadItem?.title, "Reload Tags from File")
        XCTAssertEqual(reloadItem?.isEnabled, true)

        // Externally update both the standalone WAV tags AND the `.cue` sheet track 2 title on disk
        try writeTaggedWAV(to: standaloneURL, title: "Standalone Disk V2", artist: "Miles Davis", album: "Sketches", genre: "Modal Jazz", year: 1960)
        let cueV2 = """
        PERFORMER "Keith Jarrett"
        TITLE "The Koln Concert (Remastered)"
        FILE "concert.wav" WAVE
          TRACK 01 AUDIO
            TITLE "Part I"
            PERFORMER "Keith Jarrett"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Part IIa (Updated CUE)"
            PERFORMER "Keith Jarrett"
            INDEX 01 00:00:02
        """
        try cueV2.write(to: cueURL, atomically: true, encoding: .utf8)

        // Explicitly invoke Reload Tags from File (`resyncTracksFromDisk`)
        let ok = await state.resyncTracksFromDisk([standalone.id, cueTrack2.id])
        XCTAssertTrue(ok)

        let syncedStandalone = try await fetchTrackOrFail(state.database, id: standalone.id)
        let syncedCue2 = try await fetchTrackOrFail(state.database, id: cueTrack2.id)
        let untouchedCue1 = try await fetchTrackOrFail(state.database, id: cueTrack1.id)

        XCTAssertEqual(syncedStandalone.title, "Standalone Disk V2")
        XCTAssertEqual(syncedStandalone.genres, ["Modal Jazz"])
        XCTAssertTrue(syncedStandalone.userEditedFields.isEmpty)
        XCTAssertFalse(syncedStandalone.hasLegacyMetadataGuard)

        XCTAssertEqual(syncedCue2.title, "Part IIa (Updated CUE)", "H1: CUE resync MUST read from .cue sheet, NOT backing file title")
        XCTAssertNotEqual(syncedCue2.title, "WHOLE BACKING FILE TITLE")
        XCTAssertEqual(syncedCue2.cueTrackNumber, 2, "CUE track number must remain intact")
        XCTAssertEqual(syncedCue2.cueStartSeconds, originalCue2Start, "CUE start offset must remain intact")
        XCTAssertNotNil(syncedCue2.cueSheetPath)
        XCTAssertTrue(syncedCue2.userEditedFields.isEmpty)
        XCTAssertFalse(syncedCue2.hasLegacyMetadataGuard)
        XCTAssertEqual(untouchedCue1.title, "Part I")
    }

    // MARK: - 11. M1: Clearing & Undoing Lyrics in Library-Only Mode Persists `NULL` in SQLite

    func testM1ClearingAndUndoingLyricsInReadOnlyModePersistsNullAcrossReload() async throws {
        let state = try await makeAppState(folderName: "AppData_M1LyricsClearUndo")
        defer { Task { await state.database.close() } }
        state.preferences.tagWritePolicy = .neverModifyFiles

        let track = Track(
            filePath: tempDir.appendingPathComponent("lyrics_test.flac").path,
            format: .flac,
            title: "Lyrics Track",
            artists: ["Artist"],
            album: "Album"
        )
        try await state.database.upsertTrack(track)
        await state.reloadTracksFromDatabase()

        // 1. Add plain + synced lyrics in read-only mode
        var withLyrics = try await fetchTrackOrFail(state.database, id: track.id)
        withLyrics.lyricsPlain = "Line one\nLine two"
        withLyrics.lyricsSyncedLRC = "[00:01.00]Line one\n[00:05.00]Line two"
        withLyrics.hasLyricsFlag = true
        let addResult = await state.commitTagEdits(updatedTracks: [withLyrics], operationName: "Add Lyrics")
        XCTAssertTrue(addResult)
        let addTx = try XCTUnwrap(state.tagTransactions.first(where: { $0.operationName == "Add Lyrics" }))

        let afterAdd = try await fetchTrackOrFail(state.database, id: track.id)
        XCTAssertEqual(afterAdd.lyricsPlain, "Line one\nLine two")
        XCTAssertEqual(afterAdd.lyricsSyncedLRC, "[00:01.00]Line one\n[00:05.00]Line two")

        // 2. Undo adding lyrics -> MUST persist NULL in SQLite!
        let undone = await state.restoreTagTransaction(addTx)
        XCTAssertTrue(undone)
        let afterUndo = try await fetchTrackOrFail(state.database, id: track.id)
        XCTAssertNil(afterUndo.lyricsPlain, "M1: Undoing lyrics add must clear lyrics_plain to NULL in SQLite")
        XCTAssertNil(afterUndo.lyricsSyncedLRC, "M1: Undoing lyrics add must clear lyrics_synced_lrc to NULL in SQLite")

        // 3. Re-add lyrics, verify lightweight omitted-blob save preserves lyrics, then explicitly clear lyrics -> persists NULL!
        let reAddResult = await state.commitTagEdits(updatedTracks: [withLyrics], operationName: "Re-Add Lyrics")
        XCTAssertTrue(reAddResult)

        // Lightweight list-loaded track omits lyrics blobs (`hasLyricsFlag == true`, plain/synced == nil) -> must preserve SQLite lyrics
        let listLoaded = try await state.database.fetchAllTracks(limit: 10)
        var lightEdit = try XCTUnwrap(listLoaded.first(where: { $0.id == track.id }))
        XCTAssertEqual(lightEdit.hasLyricsFlag, true)
        XCTAssertNil(lightEdit.lyricsPlain)
        lightEdit.title = "Renamed Without Touching Lyrics"
        try await state.database.upsertTrack(lightEdit)
        let afterLightEdit = try await fetchTrackOrFail(state.database, id: track.id)
        XCTAssertEqual(afterLightEdit.lyricsPlain, "Line one\nLine two", "Omitted-blob list upsert must still preserve existing SQLite lyrics")

        // Explicit clear sets plain/synced to nil and hasLyricsFlag to false -> MUST persist NULL across reload!
        var cleared = afterLightEdit
        cleared.lyricsPlain = nil
        cleared.lyricsSyncedLRC = nil
        cleared.hasLyricsFlag = false
        let clearResult = await state.commitTagEdits(updatedTracks: [cleared], operationName: "Clear Lyrics")
        XCTAssertTrue(clearResult)

        await state.reloadTracksFromDatabase()
        let afterClear = try await fetchTrackOrFail(state.database, id: track.id)
        XCTAssertNil(afterClear.lyricsPlain, "M1: Explicitly cleared plain lyrics must persist as NULL across reload")
        XCTAssertNil(afterClear.lyricsSyncedLRC, "M1: Explicitly cleared synced lyrics must persist as NULL across reload")
    }

    // MARK: - 12. M3: Undoing a Build 4 Transaction Preserves Earlier Build 4 Edits Across Rescan

    func testM3UndoingBuild4TransactionPreservesEarlierBuild4EditsAcrossRescan() async throws {
        let appDataDir = tempDir.appendingPathComponent("AppData_M3Build4Undo", isDirectory: true)
        let musicDir = tempDir.appendingPathComponent("M3Music", isDirectory: true)
        try FileManager.default.createDirectory(at: appDataDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: musicDir, withIntermediateDirectories: true)

        let wavURL = musicDir.appendingPathComponent("track_m3.wav")
        try writeTaggedWAV(to: wavURL, title: "Original Disk Title", artist: "Miles Davis", album: "Kind of Blue", genre: "Rock", year: 1959)
        let attrs = try FileManager.default.attributesOfItem(atPath: wavURL.path)
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 1000
        let modTime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 1_700_000_000

        let dbURL = appDataDir.appendingPathComponent("library.sqlite")
        var rawHandle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &rawHandle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        let h = try XCTUnwrap(rawHandle)

        let sourceID = UUID()
        let trackID = UUID()
        let tx1ID = UUID()
        let tx2ID = UUID()

        // Encode genuine pre-v5 snapshots (WITHOUT `userEditedFields` or `hasLegacyMetadataGuard` keys!)
        func encodeLegacyTrackJSON(_ track: Track) throws -> String {
            let data = try JSONEncoder().encode(track)
            var dict = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            dict.removeValue(forKey: "userEditedFields")
            dict.removeValue(forKey: "hasLegacyMetadataGuard")
            let stripped = try JSONSerialization.data(withJSONObject: dict)
            return String(data: stripped, encoding: .utf8)!.replacingOccurrences(of: "'", with: "''")
        }

        let tx1Prev = Track(
            id: trackID,
            sourceID: sourceID,
            filePath: wavURL.path,
            fileSize: fileSize,
            dateModified: Date(timeIntervalSince1970: modTime),
            format: .wav,
            title: "Original Disk Title",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            genres: ["Rock"],
            year: 1959
        )
        var tx2Prev = tx1Prev
        tx2Prev.title = "Build 4 Tx1 Custom Title"

        let tx1PrevJSON = try encodeLegacyTrackJSON(tx1Prev)
        let tx2PrevJSON = try encodeLegacyTrackJSON(tx2Prev)
        let escapedWavPath = wavURL.path.replacingOccurrences(of: "'", with: "''")
        let escapedMusicDir = musicDir.path.replacingOccurrences(of: "'", with: "''")

        let v4SQL = """
        PRAGMA journal_mode = WAL;
        CREATE TABLE schema_version (version INTEGER PRIMARY KEY, applied_at REAL NOT NULL);
        INSERT INTO schema_version(version, applied_at) VALUES (4, 1700000000);

        CREATE TABLE sources (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            root_path TEXT NOT NULL UNIQUE,
            volume_uuid TEXT,
            volume_name TEXT,
            is_external INTEGER NOT NULL DEFAULT 0,
            is_network INTEGER NOT NULL DEFAULT 0,
            is_online INTEGER NOT NULL DEFAULT 1,
            management_mode TEXT NOT NULL DEFAULT 'reference',
            managed_pattern TEXT NOT NULL DEFAULT '',
            filter_json TEXT NOT NULL DEFAULT '{}',
            watch_enabled INTEGER NOT NULL DEFAULT 1,
            is_inbox INTEGER NOT NULL DEFAULT 0,
            last_scan_date REAL,
            bookmark_data BLOB
        );

        INSERT INTO sources (id, name, root_path, watch_enabled, is_online, management_mode, managed_pattern, filter_json)
        VALUES ('\(sourceID.uuidString)', 'M3 Source', '\(escapedMusicDir)', 0, 1, 'reference', '', '{}');

        CREATE TABLE tracks (
            id TEXT PRIMARY KEY, source_id TEXT, file_path TEXT NOT NULL, volume_uuid TEXT, relative_path TEXT,
            is_offline INTEGER NOT NULL DEFAULT 0, file_size INTEGER NOT NULL DEFAULT 0, file_hash TEXT, audio_fingerprint TEXT,
            date_added REAL NOT NULL, date_modified REAL NOT NULL, is_corrupt INTEGER NOT NULL DEFAULT 0, corruption_reason TEXT,
            format TEXT NOT NULL, tag_types_json TEXT NOT NULL, codec_name TEXT NOT NULL,
            sample_rate INTEGER NOT NULL DEFAULT 44100, bit_depth INTEGER NOT NULL DEFAULT 16, channels INTEGER NOT NULL DEFAULT 2,
            bitrate_kbps INTEGER NOT NULL DEFAULT 0, duration_seconds REAL NOT NULL DEFAULT 0,
            is_lossless INTEGER NOT NULL DEFAULT 0, is_hires INTEGER NOT NULL DEFAULT 0,
            cue_sheet_path TEXT, cue_track_number INTEGER, cue_start_seconds REAL, cue_end_seconds REAL,
            replaygain_track_db REAL, replaygain_track_peak REAL, replaygain_album_db REAL, replaygain_album_peak REAL,
            dynamic_range_dr INTEGER, peak_to_loudness_ratio REAL, waveform_blob BLOB,
            artwork_hash TEXT, artwork_width INTEGER NOT NULL DEFAULT 0, artwork_height INTEGER NOT NULL DEFAULT 0,
            has_front_cover INTEGER NOT NULL DEFAULT 0, has_back_cover INTEGER NOT NULL DEFAULT 0, has_booklet INTEGER NOT NULL DEFAULT 0,
            lyrics_plain TEXT, lyrics_synced_lrc TEXT,
            title TEXT NOT NULL, artists_json TEXT NOT NULL, album TEXT NOT NULL, album_artists_json TEXT NOT NULL, genres_json TEXT NOT NULL,
            track_number INTEGER, track_total INTEGER, disc_number INTEGER, disc_total INTEGER, year INTEGER, original_year INTEGER,
            release_date TEXT, comment TEXT, grouping TEXT, copyright TEXT, isrc TEXT, barcode TEXT, catalog_number TEXT, record_label TEXT,
            bpm INTEGER, musical_key TEXT, is_compilation INTEGER NOT NULL DEFAULT 0, is_gapless INTEGER NOT NULL DEFAULT 0,
            sort_title TEXT, sort_artist TEXT, sort_album TEXT, sort_album_artist TEXT, sort_composer TEXT,
            composers_json TEXT NOT NULL, work TEXT, movement TEXT, movement_number INTEGER, movement_total INTEGER,
            conductors_json TEXT NOT NULL, performers_json TEXT NOT NULL, orchestra TEXT,
            moods_json TEXT NOT NULL, styles_json TEXT NOT NULL, custom_fields_json TEXT NOT NULL,
            mb_track_id TEXT, mb_recording_id TEXT, mb_release_id TEXT, mb_artist_id TEXT, discogs_release_id TEXT,
            rating INTEGER NOT NULL DEFAULT 0, play_count INTEGER NOT NULL DEFAULT 0, skip_count INTEGER NOT NULL DEFAULT 0,
            last_played REAL, is_loved INTEGER NOT NULL DEFAULT 0,
            artist_display TEXT NOT NULL, album_artist_display TEXT NOT NULL, genre_display TEXT NOT NULL, composer_display TEXT NOT NULL,
            effective_sort_title TEXT NOT NULL, effective_sort_album TEXT NOT NULL, effective_sort_artist TEXT NOT NULL,
            effective_sort_album_artist TEXT NOT NULL, effective_sort_composer TEXT NOT NULL,
            spectral_verdict TEXT, effective_cutoff_hz REAL, resume_position_seconds REAL, album_type TEXT
        );

        CREATE TABLE tag_transactions (
            id TEXT PRIMARY KEY, operation_name TEXT NOT NULL, created_at REAL NOT NULL, file_moves_json TEXT NOT NULL,
            is_restored INTEGER NOT NULL DEFAULT 0, write_policy_at_commit TEXT NOT NULL DEFAULT 'neverModifyFiles',
            modified_files_on_disk INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE tag_snapshots (
            id TEXT PRIMARY KEY, transaction_id TEXT NOT NULL REFERENCES tag_transactions(id) ON DELETE CASCADE,
            track_id TEXT NOT NULL, file_path TEXT NOT NULL, created_at REAL NOT NULL, operation_name TEXT NOT NULL,
            previous_track_json TEXT NOT NULL, raw_tag_backup_path TEXT
        );

        INSERT INTO tracks (
            id, source_id, file_path, is_offline, file_size, date_added, date_modified, is_corrupt,
            format, tag_types_json, codec_name, sample_rate, bit_depth, channels, bitrate_kbps, duration_seconds,
            is_lossless, is_hires, artwork_hash, artwork_width, artwork_height, has_front_cover, has_back_cover, has_booklet,
            title, artists_json, album, album_artists_json, genres_json, year, is_compilation, is_gapless,
            composers_json, conductors_json, performers_json, moods_json, styles_json, custom_fields_json,
            rating, play_count, skip_count, is_loved,
            artist_display, album_artist_display, genre_display, composer_display,
            effective_sort_title, effective_sort_album, effective_sort_artist, effective_sort_album_artist, effective_sort_composer
        ) VALUES (
            '\(trackID.uuidString)', '\(sourceID.uuidString)', '\(escapedWavPath)', 0, \(fileSize), 1700000000, \(modTime), 0,
            'wav', '["riff"]', 'WAV', 44100, 16, 2, 1411, 0.1,
            1, 0, NULL, 0, 0, 0, 0, 0,
            'Build 4 Tx1 Custom Title', '["Miles Davis"]', 'Kind of Blue', '["Miles Davis"]', '["Ambient"]', 1959, 0, 0,
            '[]', '[]', '[]', '[]', '[]', '{}',
            0, 0, 0, 0, 'Miles Davis', 'Miles Davis', 'Ambient', '',
            'Build 4 Tx1 Custom Title', 'Kind of Blue', 'Miles Davis', 'Miles Davis', ''
        );

        INSERT INTO tag_transactions (id, operation_name, created_at, file_moves_json, is_restored, write_policy_at_commit, modified_files_on_disk)
        VALUES
            ('\(tx1ID.uuidString)', 'Build 4 Edit Title', 1700000100, '[]', 0, 'neverModifyFiles', 0),
            ('\(tx2ID.uuidString)', 'Build 4 Edit Genre', 1700000200, '[]', 0, 'neverModifyFiles', 0);

        INSERT INTO tag_snapshots (id, transaction_id, track_id, file_path, created_at, operation_name, previous_track_json, raw_tag_backup_path)
        VALUES
            ('\(UUID().uuidString)', '\(tx1ID.uuidString)', '\(trackID.uuidString)', '\(escapedWavPath)', 1700000100, 'Build 4 Edit Title', '\(tx1PrevJSON)', NULL),
            ('\(UUID().uuidString)', '\(tx2ID.uuidString)', '\(trackID.uuidString)', '\(escapedWavPath)', 1700000200, 'Build 4 Edit Genre', '\(tx2PrevJSON)', NULL);
        """

        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(h, v4SQL, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "unknown"
            if let errMsg { sqlite3_free(errMsg) }
            sqlite3_close_v2(h)
            XCTFail("Failed to seed M3 v4 DB: \(msg)")
            return
        }
        sqlite3_close_v2(h)

        // Open upgraded DB via AppState
        let state = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        defer { Task { await state.database.close() } }

        let beforeUndo = try await fetchTrackOrFail(state.database, id: trackID)
        XCTAssertTrue(beforeUndo.userEditedFields.contains(TrackMetadataField.title.rawValue))
        XCTAssertTrue(beforeUndo.userEditedFields.contains(TrackMetadataField.genre.rawValue))

        // Undo tx2 (Genre) — must NOT wipe protection for tx1 (Title)!
        let tx2 = try XCTUnwrap(state.tagTransactions.first(where: { $0.id == tx2ID }))
        let restored = await state.restoreTagTransaction(tx2)
        XCTAssertTrue(restored)

        let afterUndo = try await fetchTrackOrFail(state.database, id: trackID)
        XCTAssertEqual(afterUndo.title, "Build 4 Tx1 Custom Title")
        XCTAssertEqual(afterUndo.genres, ["Rock"])
        XCTAssertTrue(afterUndo.userEditedFields.contains(TrackMetadataField.title.rawValue), "M3: Undoing tx2 (Genre) must preserve title in userEditedFields")
        XCTAssertFalse(afterUndo.userEditedFields.contains(TrackMetadataField.genre.rawValue), "M3: Reverted genre field should be removed from userEditedFields")

        // Touch file on disk & rescan -> Title from tx1 MUST still be preserved while Genre stays reverted!
        let touchedDate = Date().addingTimeInterval(90)
        try FileManager.default.setAttributes([.modificationDate: touchedDate], ofItemAtPath: wavURL.path)
        let source = try XCTUnwrap(state.sources.first(where: { $0.id == sourceID }))
        await state.scanSource(source)

        let afterRescan = try await fetchTrackOrFail(state.database, id: trackID)
        XCTAssertEqual(afterRescan.title, "Build 4 Tx1 Custom Title", "M3: Title from Build 4 tx1 MUST survive touch + rescan after undoing tx2")
        XCTAssertEqual(afterRescan.genres, ["Rock"], "Genre reverted by tx2 undo must remain Rock")
    }
}
