import CryptoKit
import Foundation
import Network
import SonoKeepCore

// MARK: - Transfer Errors & SHA-256 Streaming Helper

public enum SyncTransferError: Error, LocalizedError, Sendable, Equatable {
    case fileNotFound(String)
    case invalidOffset(expected: Int64, received: Int64)
    case chunkChecksumMismatch(offset: Int64)
    case finalChecksumMismatch(expected: String, actual: String)
    case storageFull(requiredBytes: Int64, availableBytes: Int64, shortfallBytes: Int64)
    case connectionClosed
    case connectionFailed(String)
    case unexpectedResponse(SyncMessageType)
    case remoteError(SyncErrorMessage)
    case maxRetriesExceeded(offset: Int64)

    public var errorDescription: String? {
        switch self {
        case .fileNotFound:
            return String(localized: "The audio file couldn't be found. Check that its folder or drive is available.")
        case .invalidOffset(let expected, let received):
            return "Out-of-order chunk offset (expected \(expected), received \(received))."
        case .chunkChecksumMismatch(let offset):
            return "Corrupted audio chunk at byte offset \(offset)."
        case .finalChecksumMismatch(let expected, let actual):
            return "File SHA-256 verification failed (expected \(expected.prefix(12)), got \(actual.prefix(12)))."
        case .storageFull:
            return String(localized: "There isn't enough storage space available.")
        case .connectionClosed, .connectionFailed:
            return String(localized: "Couldn't reach the other device. Check that both devices are on the same Wi-Fi network.")
        case .unexpectedResponse(let msgType):
            return "Unexpected sync response message type: \(msgType)."
        case .remoteError(let err):
            return err.localizedDescription
        case .maxRetriesExceeded(let offset):
            return "Exceeded retry limit for chunk at byte offset \(offset)."
        }
    }

    private static let refusedKeyDetail = "refused key"
    private static let closedHandshakeDetail = "handshake closed"

    /// The other device answered, but does not accept this device's key or pairing code.
    public var isRefusedKey: Bool {
        if case .connectionFailed(let detail) = self { return detail == Self.refusedKeyDetail }
        return false
    }

    /// The other device was reached, but the secure connection did not come about.
    public var isHandshakeFailure: Bool {
        if case .connectionFailed(let detail) = self { return detail == Self.closedHandshakeDetail || isRefusedKey }
        return false
    }

    /// Tells a refused key from a missing connection, which need different advice.
    public static func connectFailure(_ error: NWError) -> SyncTransferError {
        if case .tls(let status) = error {
            // Closed in the middle of the handshake (-9805, -9806, -9816): the app was quit or restarted its listener.
            let closedInHandshake: [OSStatus] = [-9805, -9806, -9816]
            return .connectionFailed(closedInHandshake.contains(status) ? closedHandshakeDetail : refusedKeyDetail)
        }
        return .connectionFailed(error.localizedDescription)
    }
}

