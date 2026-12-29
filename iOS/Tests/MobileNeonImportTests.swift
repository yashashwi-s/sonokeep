import XCTest
import Network
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepSync
import SonoKeepIntegrations
@testable import SonoKeep

final class MobileNeonImportTests: XCTestCase {
    private var tempRootURL: URL!
    private var musicDirURL: URL!
    private var artworkCacheDirURL: URL!
    private var shareInboxDirURL: URL!
    private var bookmarksFileURL: URL!
    private var database: LibraryDatabase!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepMobileNeonImportTests-\(UUID().uuidString)", isDirectory: true)
        tempRootURL = base
        musicDirURL = base.appendingPathComponent("Music", isDirectory: true)
        artworkCacheDirURL = base.appendingPathComponent("ArtworkCache", isDirectory: true)
        shareInboxDirURL = base.appendingPathComponent("ShareInbox", isDirectory: true)
        bookmarksFileURL = base.appendingPathComponent("linked-folders.json")

        try FileManager.default.createDirectory(at: musicDirURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: artworkCacheDirURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: shareInboxDirURL, withIntermediateDirectories: true)
        database = try LibraryDatabase(inMemory: true)
    }

    override func tearDownWithError() throws {
        NeonStubURLProtocol.reset()
        database?.closeSynchronously()
        database = nil
        if let tempRootURL {
            try? FileManager.default.removeItem(at: tempRootURL)
        }
        try super.tearDownWithError()
    }

    @MainActor
    private func makeManager(preferredWiFiPort: UInt16 = 0) -> MobileImportManager {
        MobileImportManager(
            database: database,
            musicDirectoryURL: musicDirURL,
            artworkCacheDirectoryURL: artworkCacheDirURL,
            shareInboxDirectoryURL: shareInboxDirURL,
            linkedFoldersStore: LinkedFoldersStore(storageURL: bookmarksFileURL),
            preferredWiFiPort: preferredWiFiPort
        )
    }

    // MARK: - Commit 1: Wi-Fi Transfer Server Hardening & Filename Sanitization

    func testWiFiSanitizeFilenameAndMultipartHeaderParsing() {
        // Never double-percent-decode legitimate filenames containing % sequences.
        XCTAssertEqual(WiFiBrowserTransferServer.sanitizeFilename("A%2FB.flac"), "A%2FB.flac")
        XCTAssertEqual(WiFiBrowserTransferServer.sanitizeFilename("100%20Pure.flac"), "100%20Pure.flac")
        XCTAssertEqual(WiFiBrowserTransferServer.sanitizeFilename("100% Live.wav"), "100% Live.wav")

        // Guard empty, whitespace, NUL, dots, and slash-only inputs before URL(fileURLWithPath:).
        XCTAssertEqual(WiFiBrowserTransferServer.sanitizeFilename(""), "upload.audio")
        XCTAssertEqual(WiFiBrowserTransferServer.sanitizeFilename("   \r\n "), "upload.audio")
        XCTAssertEqual(WiFiBrowserTransferServer.sanitizeFilename("\0"), "upload.audio")
        XCTAssertEqual(WiFiBrowserTransferServer.sanitizeFilename("/"), "upload.audio")
        XCTAssertEqual(WiFiBrowserTransferServer.sanitizeFilename("///"), "upload.audio")
        XCTAssertEqual(WiFiBrowserTransferServer.sanitizeFilename("\\"), "upload.audio")
        XCTAssertEqual(WiFiBrowserTransferServer.sanitizeFilename(".."), "upload.audio")
        XCTAssertEqual(WiFiBrowserTransferServer.sanitizeFilename("../../etc/passwd.flac"), "passwd.flac")
        XCTAssertEqual(WiFiBrowserTransferServer.sanitizeFilename("C:\\Music\\Track.flac"), "Track.flac")

        // Multipart Content-Disposition preserves semicolons inside quotes and honors RFC 6266 filename*= precedence.
        let semicolonHeader = Data("Content-Disposition: form-data; name=\"file\"; filename=\"Bach; Partita.flac\"\r\n".utf8)
        XCTAssertEqual(WiFiBrowserTransferServer.extractMultipartFilename(from: semicolonHeader), "Bach; Partita.flac")

        let precedenceHeader = Data(
            "Content-Disposition: form-data; name=\"file\"; filename=\"fallback.flac\"; filename*=UTF-8''Bach%3B%20Partita.flac\r\n".utf8
        )
        XCTAssertEqual(WiFiBrowserTransferServer.extractMultipartFilename(from: precedenceHeader), "Bach; Partita.flac")
    }

    func testWiFiStopDuringInFlightImportPreservesStagedFileAndCleansUpAfter() async throws {
        let stagingDir = tempRootURL.appendingPathComponent("WiFiStagingRace", isDirectory: true)
        let entered = AsyncGate()
        let release = AsyncGate()
        let fileExistedDuringImport = LockedBox<Bool>(false)

        let server = WiFiBrowserTransferServer(
            stagingDirectory: stagingDir,
            availableBytesProvider: { 4 * 1_073_741_824 },
            onFileReceived: { stagedURL, _ in
                await entered.signal()
                await release.wait()
                let exists = FileManager.default.fileExists(atPath: stagedURL.path)
                fileExistedDuringImport.set(exists)
                return exists ? .imported(title: "Saved", artist: "Artist") : .failed(reason: "Missing staged file")
            }
        )
        let info = try await server.start(preferredPort: 0)

        let uploadTask = Task {
            let session = URLSession(configuration: .ephemeral)
            var req = URLRequest(url: URL(string: "http://127.0.0.1:\(info.port)/upload?filename=Race.wav")!)
            req.httpMethod = "POST"
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            req.setValue(info.sessionPIN, forHTTPHeaderField: "X-SonoKeep-PIN")
            _ = try? await session.upload(for: req, from: Data(repeating: 0x55, count: 1024))
        }

        await entered.wait()
        // Stop while onFileReceived is mid-import; stagingDirectory must stay alive until handler finishes.
        server.stop()
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagingDir.path))

        await release.signal()
        await uploadTask.value

        XCTAssertTrue(fileExistedDuringImport.get(), "Staged file must not be deleted while onFileReceived is still reading it")
        // Give the deferred cleanup a brief turn to unlink stagingDirectory after handler return.
        for _ in 0..<20 where FileManager.default.fileExists(atPath: stagingDir.path) {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagingDir.path), "stagingDirectory must be removed once the last in-flight handler returns")
    }

    func testWiFiIdleTimeoutCleansStagedTempFileAndClearsReceivingProgress() async throws {
        let stagingDir = tempRootURL.appendingPathComponent("WiFiTimeoutStaging", isDirectory: true)
        let lastProgress = LockedBox<WiFiIncomingFile?>(nil)
        let sawNonNilProgress = LockedBox<Bool>(false)
        let server = WiFiBrowserTransferServer(
            stagingDirectory: stagingDir,
            availableBytesProvider: { 4 * 1_073_741_824 },
            ioIdleTimeoutSeconds: 1.5,
            onFileReceived: { _, _ in .imported(title: "Never", artist: "Never") },
            onReceiving: { file in
                if file != nil { sawNonNilProgress.set(true) }
                lastProgress.set(file)
            }
        )
        let info = try await server.start(preferredPort: 0)
        defer { server.stop() }

        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: info.port)!, using: .tcp)
        connection.start(queue: .global(qos: .userInitiated))
        defer { connection.cancel() }

        let partialRequest = "POST /upload?filename=Stalled.flac HTTP/1.1\r\nHost: 127.0.0.1\r\nX-SonoKeep-PIN: \(info.sessionPIN)\r\nContent-Length: 4096\r\n\r\n"
            + String(repeating: "A", count: 64)
        try await sendRawData(Data(partialRequest.utf8), over: connection)

        // Send a second small chunk past the 300ms progress report interval before stalling.
        try await Task.sleep(for: .milliseconds(350))
        try await sendRawData(Data(repeating: 0x42, count: 64), over: connection)

        // The server cleans up when nothing has come for 1.5 seconds. The connection stays open until then.
        func remaining() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: stagingDir.path)) ?? [] }
        await eventually { sawNonNilProgress.get() && lastProgress.get() == nil && remaining().isEmpty }

        let remainingFiles = remaining()
        XCTAssertTrue(sawNonNilProgress.get(), "Upload should have reported active receiving progress before stalling")
        XCTAssertTrue(remainingFiles.isEmpty, "Stalled partial staging file must be deleted after idle timeout")
        XCTAssertNil(lastProgress.get(), "Stalled upload progress must clear on timeout")
    }

    func testWiFiChunkedBoundsAndMissingContentLengthRejection() async throws {
        let stagingDir = tempRootURL.appendingPathComponent("WiFiFramingStaging", isDirectory: true)
        let importCount = LockedBox<Int>(0)
        let server = WiFiBrowserTransferServer(
            stagingDirectory: stagingDir,
            availableBytesProvider: { 4 * 1_073_741_824 },
            ioIdleTimeoutSeconds: 2.0,
            onFileReceived: { _, _ in
                importCount.modify { $0 += 1 }
                return .imported(title: "Bad", artist: "Bad")
            }
        )
        let info = try await server.start(preferredPort: 0)
        defer { server.stop() }

        // 1. Missing both Content-Length and Transfer-Encoding: chunked -> HTTP 411 Length Required.
        let missingLengthReq = "POST /upload?filename=NoLength.flac HTTP/1.1\r\nHost: 127.0.0.1\r\nX-SonoKeep-PIN: \(info.sessionPIN)\r\n\r\n"
        let missingLengthStatus = try await sendRawHTTPAndReadStatus(Data(missingLengthReq.utf8), port: info.port)
        XCTAssertEqual(missingLengthStatus, 411)

        // 2. Negative chunk size in Transfer-Encoding: chunked -> HTTP 400 Bad Request.
        let negativeChunkReq = "POST /upload?filename=NegChunk.flac HTTP/1.1\r\nHost: 127.0.0.1\r\nX-SonoKeep-PIN: \(info.sessionPIN)\r\nTransfer-Encoding: chunked\r\n\r\n-10\r\n0\r\n\r\n"
        let negativeChunkStatus = try await sendRawHTTPAndReadStatus(Data(negativeChunkReq.utf8), port: info.port)
        XCTAssertEqual(negativeChunkStatus, 400)

        // 3. Overlong chunk size line (> 4096 bytes without CRLF) -> HTTP 400 Bad Request.
        let overlongChunkReq = "POST /upload?filename=HugeLine.flac HTTP/1.1\r\nHost: 127.0.0.1\r\nX-SonoKeep-PIN: \(info.sessionPIN)\r\nTransfer-Encoding: chunked\r\n\r\n"
            + String(repeating: "F", count: 5_000) + "\r\n"
        let overlongChunkStatus = try await sendRawHTTPAndReadStatus(Data(overlongChunkReq.utf8), port: info.port)
        XCTAssertEqual(overlongChunkStatus, 400)

        // 4. Huge hex chunk size (> 1 << 50, e.g. 7fffffffffffffff) -> HTTP 400 Bad Request without Int64 overflow.
        let overflowChunkReq = "POST /upload?filename=OverflowChunk.flac HTTP/1.1\r\nHost: 127.0.0.1\r\nX-SonoKeep-PIN: \(info.sessionPIN)\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n7fffffffffffffff\r\nx"
        let overflowChunkStatus = try await sendRawHTTPAndReadStatus(Data(overflowChunkReq.utf8), port: info.port)
        XCTAssertEqual(overflowChunkStatus, 400)

        let directOverflowReq = "POST /upload?filename=DirectOverflow.flac HTTP/1.1\r\nHost: 127.0.0.1\r\nX-SonoKeep-PIN: \(info.sessionPIN)\r\nTransfer-Encoding: chunked\r\n\r\n7fffffffffffffff\r\n"
        let directOverflowStatus = try await sendRawHTTPAndReadStatus(Data(directOverflowReq.utf8), port: info.port)
        XCTAssertEqual(directOverflowStatus, 400)

        XCTAssertTrue(server.isRunning)
        XCTAssertEqual(importCount.get(), 0)
    }

    // MARK: - Commit 2: OpenSubsonic Download Validation & Cache Safety

    @MainActor
    func testOpenSubsonicRejectsZeroByteAndTruncatedResponsesAndSanitizesSuffix() async throws {
        XCTAssertEqual(MobileOpenSubsonicStore.sanitizedCacheExtension("../evil"), "flac")
        XCTAssertEqual(MobileOpenSubsonicStore.sanitizedCacheExtension("a/b"), "flac")
        XCTAssertEqual(MobileOpenSubsonicStore.sanitizedCacheExtension(".MP3"), "mp3")
        XCTAssertEqual(MobileOpenSubsonicStore.sanitizedCacheExtension(nil), "flac")

        let store = try makeStubbedSubsonicStore()

        // 1. 0-byte HTTP 200 response must throw and never be cached.
        NeonStubURLProtocol.handler = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "audio/flac"])!
            return (resp, Data())
        }
        let emptySong = try decodeSubsonicSong(id: "zero-byte", suffix: "flac")
        do {
            _ = try await store.downloadSongForOffline(emptySong, pinned: true)
            XCTFail("0-byte audio response must be rejected")
        } catch {
            // expected
        }
        XCTAssertFalse(store.isSongCachedOffline("zero-byte"))

        // 2. Truncated response (Content-Length: 10000, body: 128 bytes) must throw and leave no .skpart files.
        NeonStubURLProtocol.handler = { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "audio/flac", "Content-Length": "10000"]
            )!
            return (resp, Data(repeating: 0xAA, count: 128))
        }
        let truncatedSong = try decodeSubsonicSong(id: "truncated", suffix: "flac")
        do {
            _ = try await store.downloadSongForOffline(truncatedSong, pinned: true)
            XCTFail("Truncated audio response must be rejected")
        } catch {
            // expected
        }
        XCTAssertFalse(store.isSongCachedOffline("truncated"))
        let pinnedContents = (try? FileManager.default.contentsOfDirectory(atPath: store.pinnedCacheDirectory.path)) ?? []
        XCTAssertFalse(pinnedContents.contains { $0.hasSuffix(".skpart") })

        // 3. Path traversal suffix stays safely inside pinnedCacheDirectory with sanitized extension.
        NeonStubURLProtocol.handler = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "audio/flac"])!
            return (resp, Data(repeating: 0x42, count: 512))
        }
        let traversalSong = try decodeSubsonicSong(id: "traversal", suffix: "../../escaped")
        let track = try await store.downloadSongForOffline(traversalSong, pinned: true)
        XCTAssertTrue(track.filePath.hasPrefix(store.pinnedCacheDirectory.path + "/"))
        XCTAssertTrue(track.filePath.hasSuffix(".flac"))
    }

    @MainActor
    func testOpenSubsonicClearOfflineCacheStopsActiveDownloadsAndSweepsStaleSkpart() async throws {
        let store = try makeStubbedSubsonicStore()

        // Verify stale .skpart (> 1h old) is swept on scanOfflineCacheInventory.
        try FileManager.default.createDirectory(at: store.pinnedCacheDirectory, withIntermediateDirectories: true)
        let stalePart = store.pinnedCacheDirectory.appendingPathComponent("orphan.skpart")
        try Data(repeating: 0x01, count: 64).write(to: stalePart)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-7_200)], ofItemAtPath: stalePart.path)
        store.scanOfflineCacheInventory()
        XCTAssertFalse(FileManager.default.fileExists(atPath: stalePart.path))

        // Verify clearOfflineCache(includePinned: true) stops active song download and keeps cache empty.
        let started = AsyncGate()
        let release = AsyncGate()
        NeonStubURLProtocol.asyncHandler = { req in
            await started.signal()
            await release.wait()
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "audio/flac"])!
            return (resp, Data(repeating: 0x77, count: 256))
        }

        let song = try decodeSubsonicSong(id: "active-dl", suffix: "flac")
        store.downloadSong(song) { _ in }
        await started.wait()

        store.clearOfflineCache(includePinned: true)
        await release.signal()
        await eventually { !store.stoppableSongIDs.contains("active-dl") }
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertTrue(store.cachedSongPathsByID.isEmpty)
        XCTAssertTrue(store.pinnedSongIDs.isEmpty)
        XCTAssertFalse(store.stoppableSongIDs.contains("active-dl"))
    }

    @MainActor
    func testOpenSubsonicOutOfSpaceBreaksDownloadList() async throws {
        let store = try makeStubbedSubsonicStore()
        store.availableBytesProviderForTesting = { _ in 0 }
        let requestCount = LockedBox<Int>(0)
        NeonStubURLProtocol.handler = { req in
            requestCount.modify { $0 += 1 }
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "audio/flac"])!
            return (resp, Data(repeating: 0x33, count: 256))
        }
        let songs = try (1...5).map { try decodeSubsonicSong(id: "s\($0)", suffix: "flac") }
        store.downloadList(songs, missing: songs) { _ in }

        for _ in 0..<40 where store.listDownload != nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNil(store.listDownload)
        XCTAssertEqual(requestCount.get(), 1, "downloadList must stop immediately on out-of-space instead of downloading remaining songs")
    }

    @MainActor
    func testOpenSubsonicZeroByteSongDoesNotAbortAlbumDownload() async throws {
        let store = try makeStubbedSubsonicStore()
        let validWAV = makeMinimalWAVData(frequencyHz: 440)
        NeonStubURLProtocol.handler = { req in
            let songID = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "id" })?.value
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "audio/wav"]
            )!
            if songID == "album-1" {
                return (resp, Data())
            }
            return (resp, validWAV)
        }

        let song1 = try decodeSubsonicSong(id: "album-1", suffix: "wav")
        let song2 = try decodeSubsonicSong(id: "album-2", suffix: "wav")
        let savedIDs = LockedBox<[String]>([])
        store.downloadList([song1, song2], missing: [song1, song2]) { saved in
            savedIDs.modify { $0.append(saved.id) }
        }

        for _ in 0..<40 where store.listDownload != nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNil(store.listDownload)
        XCTAssertFalse(store.isSongCachedOffline("album-1"), "0-byte song must not be cached")
        XCTAssertTrue(store.isSongCachedOffline("album-2"), "A 0-byte song must fail cleanly without aborting the rest of the album")
        XCTAssertEqual(savedIDs.get(), ["album-2"])
        XCTAssertNotNil(store.listDownloadFailure)
    }

    @MainActor
    func testOpenSubsonicSameVolumeMoveDoesNotDoubleCountFileSize() async throws {
        let reserve = MobileOpenSubsonicStore.downloadStorageReserveBytes
        let wavData = makeMinimalWAVData(frequencyHz: 520)
        XCTAssertGreaterThan(wavData.count, 1024)

        XCTAssertTrue(MobileOpenSubsonicStore.hasEnoughFreeSpaceForMove(
            freeBytes: reserve + 1024, fileSize: Int64(wavData.count), sameVolume: true
        ))
        XCTAssertFalse(MobileOpenSubsonicStore.hasEnoughFreeSpaceForMove(
            freeBytes: reserve + 1024, fileSize: Int64(wavData.count), sameVolume: false
        ))
        XCTAssertFalse(MobileOpenSubsonicStore.hasEnoughFreeSpaceForMove(
            freeBytes: reserve - 1, fileSize: 128, sameVolume: true
        ))
        XCTAssertFalse(MobileOpenSubsonicStore.hasEnoughFreeSpaceForMove(
            freeBytes: 0, fileSize: 128, sameVolume: true
        ))

        let store = try makeStubbedSubsonicStore()
        store.availableBytesProviderForTesting = { _ in reserve + 1024 }
        NeonStubURLProtocol.handler = { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "audio/wav"]
            )!
            return (resp, wavData)
        }

        let song = try decodeSubsonicSong(id: "fits-same-vol", suffix: "wav")
        let track = try await store.downloadSongForOffline(song, pinned: true)
        XCTAssertTrue(store.isSongCachedOffline("fits-same-vol"), "Same-volume move must not double-count already downloaded temp file size")
        XCTAssertTrue(FileManager.default.fileExists(atPath: track.filePath))
    }

    // MARK: - Commit 3: Zero-Free-Space Guards, Monotonic saveOnTheWay, Sidecar Artwork Cache

    func testZeroFreeSpaceIsNeverTreatedAsUnknownAndOverflowIsSafe() async throws {
        XCTAssertEqual(WiFiBrowserTransferServer.resolveAvailableVolumeBytes(important: 0, regular: 0), 0)
        XCTAssertEqual(MobileImportManager.resolveAvailableVolumeBytes(important: 0, regular: 0), 0)
        XCTAssertEqual(MobileOpenSubsonicStore.resolveAvailableVolumeBytes(important: 0, regular: 0), 0)
        XCTAssertEqual(AppleMusicAppImporter.resolveAvailableVolumeBytes(important: 0, regular: 0), 0)

        XCTAssertEqual(MobileImportManager.resolveAvailableVolumeBytes(important: nil, regular: 0), 0)
        XCTAssertEqual(MobileImportManager.resolveAvailableVolumeBytes(important: 0, regular: 128), 128)
        XCTAssertNil(MobileImportManager.resolveAvailableVolumeBytes(important: nil, regular: nil))

        XCTAssertTrue(AppleMusicAppImporter.isStorageFull(freeBytes: 0, forBytes: 1024))
        XCTAssertTrue(AppleMusicAppImporter.isStorageFull(freeBytes: 50_000_000_000, forBytes: Int64.max / 2))
        XCTAssertFalse(AppleMusicAppImporter.isStorageFull(freeBytes: 50_000_000_000, forBytes: 1_000_000))
        XCTAssertFalse(AppleMusicAppImporter.isStorageFull(freeBytes: nil, forBytes: 1_000_000))

        let stagingDir = tempRootURL.appendingPathComponent("WiFiZeroFreeStaging", isDirectory: true)
        let importCount = LockedBox<Int>(0)
        let server = WiFiBrowserTransferServer(
            stagingDirectory: stagingDir,
            availableBytesProvider: { 0 },
            ioIdleTimeoutSeconds: 2.0,
            onFileReceived: { _, _ in
                importCount.modify { $0 += 1 }
                return .imported(title: "Never", artist: "Never")
            }
        )
        let info = try await server.start(preferredPort: 0)
        defer { server.stop() }

        let body = Data(repeating: 0x55, count: 1024)
        var req = Data(
            "POST /upload?filename=ZeroFree.wav HTTP/1.1\r\nHost: 127.0.0.1\r\nX-SonoKeep-PIN: \(info.sessionPIN)\r\nContent-Type: application/octet-stream\r\nContent-Length: \(body.count)\r\n\r\n".utf8
        )
        req.append(body)
        let status = try await sendRawHTTPAndReadStatus(req, port: info.port)
        XCTAssertEqual(status, 507, "WiFiBrowserTransferServer must respond HTTP 507 when availableBytesProvider reports 0")
        XCTAssertEqual(importCount.get(), 0)
    }

    @MainActor
    func testFolderCopyBreaksEarlyOnVolumeExhaustion() async throws {
        let folder = tempRootURL.appendingPathComponent("FullDiskFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 1...12 {
            try writeMinimalWAV(
                to: folder.appendingPathComponent(String(format: "%02d Song.wav", i)),
                frequencyHz: 220 + Double(i) * 15
            )
        }

        let manager = makeManager()
        let probeCount = LockedBox<Int>(0)
        manager.availableBytesProviderForTesting = { _ in
            probeCount.modify { $0 += 1 }
            return 0
        }
        await manager.importFileURLs([folder], linkFolderIfPossible: false)

        XCTAssertEqual(manager.lastImportReport?.importedCount, 0)
        XCTAssertEqual(manager.lastImportReport?.failedCount, 12, "All 12 files in the batch must be counted as failed")
        XCTAssertEqual(manager.lastImportReport?.failedItems.count, 12)
        XCTAssertEqual(probeCount.get(), 2, "Volume exhaustion must break after the first failure without probing or copying remaining files")
    }

    @MainActor
    func testOutOfSpaceBreakOnSecondFileReportsAllRemainingFiles() async throws {
        // 1. performImportFileURLs: breaking on file #2 of 10 reports all 9 remaining songs without probing #3..#10.
        let fileBatchDir = tempRootURL.appendingPathComponent("FileBatchFull", isDirectory: true)
        try FileManager.default.createDirectory(at: fileBatchDir, withIntermediateDirectories: true)
        var fileURLs: [URL] = []
        for i in 1...10 {
            let url = fileBatchDir.appendingPathComponent(String(format: "%02d Direct.wav", i))
            try writeMinimalWAV(to: url, frequencyHz: 210 + Double(i) * 12)
            fileURLs.append(url)
        }

        let manager = makeManager()
        let fileProbes = LockedBox<Int>(0)
        manager.availableBytesProviderForTesting = { _ in
            var count = 0
            fileProbes.modify {
                $0 += 1
                count = $0
            }
            return count == 1 ? 500_000_000 : 0
        }
        await manager.importFileURLs(fileURLs, linkFolderIfPossible: false)

        let fileReport = try XCTUnwrap(manager.lastImportReport)
        XCTAssertEqual(fileReport.importedCount, 1)
        XCTAssertEqual(fileReport.failedCount, 9)
        XCTAssertEqual(fileReport.failedItems.count, 9)
        XCTAssertEqual(
            Set(fileReport.failedItems.map(\.filename)),
            Set(fileURLs.dropFirst().map(\.lastPathComponent)),
            "Breaking on file #2 of 10 must name all 9 remaining songs in failedItems"
        )
        XCTAssertEqual(Set(fileReport.failedItems.map(\.reason)).count, 1)
        XCTAssertEqual(fileProbes.get(), 3, "Only file #1 (1 probe) and file #2 (2 probes) may be attempted before breaking")

        // 2. processStagedFiles (ShareInbox): breaking on file #2 of 10 reports all 9 remaining songs
        //    and leaves the 8 unprocessed ShareInbox files untouched on disk.
        var stagedURLs: [URL] = []
        for i in 1...10 {
            let url = shareInboxDirURL.appendingPathComponent(String(format: "%08d__%02d Shared.wav", i, i))
            try writeMinimalWAV(to: url, frequencyHz: 600 + Double(i) * 12)
            stagedURLs.append(url)
        }

        let inboxProbes = LockedBox<Int>(0)
        manager.availableBytesProviderForTesting = { _ in
            var count = 0
            inboxProbes.modify {
                $0 += 1
                count = $0
            }
            return count == 1 ? 500_000_000 : 0
        }
        await manager.ingestShareExtensionInbox()

        let inboxReport = try XCTUnwrap(manager.lastImportReport)
        XCTAssertEqual(inboxReport.importedCount, 1)
        XCTAssertEqual(inboxReport.failedCount, 9)
        XCTAssertEqual(inboxReport.failedItems.count, 9)
        XCTAssertEqual(inboxProbes.get(), 3, "ShareInbox batch must break after file #2 without probing remaining files")
        for untouched in stagedURLs.dropFirst(2) {
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: untouched.path),
                "Unprocessed ShareInbox file \(untouched.lastPathComponent) must remain untouched on disk"
            )
        }
    }

    @MainActor
    func testFolderImportDeduplicatesSidecarArtworkSQLiteWrites() async throws {
        let albumDir = tempRootURL.appendingPathComponent("SharedCoverAlbum", isDirectory: true)
        try FileManager.default.createDirectory(at: albumDir, withIntermediateDirectories: true)
        try Self.tinyValidPNGData.write(to: albumDir.appendingPathComponent("cover.png"))
        for i in 1...8 {
            try writeMinimalWAV(
                to: albumDir.appendingPathComponent(String(format: "%02d Track.wav", i)),
                frequencyHz: 300 + Double(i) * 20
            )
        }

        let manager = makeManager()
        await manager.importFileURLs([albumDir], linkFolderIfPossible: false)

        let tracks = try await database.fetchAllTracks()
        XCTAssertEqual(tracks.count, 8)
        let hashes = Set(tracks.compactMap(\.artworkHash))
        XCTAssertEqual(hashes.count, 1, "All 8 tracks in the folder must share the sidecar cover hash")
        XCTAssertEqual(manager.artworkSaveCountForTesting, 1, "Identical album cover must be written to SQLite only once per import")
    }

    @MainActor
    func testSaveOnTheWayWithInterleavedGiveFileFlushesAllTracks() async throws {
        let folder = tempRootURL.appendingPathComponent("GiveFileBatch", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        var fileURLs: [URL] = []
        for i in 1...30 {
            let url = folder.appendingPathComponent(String(format: "%02d Track.wav", i))
            try writeMinimalWAV(to: url, frequencyHz: 200 + Double(i) * 10)
            fileURLs.append(url)
        }
        // Trailing iCloud placeholder runs after all 30 local songs, proving mid-import SQLite persistence.
        try Data("stand-in".utf8).write(to: folder.appendingPathComponent(".Cloud 0.wav.icloud"))

        // Seed track #25 as an existing offline track whose file disappeared, triggering giveFile() mid-batch.
        let offlineHash = try SyncSHA256.hashFile(at: fileURLs[24])
        let offlineTrack = Track(
            filePath: "/missing/drive/25 Track.wav",
            isOffline: true,
            format: .wav,
            sampleRate: 44_100,
            bitDepth: 16,
            durationSeconds: 0.2,
            isLossless: true,
            title: "Recovered Track",
            contentSHA256: offlineHash
        )
        try await database.upsertTrack(offlineTrack)

        let manager = makeManager()
        let savedMidImport = LockedBox<Int>(0)
        let db = database!
        manager.downloadFromCloud = { _ in
            let count = (try? await db.fetchAllTracks().count) ?? 0
            savedMidImport.set(count)
            return false
        }
        await manager.importFileURLs([folder], linkFolderIfPossible: false)

        XCTAssertEqual(savedMidImport.get(), 26, "25 newly imported songs plus the 1 giveFile-recovered song must already be persisted mid-import")
        let stored = try await database.fetchAllTracks()
        XCTAssertEqual(stored.count, 30)
        XCTAssertEqual(stored.first(where: { $0.id == offlineTrack.id })?.isOffline, false)
    }

    @MainActor
    func testLeftoverImportOutOfSpaceStopsOuterLoopWithoutDoubleCounting() async throws {
        let manager = makeManager()
        let notesDir = tempRootURL.appendingPathComponent("UnsavedCopies", isDirectory: true)
        let copies = UnsavedCopies(directory: notesDir)
        let musicDir = tempRootURL.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: musicDir, withIntermediateDirectories: true)

        for i in 1...6 {
            let name = String(format: "%02d Leftover.wav", i)
            let dest = musicDir.appendingPathComponent(name)
            try writeMinimalWAV(to: dest, frequencyHz: 250 + Double(i) * 15)
            let note = copies.begin(UUID())
            copies.name(note, name)
        }

        var calls = 0
        manager.importOutcomeOverrideForTesting = { _ in
            calls += 1
            return .outOfSpace(reason: "Device full", isVolumeExhausted: true)
        }
        await manager.addCopiesLeftBehind()

        let report = try XCTUnwrap(manager.lastImportReport)
        // Before Fault #15 fix, `break` only exited `switch`, causing 6+5+4+3+2+1 = 21 failed items and 6 calls.
        XCTAssertEqual(calls, 1, "Volume exhaustion on the first leftover must exit the outer loop immediately")
        XCTAssertEqual(report.failedItems.count, 6, "Must record each of the 6 leftovers exactly once without continuing the outer loop")
        XCTAssertEqual(report.failedCount, 6)
    }

    // MARK: - Helpers

    @MainActor
    private func makeStubbedSubsonicStore() throws -> MobileOpenSubsonicStore {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NeonStubURLProtocol.self]
        let defaults = UserDefaults(suiteName: "audio.sonokeep.neon.tests.\(UUID().uuidString)")!
        let cacheDir = tempRootURL.appendingPathComponent("SubsonicCache-\(UUID().uuidString)", isDirectory: true)
        let store = MobileOpenSubsonicStore(
            userDefaults: defaults,
            cacheDirectory: cacheDir,
            urlSession: URLSession(configuration: config),
            networkClassProvider: { .wifi }
        )
        _ = try store.addOrUpdateProfile(
            name: "NeonStub",
            serverURL: "https://music.example.local:4533",
            username: "tester",
            password: "secret"
        )
        return store
    }

    private func decodeSubsonicSong(id: String, suffix: String) throws -> OpenSubsonicSong {
        let json = #"{"id":"\#(id)","title":"Song \#(id)","artist":"Artist","album":"Album","duration":120,"suffix":"\#(suffix)"}"#
        return try JSONDecoder().decode(OpenSubsonicSong.self, from: Data(json.utf8))
    }

    private func sendRawData(_ data: Data, over connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    private func sendRawHTTPAndReadStatus(_ request: Data, port: UInt16) async throws -> Int {
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.start(queue: .global(qos: .userInitiated))
        defer { connection.cancel() }
        try await sendRawData(request, over: connection)
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { content, _, _, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: content ?? Data())
                }
            }
        }
        let firstLine = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n").first ?? ""
        let parts = firstLine.split(separator: " ")
        return parts.count >= 2 ? (Int(parts[1]) ?? 0) : 0
    }

    private func makeMinimalWAVData(frequencyHz: Double) -> Data {
        let sampleRate = 44_100
        let channels = 1
        let frameCount = 4_410 // 0.1s
        let dataSize = frameCount * channels * 2
        var wav = Data(capacity: 44 + dataSize)
        func u32(_ v: UInt32) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 4)) }
        func u16(_ v: UInt16) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 2)) }
        wav.append(contentsOf: "RIFF".utf8)
        u32(UInt32(36 + dataSize))
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        u32(16); u16(1); u16(UInt16(channels)); u32(UInt32(sampleRate))
        u32(UInt32(sampleRate * channels * 2)); u16(UInt16(channels * 2)); u16(16)
        wav.append(contentsOf: "data".utf8)
        u32(UInt32(dataSize))
        for i in 0..<frameCount {
            let sample = sin(2.0 * Double.pi * frequencyHz * Double(i) / Double(sampleRate)) * 0.25
            var v = Int16((sample * 32_767.0).rounded()).littleEndian
            wav.append(Data(bytes: &v, count: 2))
        }
        return wav
    }

    private func writeMinimalWAV(to url: URL, frequencyHz: Double) throws {
        try makeMinimalWAVData(frequencyHz: frequencyHz).write(to: url, options: .atomic)
    }

    // Minimal valid 1x1 RGB PNG.
    private static let tinyValidPNGData = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xDE,
        0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41, 0x54,
        0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00, 0x00,
        0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D, 0xB0,
        0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44,
        0xAE, 0x42, 0x60, 0x82
    ])
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func get() -> T { lock.withLock { value } }
    func set(_ newValue: T) { lock.withLock { value = newValue } }
    func modify(_ body: (inout T) -> Void) { lock.withLock { body(&value) } }
}

