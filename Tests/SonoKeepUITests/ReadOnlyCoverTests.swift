import AppKit
import CoreGraphics
import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

@MainActor
final class ReadOnlyCoverTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepReadOnlyCoverTests-\(UUID().uuidString)", isDirectory: true)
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

    private func writeMinimalWAV(
        to url: URL,
        title: String,
        artist: String,
        album: String,
        albumArtist: String? = nil,
        trackNumber: Int? = 1
    ) throws {
        let sampleRate = 44_100
        let channels = 2
        let bitDepth = 16
        let frameCount = 4_410
        let blockAlign = channels * (bitDepth / 8)
        let dataSize = frameCount * blockAlign

        var wav = Data()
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

        let resolvedAlbumArtist = albumArtist ?? (album.isEmpty ? "" : artist)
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
            genres: ["Jazz"],
            trackNumber: trackNumber,
            discNumber: 1,
            year: 1959
        )
        let tagged = try MetadataIO.serializeUpdatedFile(
            originalData: wav,
            fileExtension: "wav",
            track: track,
            artworks: []
        )
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try tagged.write(to: url, options: .atomic)
    }

    private func fileFingerprint(at url: URL) throws -> (bytes: Data, sha256: String, mtime: Date) {
        let bytes = try Data(contentsOf: url)
        let sha = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let values = try url.resourceValues(forKeys: [.contentModificationDateKey])
        let mtime = try XCTUnwrap(values.contentModificationDate)
        return (bytes, sha, mtime)
    }

    private final class StubHTTPClient: HTTPClientProtocol, @unchecked Sendable {
        let handler: @Sendable (URLRequest) async throws -> HTTPResponse
        init(handler: @escaping @Sendable (URLRequest) async throws -> HTTPResponse) {
            self.handler = handler
        }
        func send(_ request: URLRequest) async throws -> HTTPResponse {
            try await handler(request)
        }
    }

    // MARK: - Tests

    func testReadOnlyCoverApplySucceedsAndLeavesAudioFilesByteAndMtimeUnchanged() async throws {
        let albumDir = tempDir.appendingPathComponent("KindOfBlue", isDirectory: true)
        let f1 = albumDir.appendingPathComponent("01_SoWhat.wav")
        let f2 = albumDir.appendingPathComponent("02_FreddieFreeloader.wav")
        try writeMinimalWAV(to: f1, title: "So What", artist: "Miles Davis", album: "Kind of Blue", trackNumber: 1)
        try writeMinimalWAV(to: f2, title: "Freddie Freeloader", artist: "Miles Davis", album: "Kind of Blue", trackNumber: 2)

        // Pin modification date to an earlier timestamp so any write/touch would visibly change mtime.
        let pinnedDate = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: pinnedDate], ofItemAtPath: f1.path)
        try FileManager.default.setAttributes([.modificationDate: pinnedDate], ofItemAtPath: f2.path)

        let before1 = try fileFingerprint(at: f1)
        let before2 = try fileFingerprint(at: f2)

        let state = AppState(appDataDirectory: tempDir.appendingPathComponent("AppData"), inMemory: true)
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = .neverModifyFiles

        let t1 = Track(filePath: f1.path, format: .wav, title: "So What", artists: ["Miles Davis"], album: "Kind of Blue", albumArtists: ["Miles Davis"], trackNumber: 1, discNumber: 1)
        let t2 = Track(filePath: f2.path, format: .wav, title: "Freddie Freeloader", artists: ["Miles Davis"], album: "Kind of Blue", albumArtists: ["Miles Davis"], trackNumber: 2, discNumber: 1)
        try await state.database.upsertTracks([t1, t2])
        await state.reloadTracksFromDatabase()

        let pngData = try makeSolidPNG(width: 1000, height: 1000, r: 22, g: 88, b: 190)
        let info = try XCTUnwrap(ArtworkManager.inspectImage(pngData))
        let candidate = CoverMatchCandidate(
            id: "caa-kob-1000",
            source: .coverArtArchive,
            albumTitle: "Kind of Blue",
            artistName: "Miles Davis",
            year: 1959,
            releaseMBID: "mbid-kob-1",
            width: info.width,
            height: info.height,
            mimeType: info.mimeType,
            imageData: pngData,
            sha256: info.sha256
        )

        let revBefore = state.artworkCacheRevision
        // Even if caller passes embedIntoFiles: true, read-only policy MUST NEVER modify files on disk.
        let tx = await state.applyCoverCandidate(
            candidate,
            scope: .album(album: "Kind of Blue", albumArtist: "Miles Davis"),
            embedIntoFiles: true
        )

        let transaction = try XCTUnwrap(tx, "Read-only cover apply must succeed under .neverModifyFiles")
        XCTAssertFalse(transaction.modifiedFilesOnDisk)
        XCTAssertEqual(transaction.writePolicyAtCommit, .neverModifyFiles)
        XCTAssertGreaterThan(state.artworkCacheRevision, revBefore, "Artwork cache revision must increment on cover apply")

        // Verify in-memory state, album summary, SQLite track, and artwork_cache
        XCTAssertEqual(state.tracksByID[t1.id]?.artworkHash, info.sha256)
        XCTAssertEqual(state.tracksByID[t2.id]?.artworkHash, info.sha256)
        XCTAssertEqual(state.tracksByID[t1.id]?.artworkWidth, 1000)
        XCTAssertEqual(state.tracksByID[t1.id]?.artworkHeight, 1000)
        XCTAssertEqual(state.tracksByID[t1.id]?.hasFrontCover, true)
        XCTAssertEqual(state.albums.first?.artworkHash, info.sha256)

        let dbTrack1 = try await state.database.fetchTrack(id: t1.id)
        XCTAssertEqual(dbTrack1?.artworkHash, info.sha256)
        let cachedArt = try await state.database.fetchArtwork(hash: info.sha256)
        XCTAssertEqual(cachedArt?.data, pngData)
        XCTAssertEqual(state.artworkCache.cachedRawData(hash: info.sha256), pngData)

        // Verify honest read-only toast with Undo action
        XCTAssertEqual(state.toast?.detail, CoverArtWorkflowNotice.readOnlySaved)
        XCTAssertEqual(state.toast?.actionTitle, "Undo")

        // CRITICAL: Verify both audio files on disk are 100% unchanged (bytes, SHA-256, and mtime)
        let after1 = try fileFingerprint(at: f1)
        let after2 = try fileFingerprint(at: f2)
        XCTAssertEqual(after1.bytes, before1.bytes)
        XCTAssertEqual(after1.sha256, before1.sha256)
        XCTAssertEqual(after1.mtime, before1.mtime)
        XCTAssertEqual(after2.bytes, before2.bytes)
        XCTAssertEqual(after2.sha256, before2.sha256)
        XCTAssertEqual(after2.mtime, before2.mtime)
    }

    func testCandidatePreviewSelectsAndAppliesWithoutAutoOverwritingUnreviewedMatches() async throws {
        let cover1Data = try makeSolidPNG(width: 1000, height: 1000, r: 200, g: 40, b: 40)
        let cover2Data = try makeSolidPNG(width: 600, height: 600, r: 40, g: 180, b: 90)
        let info1 = try XCTUnwrap(ArtworkManager.inspectImage(cover1Data))
        let info2 = try XCTUnwrap(ArtworkManager.inspectImage(cover2Data))

        let mockHTTP = StubHTTPClient { request in
            let urlStr = request.url?.absoluteString ?? ""
            if urlStr.contains("musicbrainz.org/ws/2/release") {
                let json = """
                {
                  "releases": [
                    {
                      "id": "rel-1",
                      "title": "Blue Train",
                      "score": 100,
                      "date": "1958-01-01",
                      "country": "US",
                      "artist-credit": [{ "name": "John Coltrane", "artist": { "id": "a1", "name": "John Coltrane" } }]
                    },
                    {
                      "id": "rel-2",
                      "title": "Blue Train (Deluxe)",
                      "score": 92,
                      "date": "2003-01-01",
                      "country": "JP",
                      "artist-credit": [{ "name": "John Coltrane", "artist": { "id": "a1", "name": "John Coltrane" } }]
                    }
                  ]
                }
                """
                return HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/json"], data: Data(json.utf8), url: request.url)
            } else if urlStr.hasSuffix("rel-1/1200.png") {
                return HTTPResponse(statusCode: 200, headers: ["Content-Type": "image/png"], data: cover1Data, url: request.url)
            } else if urlStr.hasSuffix("rel-2/1200.png") {
                return HTTPResponse(statusCode: 200, headers: ["Content-Type": "image/png"], data: cover2Data, url: request.url)
            } else if urlStr.contains("coverartarchive.org/release/rel-1") {
                let json = """
                {
                  "release": "https://musicbrainz.org/release/rel-1",
                  "images": [{
                    "id": "img-1",
                    "front": true,
                    "back": false,
                    "types": ["Front"],
                    "image": "https://coverartarchive.org/release/rel-1/full.png",
                    "thumbnails": { "1200": "https://coverartarchive.org/release/rel-1/1200.png" }
                  }]
                }
                """
                return HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/json"], data: Data(json.utf8), url: request.url)
            } else if urlStr.contains("coverartarchive.org/release/rel-2") {
                let json = """
                {
                  "release": "https://musicbrainz.org/release/rel-2",
                  "images": [{
                    "id": "img-2",
                    "front": true,
                    "back": false,
                    "types": ["Front"],
                    "image": "https://coverartarchive.org/release/rel-2/full.png",
                    "thumbnails": { "1200": "https://coverartarchive.org/release/rel-2/1200.png" }
                  }]
                }
                """
                return HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/json"], data: Data(json.utf8), url: request.url)
            }
            return HTTPResponse(statusCode: 404, headers: [:], data: Data(), url: request.url)
        }

        let state = AppState(appDataDirectory: tempDir.appendingPathComponent("PreviewAppData"), inMemory: true, httpClient: mockHTTP)
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = .neverModifyFiles

        let track = Track(
            filePath: tempDir.appendingPathComponent("01_BlueTrain.flac").path,
            format: .flac,
            title: "Blue Train",
            artists: ["John Coltrane"],
            album: "Blue Train",
            albumArtists: ["John Coltrane"],
            trackNumber: 1,
            discNumber: 1
        )
        try await state.database.upsertTracks([track])
        await state.reloadTracksFromDatabase()

        let request = CoverLookupRequest(
            scope: .album(album: "Blue Train", albumArtist: "John Coltrane"),
            displayTitle: "Blue Train",
            displayArtist: "John Coltrane",
            searchAlbum: "Blue Train",
            searchArtist: "John Coltrane",
            targetTrackCount: 1
        )
        let mb = MusicBrainzClient(httpClient: mockHTTP, minRequestInterval: 0)
        let caa = CoverArtArchiveClient(httpClient: mockHTTP)
        let model = CoverMatchPreviewModel(requests: [request], musicBrainzClient: mb, coverArtClient: caa)

        // 1. Search populates candidates for user review, NEVER auto-applies
        await model.searchOnlineCandidates()
        XCTAssertEqual(model.candidates.count, 2)
        guard model.candidates.count == 2 else { return }
        XCTAssertEqual(model.candidates[0].dimensionsLabel, "1000 × 1000")
        XCTAssertEqual(model.candidates[0].source, .coverArtArchive)
        XCTAssertEqual(model.candidates[0].sha256, info1.sha256)
        XCTAssertEqual(model.candidates[1].dimensionsLabel, "600 × 600")
        XCTAssertEqual(model.candidates[1].sha256, info2.sha256)
        XCTAssertNil(state.tracksByID[track.id]?.artworkHash, "Searching MUST NOT auto-overwrite tracks before confirmation")

        // 2. Selecting candidate #2 in preview STILL does not mutate tracks until applied
        model.selectedCandidateID = model.candidates[1].id
        XCTAssertNil(state.tracksByID[track.id]?.artworkHash, "Selecting a candidate MUST NOT mutate tracks before explicit apply")

        // 3. Explicit confirmation applies ONLY the chosen candidate (#2)
        let applied = await model.applySelectedCandidate(using: state)
        XCTAssertTrue(applied)
        XCTAssertEqual(state.tracksByID[track.id]?.artworkHash, info2.sha256)
        XCTAssertEqual(state.tracksByID[track.id]?.artworkWidth, 600)
        XCTAssertEqual(state.tracksByID[track.id]?.artworkHeight, 600)

        // 4. Local image preview also requires explicit confirmation before applying
        let localURL = tempDir.appendingPathComponent("custom_cover.png")
        let localData = try makeSolidPNG(width: 800, height: 800, r: 10, g: 10, b: 10)
        let localInfo = try XCTUnwrap(ArtworkManager.inspectImage(localData))
        try localData.write(to: localURL)

        let added = model.addLocalImage(url: localURL)
        XCTAssertTrue(added)
        XCTAssertEqual(model.selectedCandidate?.source, .localFile)
        XCTAssertEqual(model.selectedCandidate?.dimensionsLabel, "800 × 800")
        XCTAssertEqual(state.tracksByID[track.id]?.artworkHash, info2.sha256, "Adding local image for preview must not auto-apply")

        let appliedLocal = await model.applySelectedCandidate(using: state)
        XCTAssertTrue(appliedLocal)
        XCTAssertEqual(state.tracksByID[track.id]?.artworkHash, localInfo.sha256)
        XCTAssertEqual(state.tracksByID[track.id]?.artworkWidth, 800)
    }

    func testEmptyAlbumSinglesNeverShareOrInheritAnotherSinglesCover() async throws {
        let singlesDir = tempDir.appendingPathComponent("Singles", isDirectory: true)
        try FileManager.default.createDirectory(at: singlesDir, withIntermediateDirectories: true)

        let s1 = Track(
            filePath: singlesDir.appendingPathComponent("loose_single_1.flac").path,
            format: .flac,
            title: "Loose Track One",
            artists: ["Indie Artist"],
            album: "",
            albumArtists: []
        )
        let s2 = Track(
            filePath: singlesDir.appendingPathComponent("loose_single_2.flac").path,
            format: .flac,
            title: "Loose Track Two",
            artists: ["Indie Artist"],
            album: "   ",
            albumArtists: []
        )
        let albumA1 = Track(
            filePath: tempDir.appendingPathComponent("AlbumA/01.flac").path,
            format: .flac,
            title: "Track 1",
            artists: ["Indie Artist"],
            album: "Real Album",
            albumArtists: ["Indie Artist"]
        )
        let albumA2 = Track(
            filePath: tempDir.appendingPathComponent("AlbumA/02.flac").path,
            format: .flac,
            title: "Track 2",
            artists: ["Indie Artist"],
            album: "Real Album",
            albumArtists: ["Indie Artist"]
        )

        let all = [s1, s2, albumA1, albumA2]

        // 1. Empty or whitespace-only album scope NEVER matches any tracks
        XCTAssertEqual(CoverTargetResolver.resolveTrackIDs(for: .album(album: "", albumArtist: ""), in: all), [])
        XCTAssertEqual(CoverTargetResolver.resolveTrackIDs(for: .album(album: "", albumArtist: "Indie Artist"), in: all), [])
        XCTAssertEqual(CoverTargetResolver.resolveTrackIDs(for: .album(album: "   ", albumArtist: "Indie Artist"), in: all), [])

        // 2. Real album scope matches ONLY the real album's tracks
        XCTAssertEqual(
            Set(CoverTargetResolver.resolveTrackIDs(for: .album(album: "Real Album", albumArtist: "Indie Artist"), in: all)),
            Set([albumA1.id, albumA2.id])
        )

        // 3. Grouping tracks into lookup requests keeps empty-album singles isolated from each other
        let requests = CoverTargetResolver.buildLookupRequests(for: all)
        XCTAssertEqual(requests.count, 3, "Expected 1 request for Real Album + 2 isolated requests for the 2 empty-album singles")
        let singleRequests = requests.filter {
            if case .tracks(let ids) = $0.scope { return ids.count == 1 }
            return false
        }
        XCTAssertEqual(singleRequests.count, 2)

        // 4. Applying cover to single 1 MUST NOT leak to single 2
        let state = AppState(appDataDirectory: tempDir.appendingPathComponent("SinglesAppData"), inMemory: true)
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = .neverModifyFiles
        try await state.database.upsertTracks(all)
        await state.reloadTracksFromDatabase()

        let coverData = try makeSolidPNG(width: 500, height: 500, r: 120, g: 50, b: 200)
        let info = try XCTUnwrap(ArtworkManager.inspectImage(coverData))
        let candidate = CoverMatchCandidate(
            id: "single-1-cover",
            source: .localFile,
            albumTitle: "",
            artistName: "Indie Artist",
            width: info.width,
            height: info.height,
            mimeType: info.mimeType,
            imageData: coverData,
            sha256: info.sha256
        )

        let tx = await state.applyCoverCandidate(candidate, scope: .tracks([s1.id]))
        XCTAssertNotNil(tx)
        XCTAssertEqual(state.tracksByID[s1.id]?.artworkHash, info.sha256)
        XCTAssertNil(state.tracksByID[s2.id]?.artworkHash, "Untagged single #2 must NEVER inherit single #1's cover")
        XCTAssertNil(state.tracksByID[albumA1.id]?.artworkHash)

        // 5. LibraryHealthScanner sibling donor finder MUST NOT copy single #1's cover onto empty-album single #2 in the same folder
        let updatedTracks = state.allTracks
        let report = LibraryHealthScanner.scan(
            tracks: updatedTracks,
            options: HealthScanOptions(checkDiskIntegrity: false, checkFileExistence: false)
        )
        let siblingIssues = report.issues.filter { $0.kind == .missingArtwork && $0.metadata["strategy"] == "copySibling" }
        for issue in siblingIssues {
            XCTAssertFalse(issue.trackIDs.contains(s2.id), "Empty-album single must not be matched with another single's sibling artwork")
            let donorMap = LibraryHealthScanner.findSiblingArtworkCandidates(for: issue, tracks: updatedTracks)
            XCTAssertNil(donorMap[s2.id], "Empty-album single must never receive a sibling donor from the same folder")
        }
    }

    func testReadOnlyCoverUndoRestoresExactPreviousArtworkHashAndRefreshesCaches() async throws {
        let dir = tempDir.appendingPathComponent("UndoAlbum", isDirectory: true)
        let f1 = dir.appendingPathComponent("01.wav")
        let f2 = dir.appendingPathComponent("02.wav")
        try writeMinimalWAV(to: f1, title: "Track 1", artist: "Artist", album: "Undo Test", trackNumber: 1)
        try writeMinimalWAV(to: f2, title: "Track 2", artist: "Artist", album: "Undo Test", trackNumber: 2)
        let pinnedDate = Date(timeIntervalSince1970: 1_700_000_123)
        try FileManager.default.setAttributes([.modificationDate: pinnedDate], ofItemAtPath: f1.path)
        try FileManager.default.setAttributes([.modificationDate: pinnedDate], ofItemAtPath: f2.path)
        let before1 = try fileFingerprint(at: f1)
        let before2 = try fileFingerprint(at: f2)

        let state = AppState(appDataDirectory: tempDir.appendingPathComponent("UndoAppData"), inMemory: true)
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = .neverModifyFiles

        let undoManager = UndoManager()
        state.undoManager = undoManager

        let oldCoverData = try makeSolidPNG(width: 300, height: 300, r: 90, g: 90, b: 90)
        let oldInfo = try XCTUnwrap(ArtworkManager.inspectImage(oldCoverData))
        try await state.database.saveArtwork(
            hash: oldInfo.sha256,
            mimeType: oldInfo.mimeType,
            width: oldInfo.width,
            height: oldInfo.height,
            data: oldCoverData
        )
        state.artworkCache.store(hash: oldInfo.sha256, data: oldCoverData)

        // Track 1 has NO cover; Track 2 has an existing low-res cover (oldInfo.sha256).
        let t1 = Track(filePath: f1.path, format: .wav, title: "Track 1", artists: ["Artist"], album: "Undo Test", albumArtists: ["Artist"], trackNumber: 1)
        let t2 = Track(
            filePath: f2.path,
            format: .wav,
            artworkHash: oldInfo.sha256,
            artworkWidth: 300,
            artworkHeight: 300,
            hasFrontCover: true,
            title: "Track 2",
            artists: ["Artist"],
            album: "Undo Test",
            albumArtists: ["Artist"],
            trackNumber: 2
        )
        try await state.database.upsertTracks([t1, t2])
        await state.reloadTracksFromDatabase()

        let newCoverData = try makeSolidPNG(width: 1000, height: 1000, r: 10, g: 140, b: 220)
        let newInfo = try XCTUnwrap(ArtworkManager.inspectImage(newCoverData))
        let candidate = CoverMatchCandidate(
            id: "new-1000",
            source: .coverArtArchive,
            albumTitle: "Undo Test",
            artistName: "Artist",
            width: newInfo.width,
            height: newInfo.height,
            mimeType: newInfo.mimeType,
            imageData: newCoverData,
            sha256: newInfo.sha256
        )

        // Apply new cover
        let appliedTx = await state.applyCoverCandidate(
            candidate,
            scope: .album(album: "Undo Test", albumArtist: "Artist")
        )
        let tx = try XCTUnwrap(appliedTx)
        XCTAssertEqual(state.tracksByID[t1.id]?.artworkHash, newInfo.sha256)
        XCTAssertEqual(state.tracksByID[t2.id]?.artworkHash, newInfo.sha256)
        XCTAssertEqual(state.toast?.actionTitle, "Undo")

        // Warm thumbnail cache for newInfo so we can verify invalidation on undo
        let thumbBeforeUndo = await state.artworkCache.loadThumbnail(
            hash: newInfo.sha256,
            maxPixelSize: 192,
            database: state.database
        )
        XCTAssertNotNil(thumbBeforeUndo)
        let revBeforeUndo = state.artworkCacheRevision

        // Trigger Undo via toast action
        state.triggerToastAction()
        // Wait for async restore triggered by toast button
        for _ in 0..<50 where state.tracksByID[t1.id]?.artworkHash != nil {
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        XCTAssertNil(state.tracksByID[t1.id]?.artworkHash, "Track 1 must revert to nil artworkHash")
        XCTAssertEqual(state.tracksByID[t1.id]?.hasFrontCover, false)
        XCTAssertEqual(state.tracksByID[t1.id]?.artworkWidth, 0)

        XCTAssertEqual(state.tracksByID[t2.id]?.artworkHash, oldInfo.sha256, "Track 2 must revert to exact previous artworkHash")
        XCTAssertEqual(state.tracksByID[t2.id]?.hasFrontCover, true)
        XCTAssertEqual(state.tracksByID[t2.id]?.artworkWidth, 300)

        // Verify SQLite matches
        let db1 = try await state.database.fetchTrack(id: t1.id)
        let db2 = try await state.database.fetchTrack(id: t2.id)
        XCTAssertNil(db1?.artworkHash)
        XCTAssertEqual(db2?.artworkHash, oldInfo.sha256)

        // Verify cache invalidation occurred
        XCTAssertGreaterThan(state.artworkCacheRevision, revBeforeUndo)
        XCTAssertNil(state.artworkCache.cachedThumbnail(hash: newInfo.sha256, maxPixelSize: 192))

        // Verify transaction marked restored
        XCTAssertEqual(state.tagTransactions.first(where: { $0.id == tx.id })?.isRestored, true)

        // Verify Edit -> UndoManager roundtrip as well
        let appliedTx2 = await state.applyCoverCandidate(
            candidate,
            scope: .album(album: "Undo Test", albumArtist: "Artist")
        )
        let tx2 = try XCTUnwrap(appliedTx2)
        XCTAssertEqual(state.tracksByID[t1.id]?.artworkHash, newInfo.sha256)
        XCTAssertTrue(undoManager.canUndo)
        undoManager.undo()
        for _ in 0..<50 where state.tracksByID[t1.id]?.artworkHash != nil {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNil(state.tracksByID[t1.id]?.artworkHash)
        XCTAssertEqual(state.tracksByID[t2.id]?.artworkHash, oldInfo.sha256)
        XCTAssertEqual(state.tagTransactions.first(where: { $0.id == tx2.id })?.isRestored, true)

        // Verify audio files on disk were NEVER touched across applies AND undos
        let after1 = try fileFingerprint(at: f1)
        let after2 = try fileFingerprint(at: f2)
        XCTAssertEqual(after1.bytes, before1.bytes)
        XCTAssertEqual(after1.sha256, before1.sha256)
        XCTAssertEqual(after1.mtime, before1.mtime)
        XCTAssertEqual(after2.bytes, before2.bytes)
        XCTAssertEqual(after2.sha256, before2.sha256)
        XCTAssertEqual(after2.mtime, before2.mtime)
    }

    func testNowPlayingAndViewsRefreshOnReadOnlyCoverChangeAndUndo() async throws {
        let state = AppState(appDataDirectory: tempDir.appendingPathComponent("ViewsAppData"), inMemory: true)
        await state.ensureBootstrapped()
        state.preferences.tagWritePolicy = .neverModifyFiles

        let t1 = Track(
            filePath: tempDir.appendingPathComponent("01_NowPlaying.flac").path,
            format: .flac,
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            trackNumber: 1,
            discNumber: 1
        )
        try await state.database.upsertTracks([t1])
        await state.reloadTracksFromDatabase()
        state.currentTrack = t1

        let coverData = try makeSolidPNG(width: 1000, height: 1000, r: 45, g: 120, b: 210)
        let info = try XCTUnwrap(ArtworkManager.inspectImage(coverData))
        let candidate = CoverMatchCandidate(
            id: "np-cover",
            source: .coverArtArchive,
            albumTitle: "Kind of Blue",
            artistName: "Miles Davis",
            width: info.width,
            height: info.height,
            mimeType: info.mimeType,
            imageData: coverData,
            sha256: info.sha256
        )

        let req = CoverTargetResolver.request(for: try XCTUnwrap(state.albums.first), tracks: [t1])
        let model = CoverMatchPreviewModel(
            requests: [req],
            musicBrainzClient: state.musicBrainzClient,
            coverArtClient: state.coverArtClient,
            initialCandidates: [candidate],
            autoSearchOnAppear: false
        )

        // Verify CoverMatchPreviewSheet, AlbumGridView, and LibraryHealthView construct cleanly
        _ = NSHostingView(rootView: CoverMatchPreviewSheet(model: model).environmentObject(state))
        _ = NSHostingView(rootView: AlbumGridView().environmentObject(state))
        _ = NSHostingView(rootView: LibraryHealthView().environmentObject(state))

        let tx = await state.applyCoverCandidate(candidate, scope: req.scope)
        let unwrappedTx = try XCTUnwrap(tx)
        XCTAssertEqual(state.currentTrack?.artworkHash, info.sha256, "Now Playing currentTrack must refresh immediately")
        XCTAssertEqual(state.albums.first?.artworkHash, info.sha256, "Album Grid summary must refresh immediately")

        await state.restoreTagTransaction(unwrappedTx)
        XCTAssertNil(state.currentTrack?.artworkHash, "Now Playing currentTrack must revert on undo")
        XCTAssertNil(state.albums.first?.artworkHash, "Album Grid summary must revert on undo")
    }
}