/// Streaming SHA-256 utilities for content hashing and chunk verification.
public enum SyncSHA256 {
    public static func hashData(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func hashFile(at url: URL, bufferSize: Int = 256 * 1024) throws -> String {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SyncTransferError.fileNotFound(url.path)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.readChunk(upToCount: bufferSize)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Byte-Range Chunk Reader (Server Side)

/// Reads exact byte ranges from an audio file on Mac without loading the full file into memory.
public struct FileChunkReader: Sendable {
    public let fileURL: URL
    public let contentSHA256: String
    public let servedFileSHA256: String
    public let totalBytes: Int64
    public let isTranscodedAAC256: Bool

    public init(
        fileURL: URL,
        contentSHA256: String,
        servedFileSHA256: String? = nil,
        isTranscodedAAC256: Bool = false
    ) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        self.fileURL = fileURL
        self.contentSHA256 = contentSHA256
        self.servedFileSHA256 = try servedFileSHA256 ?? SyncSHA256.hashFile(at: fileURL)
        self.totalBytes = size
        self.isTranscodedAAC256 = isTranscodedAAC256
    }

    public func readChunk(byteOffset: Int64, maxLength: Int) throws -> SyncFileChunkResponseMessage {
        guard byteOffset >= 0, byteOffset <= totalBytes else {
            throw SyncTransferError.invalidOffset(expected: totalBytes, received: byteOffset)
        }
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        if byteOffset > 0 {
            try handle.seek(toOffset: UInt64(byteOffset))
        }
        let remaining = totalBytes - byteOffset
        let toRead = Int(min(Int64(max(1, maxLength)), remaining))
        let data: Data
        if toRead > 0 {
            data = try handle.readChunk(upToCount: toRead)
        } else {
            data = Data()
        }
        let nextOffset = byteOffset + Int64(data.count)
        let isEOF = nextOffset >= totalBytes
        let chunkHash = SyncSHA256.hashData(data)
        let meta = SyncFileChunkMeta(
            contentSHA256: contentSHA256,
            byteOffset: byteOffset,
            totalBytes: totalBytes,
            isEOF: isEOF,
            fileSHA256: servedFileSHA256,
            isTranscodedAAC256: isTranscodedAAC256,
            chunkSHA256: chunkHash
        )
        return SyncFileChunkResponseMessage(meta: meta, chunkData: data)
    }
}

// MARK: - Resumable `.skpart` File Writer (Client Side)

/// Writes incoming audio chunks into `<stagingDirectory>/<contentSHA256>.skpart`, supports byte-exact
/// resume across interrupted transfers, rejects corrupted chunks, enforces storage availability checks,
/// and verifies the full-file SHA-256 before atomically moving into the mobile library.
public final class ResumableFileWriter: @unchecked Sendable {
    public static let defaultSafetyReserveBytes: Int64 = 250 * 1024 * 1024 // 250 MiB

    public let contentSHA256: String
    public let isTranscodedAAC256: Bool
    public let partFileURL: URL
    private let lock = NSLock()
    private var fileHandle: FileHandle?
    private var _bytesWritten: Int64

    public var currentByteOffset: Int64 {
        lock.withLock { _bytesWritten }
    }

    public init(stagingDirectory: URL, contentSHA256: String, preferAAC256: Bool = false) throws {
        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        let sanitized = Self.sanitized(contentSHA256)
        let baseName = sanitized.isEmpty ? UUID().uuidString : sanitized
        let suffix = preferAAC256 ? "-aac256.skpart" : ".skpart"
        let fileName = baseName + suffix
        self.contentSHA256 = contentSHA256
        self.isTranscodedAAC256 = preferAAC256
        self.partFileURL = stagingDirectory.appendingPathComponent(fileName)

        let fm = FileManager.default
        if fm.fileExists(atPath: partFileURL.path) {
            let attrs = try fm.attributesOfItem(atPath: partFileURL.path)
            self._bytesWritten = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        } else {
            fm.createFile(atPath: partFileURL.path, contents: nil)
            self._bytesWritten = 0
        }
    }

    deinit {
        closeHandle()
    }

    private static func sanitized(_ contentSHA256: String) -> String {
        contentSHA256.filter { $0.isHexDigit || $0 == "-" || $0 == "_" }
    }

    /// Deletes half-loaded files of songs that nobody will ask for again, because they have changed or gone on the Mac.
    /// Only when no download is running. `hashes` are the songs that will be tried again.
    public static func removeAbandonedParts(in stagingDirectory: URL, keeping hashes: Set<String>) {
        let kept = Set(hashes.map(sanitized).flatMap { ["\($0).skpart", "\($0)-aac256.skpart"] })
        let files = (try? FileManager.default.contentsOfDirectory(
            at: stagingDirectory, includingPropertiesForKeys: [.isRegularFileKey]
        )) ?? []
        for file in files where file.pathExtension == "skpart" && !kept.contains(file.lastPathComponent) {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Resets a stale `.skpart` file back to byte 0 (e.g., if remote totalBytes shrank after transcode switch).
    public func resetPartialFile() throws {
        try lock.withLock {
            try fileHandle?.close()
            fileHandle = nil
            FileManager.default.createFile(atPath: partFileURL.path, contents: nil)
            _bytesWritten = 0
        }
    }

    public static func resolveAvailableVolumeBytes(important: Int64?, regular: Int64?) -> Int64? {
        if let important, important > 0 { return important }
        if let regular, regular >= 0 { return regular }
        if let important, important == 0 { return 0 }
        return nil
    }

    /// Verifies that the target volume has enough free space for the remaining bytes plus safety reserve.
    /// Preserves `.skpart` intact on disk when throwing `SyncTransferError.storageFull`.
    public func ensureStorageAvailable(
        totalFileBytes: Int64,
        safetyReserveBytes: Int64 = defaultSafetyReserveBytes,
        availableBytesProvider: (() -> Int64?)? = nil
    ) throws {
        let current = currentByteOffset
        // The length comes from the other device, so an impossible one must not overflow.
        let remaining = max(0, max(0, totalFileBytes) - current)
        let (sum, isTooMuch) = remaining.addingReportingOverflow(max(0, safetyReserveBytes))
        let required = isTooMuch ? Int64.max : sum
        let available: Int64?
        if let provider = availableBytesProvider {
            available = provider()
        } else {
            let dir = partFileURL.deletingLastPathComponent()
            let vals = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
            available = Self.resolveAvailableVolumeBytes(
                important: vals?.volumeAvailableCapacityForImportantUsage,
                regular: vals?.volumeAvailableCapacity.map(Int64.init)
            )
        }

        if let available, available < required {
            throw SyncTransferError.storageFull(
                requiredBytes: required,
                availableBytes: available,
                shortfallBytes: required - available
            )
        }
    }

    /// Validates byte offset and chunk SHA-256, then appends raw chunk bytes to `.skpart`.
    /// On checksum mismatch, nothing is written and `currentByteOffset` stays unchanged so the caller retries cleanly.
    @discardableResult
    public func appendChunk(_ response: SyncFileChunkResponseMessage) throws -> Int64 {
        let computedChunkHash = SyncSHA256.hashData(response.chunkData)
        guard computedChunkHash.caseInsensitiveCompare(response.meta.chunkSHA256) == .orderedSame else {
            throw SyncTransferError.chunkChecksumMismatch(offset: response.meta.byteOffset)
        }

        return try lock.withLock {
            guard response.meta.byteOffset == _bytesWritten else {
                throw SyncTransferError.invalidOffset(expected: _bytesWritten, received: response.meta.byteOffset)
            }
            if response.chunkData.isEmpty {
                return _bytesWritten
            }
            let handle = try openHandleForAppendingLocked()
            try handle.seekToEnd()
            try handle.write(contentsOf: response.chunkData)
            _bytesWritten += Int64(response.chunkData.count)
            return _bytesWritten
        }
    }

    /// Flushes `.skpart`, verifies complete-file SHA-256 against `expectedFileSHA256`, and atomically
    /// moves the verified file to `destinationURL`. Removes `.skpart` if final SHA-256 does not match.
    @discardableResult
    public func finalizeAndMoveAtomically(
        expectedFileSHA256: String,
        destinationURL: URL
    ) throws -> URL {
        try lock.withLock {
            if let handle = fileHandle {
                try handle.synchronize()
                try handle.close()
                fileHandle = nil
            }
        }

        let actualHash = try SyncSHA256.hashFile(at: partFileURL)
        guard actualHash.caseInsensitiveCompare(expectedFileSHA256) == .orderedSame else {
            try? FileManager.default.removeItem(at: partFileURL)
            lock.withLock { _bytesWritten = 0 }
            throw SyncTransferError.finalChecksumMismatch(expected: expectedFileSHA256, actual: actualHash)
        }

        let fm = FileManager.default
        let destParent = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: destParent, withIntermediateDirectories: true)

        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: partFileURL)
        } else {
            try fm.moveItem(at: partFileURL, to: destinationURL)
        }
        return destinationURL
    }

    public func closeHandle() {
        lock.withLock {
            try? fileHandle?.close()
            fileHandle = nil
        }
    }

    private func openHandleForAppendingLocked() throws -> FileHandle {
        if let existing = fileHandle {
            return existing
        }
        let handle = try FileHandle(forWritingTo: partFileURL)
        try handle.seekToEnd()
        fileHandle = handle
        return handle
    }
}

// MARK: - Async/Await Framed NWConnection Wrapper

/// Async/await wrapper around a single `NWConnection` configured with `SyncFramer`.
public final class SyncFramedConnection: @unchecked Sendable {
    public let connection: NWConnection
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var isClosed = false
    private var isRequestRunning = false
    private var waitingRequests: [CheckedContinuation<Void, Never>] = []