private actor AsyncGate {
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func signal() {
        signaled = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }
    func wait() async {
        guard !signaled else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}

private final class NeonStubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var _handler: (@Sendable (URLRequest) -> (HTTPURLResponse, Data))?
    private static var _asyncHandler: (@Sendable (URLRequest) async -> (HTTPURLResponse, Data))?
    private var activeTask: Task<Void, Never>?

    static var handler: (@Sendable (URLRequest) -> (HTTPURLResponse, Data))? {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue; _asyncHandler = nil } }
    }

    static var asyncHandler: (@Sendable (URLRequest) async -> (HTTPURLResponse, Data))? {
        get { lock.withLock { _asyncHandler } }
        set { lock.withLock { _asyncHandler = newValue; _handler = nil } }
    }

    static func reset() {
        lock.withLock {
            _handler = nil
            _asyncHandler = nil
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let req = request
        if let syncHandler = Self.handler {
            let (resp, data) = syncHandler(req)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if let asyncH = Self.asyncHandler {
            activeTask = Task { [weak self] in
                let (resp, data) = await asyncH(req)
                guard let self, !Task.isCancelled else { return }
                self.client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                if !data.isEmpty { self.client?.urlProtocol(self, didLoad: data) }
                self.client?.urlProtocolDidFinishLoading(self)
            }
            return
        }
        client?.urlProtocol(self, didFailWithError: URLError(.badURL))
    }

    override func stopLoading() {
        activeTask?.cancel()
        activeTask = nil
    }
}