    public init(connection: NWConnection, queue: DispatchQueue = DispatchQueue(label: "audio.sonokeep.sync.conn", qos: .userInitiated)) {
        self.connection = connection
        self.queue = queue
    }

    private final class StartGate: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private var timeoutItem: DispatchWorkItem?
        private let continuation: CheckedContinuation<Void, Error>

        init(continuation: CheckedContinuation<Void, Error>) {
            self.continuation = continuation
        }

        func setTimeout(_ item: DispatchWorkItem) {
            lock.lock()
            if finished {
                lock.unlock()
                item.cancel()
                return
            }
            timeoutItem = item
            lock.unlock()
        }

        func finish(_ result: Result<Void, Error>) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true
            let item = timeoutItem
            timeoutItem = nil
            lock.unlock()
            item?.cancel()
            continuation.resume(with: result)
        }
    }

    /// How long an answer may take before the other device counts as gone, for example because it fell asleep.
    public static let replyTimeoutSeconds: TimeInterval = 180
    /// For requests that make the Mac read or write many music files before it answers. The first sync works out a
    /// checksum of every song, which takes far longer than minutes on an external drive. A Mac that fell asleep or
    /// left the network is still noticed within half a minute, because the connection itself is watched.
    public static let longReplyTimeoutSeconds: TimeInterval = 3_600

    /// Starts the `NWConnection` and awaits `.ready` (or throws on `.failed`/`.cancelled`).
    /// Cancelling the task ends the attempt at once.
    public func start(timeoutSeconds: TimeInterval = 15.0) async throws {
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await waitUntilReady(timeoutSeconds: timeoutSeconds)
        } onCancel: {
            self.close()
        }
    }

    private func waitUntilReady(timeoutSeconds: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let gate = StartGate(continuation: continuation)
            let work = DispatchWorkItem { [weak self] in
                self?.connection.cancel()
                gate.finish(.failure(SyncTransferError.connectionFailed("Connection timed out after \(timeoutSeconds)s")))
            }
            gate.setTimeout(work)
            queue.asyncAfter(deadline: .now() + max(0.5, timeoutSeconds), execute: work)

            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    gate.finish(.success(()))
                case .failed(let err):
                    gate.finish(.failure(SyncTransferError.connectFailure(err)))
                case .waiting(let err):
                    // A refused key does not get better by waiting. A missing network can.
                    let failure = SyncTransferError.connectFailure(err)
                    if failure.isHandshakeFailure {
                        gate.finish(.failure(failure))
                        self?.close()
                    }
                case .cancelled:
                    gate.finish(.failure(SyncTransferError.connectionClosed))
                default:
                    break
                }
            }
            connection.start(queue: queue)
            if lock.withLock({ isClosed }) {
                // Stopped before it began.
                connection.cancel()
                gate.finish(.failure(SyncTransferError.connectionClosed))
            }
        }
    }

    /// Sends a single SKS2 framed message.
    public func send(_ frame: SyncFrame) async throws {
        let framerMsg = NWProtocolFramer.Message(
            syncMessageType: frame.header.msgType,
            streamID: frame.header.streamID,
            flags: frame.header.flags,
            payloadLen: frame.header.payloadLen
        )
        let context = NWConnection.ContentContext(identifier: "sks2", metadata: [framerMsg])

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(
                content: frame.payload,
                contentContext: context,
                isComplete: true,
                completion: .contentProcessed { error in
                    if let error {
                        continuation.resume(throwing: SyncTransferError.connectionFailed(error.localizedDescription))
                    } else {
                        continuation.resume()
                    }
                }
            )
        }
    }

    /// Receives the next complete SKS2 framed message.
    public func receiveFrame() async throws -> SyncFrame {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<SyncFrame, Error>) in
            connection.receiveMessage { content, context, isComplete, error in
                if let error {
                    continuation.resume(throwing: SyncTransferError.connectionFailed(error.localizedDescription))
                    return
                }
                guard let context,
                      let framerMsg = context.protocolMetadata(definition: SyncFramer.definition) as? NWProtocolFramer.Message,
                      let header = framerMsg.syncHeader else {
                    if isComplete {
                        continuation.resume(throwing: SyncTransferError.connectionClosed)
                    } else {
                        continuation.resume(throwing: SyncTransferError.connectionFailed("Missing SKS2 framer metadata"))
                    }
                    return
                }
                let frame = SyncFrame(header: header, payload: content ?? Data())
                continuation.resume(returning: frame)
            }
        }
    }

    /// Waits until no other request uses this connection. Requests go in the order they were made.
    private func waitForTurn() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let isFree = lock.withLock { () -> Bool in
                guard isRequestRunning else {
                    isRequestRunning = true
                    return true
                }
                waitingRequests.append(continuation)
                return false
            }
            if isFree { continuation.resume() }
        }
    }

    private func endTurn() {
        let next = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            guard !waitingRequests.isEmpty else {
                isRequestRunning = false
                return nil
            }
            return waitingRequests.removeFirst()
        }
        next?.resume()
    }

    /// Sends a request frame and awaits the paired response frame on this lane. Without an answer in time the
    /// connection is closed, which ends the wait with an error. Answers carry no reference to their question, so
    /// only one request is under way at a time; otherwise two callers could receive each other's answer.
    public func request(
        _ frame: SyncFrame,
        timeoutSeconds: TimeInterval = SyncFramedConnection.replyTimeoutSeconds
    ) async throws -> SyncFrame {
        await waitForTurn()
        defer { endTurn() }
        let giveUp = DispatchWorkItem { [weak self] in self?.close() }
        queue.asyncAfter(deadline: .now() + timeoutSeconds, execute: giveUp)
        defer { giveUp.cancel() }
        try await send(frame)
        let response = try await receiveFrame()
        if response.header.msgType == .error {
            let err = try response.decodeJSON(SyncErrorMessage.self)
            throw SyncTransferError.remoteError(err)
        }
        return response
    }

    public func close() {
        let shouldCancel = lock.withLock { () -> Bool in
            guard !isClosed else { return false }
            isClosed = true
            return true
        }
        if shouldCancel {
            connection.cancel()
        }
    }
}

// MARK: - Parallel Transport Abstraction (Multi-Stream TCP Pool + QUIC)

public enum SyncTransportMode: Sendable, Hashable {
    /// Multi-stream TCP pool with `lanes` (`1...8`) parallel TLS 1.2 PSK data connections alongside control lane.
    case tcpPool(lanes: Int)
    /// QUIC (`NWProtocolQUIC`) multiplexed transport.
    case quic

    public var clampedLaneCount: Int {
        switch self {
        case .tcpPool(let lanes): return max(1, min(8, lanes))
        case .quic: return 4
        }
    }

    public var displayName: String {
        switch self {
        case .tcpPool(let lanes): return "TCP TLS-PSK (\(max(1, min(8, lanes))) lanes)"
        case .quic: return "QUIC (NWProtocolQUIC)"
        }
    }
}

/// What the pool needs from a connection. Tests put one in between that breaks.
protocol SyncDataLane: Sendable {
    func request(_ frame: SyncFrame, timeoutSeconds: TimeInterval) async throws -> SyncFrame
    func close()
}

extension SyncFramedConnection: SyncDataLane {}

/// Manages `1...8` parallel TLS 1.2 PSK `NWConnection` data lanes for high-throughput resumable file pulls.
public actor SyncParallelTCPPool {
    public let endpoint: NWEndpoint
    public let psk: Data
    public let identity: String
    public let laneCount: Int

    private var lanes: [any SyncDataLane] = []
    private let queue = DispatchQueue(label: "audio.sonokeep.sync.tcppool", qos: .userInitiated, attributes: .concurrent)

    public init(endpoint: NWEndpoint, psk: Data, identity: String, laneCount: Int = 4) {
        self.endpoint = endpoint
        self.psk = psk
        self.identity = identity
        self.laneCount = max(1, min(8, laneCount))
    }

    /// For tests: a pool whose lanes are open already.
    init(lanes: [any SyncDataLane]) {
        endpoint = .hostPort(host: "127.0.0.1", port: 1)
        psk = Data()
        identity = ""
        laneCount = lanes.count
        self.lanes = lanes
    }

    /// Opens all `laneCount` parallel TLS 1.2 PSK connections concurrently.
    public func open() async throws {
        guard lanes.isEmpty else { return }
        let paramsFactory: @Sendable () -> NWParameters = { [psk, identity] in
            SyncTLSConfiguration.makeTCPParameters(psk: psk, identity: identity, includeFramer: true)
        }
        let target = endpoint
        let q = queue
        let count = laneCount

        let opened: [SyncFramedConnection] = try await withThrowingTaskGroup(of: SyncFramedConnection.self) { group in
            for _ in 0..<count {
                group.addTask {
                    let conn = NWConnection(to: target, using: paramsFactory())
                    let framed = SyncFramedConnection(connection: conn, queue: q)
                    try await framed.start()
                    return framed
                }
            }
            var result: [SyncFramedConnection] = []
            result.reserveCapacity(count)
            for try await conn in group {
                result.append(conn)
            }
            return result
        }
        self.lanes = opened
    }

    public func close() {
        for lane in lanes {
            lane.close()
        }
        lanes.removeAll()
    }

    /// Downloads a single file into `destinationURL` using byte-exact `.skpart` resume, concurrent
    /// multi-lane chunk prefetching, per-chunk SHA-256 retry on corruption, storage-full protection,
    /// and full-file SHA-256 verification before atomic commit.
    public func downloadFile(
        contentSHA256: String,
        preferAAC256: Bool = false,
        stagingDirectory: URL,
        destinationURL: URL,
        chunkSize: Int = SyncWireConstants.defaultChunkSize,
        maxChunkRetries: Int = 3,
        safetyReserveBytes: Int64 = ResumableFileWriter.defaultSafetyReserveBytes,
        availableBytesProvider: (@Sendable () -> Int64?)? = nil,
        onStorageFull: (@Sendable (SyncStorageFullMessage) async -> Void)? = nil,
        progress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> URL {
        if lanes.isEmpty {
            try await open()
        }
        guard !lanes.isEmpty else {
            throw SyncTransferError.connectionFailed("No open TCP data lanes")
        }

        let writer = try ResumableFileWriter(
            stagingDirectory: stagingDirectory,
            contentSHA256: contentSHA256,
            preferAAC256: preferAAC256
        )
        defer { writer.closeHandle() }

        let safeChunkSize = max(16 * 1024, min(chunkSize, 4 * 1024 * 1024))

        // Step 1: Probe/fetch first chunk from current `.skpart` offset on lane 0 to learn totalBytes & fileSHA256.
        var firstResp: SyncFileChunkResponseMessage
        do {
            firstResp = try await fetchChunkWithRetry(
                lane: lanes[0],
                contentSHA256: contentSHA256,
                byteOffset: writer.currentByteOffset,
                maxLength: safeChunkSize,
                preferAAC256: preferAAC256,
                maxRetries: maxChunkRetries
            )
        } catch SyncTransferError.remoteError(let problem) where writer.currentByteOffset > 0 {
            // The Mac also refuses a position behind the end of its file. Without starting over, a partial file that
            // is longer than the song would keep the song away for good.
            guard let start = try? await fetchChunkWithRetry(
                lane: lanes[0],
                contentSHA256: contentSHA256,
                byteOffset: 0,
                maxLength: safeChunkSize,
                preferAAC256: preferAAC256,
                maxRetries: maxChunkRetries
            ), start.meta.totalBytes < writer.currentByteOffset else {
                throw SyncTransferError.remoteError(problem)
            }
            try writer.resetPartialFile()
            firstResp = start
        }

        // If remote file shrank below our stale `.skpart` offset or transcode format changed, restart from 0.
        if firstResp.meta.totalBytes < writer.currentByteOffset
            || (writer.currentByteOffset > 0 && firstResp.meta.isTranscodedAAC256 != preferAAC256) {
            try writer.resetPartialFile()
            firstResp = try await fetchChunkWithRetry(
                lane: lanes[0],
                contentSHA256: contentSHA256,
                byteOffset: 0,
                maxLength: safeChunkSize,
                preferAAC256: preferAAC256,
                maxRetries: maxChunkRetries
            )
        }

        let totalBytes = firstResp.meta.totalBytes
        let expectedFileSHA256 = firstResp.meta.fileSHA256

        // Storage check BEFORE writing more bytes to disk
        do {
            try writer.ensureStorageAvailable(
                totalFileBytes: totalBytes,
                safetyReserveBytes: safetyReserveBytes,
                availableBytesProvider: availableBytesProvider
            )
        } catch SyncTransferError.storageFull(let required, let available, _) {
            let notice = SyncStorageFullMessage(
                requiredBytes: required,
                availableBytes: available,
                pausedContentSHA256: contentSHA256
            )
            await onStorageFull?(notice)
            throw SyncTransferError.storageFull(
                requiredBytes: required,
                availableBytes: available,
                shortfallBytes: max(0, required - available)
            )
        }

        // Write first chunk
        if !firstResp.chunkData.isEmpty {
            let written = try writer.appendChunk(firstResp)
            progress?(written, totalBytes)
        }

        // Step 2: Pull remaining chunks concurrently across parallel lanes in contiguous windows
        // so `.skpart` always stays a valid resumable prefix on disk.
        var nextOffset = writer.currentByteOffset
        while nextOffset < totalBytes {
            try Task.checkCancellation()
            var windowOffsets: [Int64] = []
            var cursor = nextOffset
            for _ in 0..<lanes.count where cursor < totalBytes {
                windowOffsets.append(cursor)
                cursor += Int64(safeChunkSize)
            }
            guard !windowOffsets.isEmpty else { break }

            let activeLanes = lanes
            let fetched: [(Int, SyncFileChunkResponseMessage)] = try await withThrowingTaskGroup(
                of: (Int, SyncFileChunkResponseMessage).self
            ) { group in
                for (slotIdx, offset) in windowOffsets.enumerated() {
                    let lane = activeLanes[slotIdx % activeLanes.count]
                    group.addTask {
                        let resp = try await Self.fetchChunkWithRetryStatic(
                            lane: lane,
                            contentSHA256: contentSHA256,
                            byteOffset: offset,
                            maxLength: safeChunkSize,
                            preferAAC256: preferAAC256,
                            maxRetries: maxChunkRetries
                        )
                        return (slotIdx, resp)
                    }
                }
                var results: [(Int, SyncFileChunkResponseMessage)] = []
                results.reserveCapacity(windowOffsets.count)
                for try await pair in group {
                    results.append(pair)
                }
                return results
            }

            // Commit in strict byte offset order
            for (_, resp) in fetched.sorted(by: { $0.0 < $1.0 }) {
                // The file on the Mac changed during the transfer. Its parts do not fit together, and an empty one
                // would be asked for again and again.
                guard !resp.chunkData.isEmpty, resp.meta.totalBytes == totalBytes,
                      resp.meta.fileSHA256 == expectedFileSHA256 else {
                    try writer.resetPartialFile()
                    throw SyncTransferError.finalChecksumMismatch(expected: expectedFileSHA256, actual: resp.meta.fileSHA256)
                }
                let written = try writer.appendChunk(resp)
                progress?(written, totalBytes)
            }
            // A file that got shorter on the Mac meanwhile only gives empty chunks, and asking again would never end.
            guard writer.currentByteOffset > nextOffset else {
                throw SyncTransferError.invalidOffset(expected: totalBytes, received: nextOffset)
            }
            nextOffset = writer.currentByteOffset
        }

        // Step 3: Verify full SHA-256 and atomically move into library destination
        return try writer.finalizeAndMoveAtomically(
            expectedFileSHA256: expectedFileSHA256,
            destinationURL: destinationURL
        )
    }

    private func fetchChunkWithRetry(
        lane: any SyncDataLane,
        contentSHA256: String,
        byteOffset: Int64,
        maxLength: Int,
        preferAAC256: Bool,
        maxRetries: Int
    ) async throws -> SyncFileChunkResponseMessage {
        try await Self.fetchChunkWithRetryStatic(
            lane: lane,
            contentSHA256: contentSHA256,
            byteOffset: byteOffset,
            maxLength: maxLength,
            preferAAC256: preferAAC256,
            maxRetries: maxRetries
        )
    }

    private static func fetchChunkWithRetryStatic(
        lane: any SyncDataLane,
        contentSHA256: String,
        byteOffset: Int64,
        maxLength: Int,
        preferAAC256: Bool,
        maxRetries: Int
    ) async throws -> SyncFileChunkResponseMessage {
        let attempts = max(1, maxRetries)
        for attempt in 1...attempts {
            let req = SyncFileChunkRequestMessage(
                contentSHA256: contentSHA256,
                byteOffset: byteOffset,
                maxLength: maxLength,
                preferAAC256: preferAAC256
            )
            let reqFrame = try SyncFrame.json(msgType: .fileChunkReq, body: req)
            // Turning a long song into AAC happens before the first answer and can take minutes.
            let respFrame = try await lane.request(
                reqFrame,
                timeoutSeconds: preferAAC256 ? 900 : SyncFramedConnection.replyTimeoutSeconds
            )
            guard respFrame.header.msgType == .fileChunkResp else {
                throw SyncTransferError.unexpectedResponse(respFrame.header.msgType)
            }
            let chunkResp = try SyncFileChunkResponseMessage.fromFrame(respFrame)
            let computed = SyncSHA256.hashData(chunkResp.chunkData)
            if computed.caseInsensitiveCompare(chunkResp.meta.chunkSHA256) == .orderedSame {
                return chunkResp
            }
            if attempt == attempts {
                throw SyncTransferError.chunkChecksumMismatch(offset: byteOffset)
            }
        }
        throw SyncTransferError.maxRetriesExceeded(offset: byteOffset)
    }
}

// MARK: - QUIC Transport Wrapper (`NWProtocolQUIC`)

/// `NWProtocolQUIC` connection wrapper exposing the same SKS2 framed send/receive API for empirical
/// QUIC vs multi-stream TCP throughput benchmarking.
public final class SyncQUICTransport: @unchecked Sendable {
    public let parameters: NWParameters
    private var framedConnection: SyncFramedConnection?
    private let queue = DispatchQueue(label: "audio.sonokeep.sync.quic", qos: .userInitiated)

    public init(psk: Data, identity: String) {
        self.parameters = SyncTLSConfiguration.makeQUICParameters(psk: psk, identity: identity, includeFramer: true)
    }

    public func connect(to endpoint: NWEndpoint, timeoutSeconds: TimeInterval = 15.0) async throws -> SyncFramedConnection {
        let conn = NWConnection(to: endpoint, using: parameters)
        let framed = SyncFramedConnection(connection: conn, queue: queue)
        try await framed.start(timeoutSeconds: timeoutSeconds)
        self.framedConnection = framed
        return framed
    }

    public func close() {
        framedConnection?.close()
        framedConnection = nil
    }
}

// MARK: - Loopback Throughput Benchmark Probe

public struct SyncBenchmarkMeasurement: Sendable, Hashable {
    public let label: String
    public let laneCount: Int
    public let payloadBytes: Int64
    public let elapsedSeconds: Double
    public let throughputMBps: Double

    public init(label: String, laneCount: Int, payloadBytes: Int64, elapsedSeconds: Double) {
        self.label = label
        self.laneCount = laneCount
        self.payloadBytes = payloadBytes
        self.elapsedSeconds = max(0.0001, elapsedSeconds)
        self.throughputMBps = (Double(payloadBytes) / (1024.0 * 1024.0)) / max(0.0001, elapsedSeconds)
    }
}

/// Loopback throughput probe helper for measuring raw TCP vs multi-lane TLS 1.2 PSK SKS2 transfer rates.
public enum SyncTransportBenchmark {

    /// Measures raw unframed TCP loopback throughput (baseline ceiling) for `payloadBytes`.
    public static func measureRawTCPBaseline(
        payloadBytes: Int64 = 16 * 1024 * 1024,
        chunkSize: Int = 512 * 1024
    ) async throws -> SyncBenchmarkMeasurement {
        let queue = DispatchQueue(label: "audio.sonokeep.sync.bench.raw", qos: .userInitiated)
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let listener = try NWListener(using: params)

        let payloadChunk = Data(repeating: 0x5A, count: min(chunkSize, Int(max(1, payloadBytes))))
        let port = try await startListenerAndGetPort(listener, queue: queue) { serverConn in
            serverConn.start(queue: queue)
            Task {
                var remaining = payloadBytes
                while remaining > 0 {
                    let toSend = Int(min(Int64(payloadChunk.count), remaining))
                    let slice = toSend == payloadChunk.count ? payloadChunk : payloadChunk.prefix(toSend)
                    let ok = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                        serverConn.send(content: slice, completion: .contentProcessed { err in
                            cont.resume(returning: err == nil)
                        })
                    }
                    if !ok { break }
                    remaining -= Int64(toSend)
                }
                serverConn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
            }
        }
        defer { listener.cancel() }

        let clientConn = NWConnection(host: .ipv4(.loopback), port: port, using: params)
        let framedStart = SyncFramedConnection(connection: clientConn, queue: queue)
        try await framedStart.start()
        defer { framedStart.close() }

        let startTime = CFAbsoluteTimeGetCurrent()
        var received: Int64 = 0
        while received < payloadBytes {
            let chunkCount: Int = try await withCheckedThrowingContinuation { cont in
                clientConn.receive(minimumIncompleteLength: 1, maximumLength: chunkSize) { data, _, isComplete, err in
                    if let err {
                        cont.resume(throwing: err)
                    } else if let data, !data.isEmpty {
                        cont.resume(returning: data.count)
                    } else if isComplete {
                        cont.resume(returning: 0)
                    } else {
                        cont.resume(returning: 0)
                    }
                }
            }
            if chunkCount == 0 { break }
            received += Int64(chunkCount)
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        return SyncBenchmarkMeasurement(
            label: "Raw TCP Baseline",
            laneCount: 1,
            payloadBytes: received,
            elapsedSeconds: elapsed
        )
    }

    private final class PortGate: @unchecked Sendable {
        private let lock = NSLock()
        private var resumed = false
        private let continuation: CheckedContinuation<NWEndpoint.Port, Error>

        init(continuation: CheckedContinuation<NWEndpoint.Port, Error>) {
            self.continuation = continuation
        }

        /// `false` when somebody was told already, so the listener had started before this.
        @discardableResult
        func finish(_ result: Result<NWEndpoint.Port, Error>) -> Bool {
            lock.lock()
            guard !resumed else {
                lock.unlock()
                return false
            }
            resumed = true
            lock.unlock()
            continuation.resume(with: result)
            return true
        }
    }

    /// `onUnexpectedStop` is called when macOS ends the listener after it had started.
    internal static func startListenerAndGetPort(
        _ listener: NWListener,
        queue: DispatchQueue,
        onConnection: @escaping @Sendable (NWConnection) -> Void,
        onUnexpectedStop: (@Sendable (Error) -> Void)? = nil
    ) async throws -> NWEndpoint.Port {
        listener.newConnectionHandler = onConnection
        return try await withCheckedThrowingContinuation { cont in
            let gate = PortGate(continuation: cont)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let port = listener.port {
                        gate.finish(.success(port))
                    } else {
                        gate.finish(.failure(SyncTransferError.connectionFailed("Listener ready without port")))
                    }
                case .failed(let err):
                    if !gate.finish(.failure(SyncTransferError.connectionFailed(err.localizedDescription))) {
                        onUnexpectedStop?(err)
                    }
                case .cancelled:
                    gate.finish(.failure(SyncTransferError.connectionClosed))
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }
}
