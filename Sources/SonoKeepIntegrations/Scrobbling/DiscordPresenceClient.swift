#if os(macOS)
import Darwin
import Foundation
import SonoKeepCore

/// Discord Rich Presence IPC opcodes.
public enum DiscordIPCOpcode: UInt32, Sendable, Equatable, Hashable {
    case handshake = 0
    case frame = 1
    case close = 2
    case ping = 3
    case pong = 4
}

/// Errors encountered while parsing or transmitting Discord IPC binary frames.
public enum DiscordIPCError: Error, LocalizedError, Sendable, Equatable {
    case truncatedHeader(actualBytes: Int)
    case unknownOpcode(UInt32)
    case truncatedPayload(expectedBytes: Int, actualBytes: Int)
    case payloadTooLarge(Int)
    case invalidUTF8Payload
    case socketTimeout
    case connectionFailed(String)
    case ioFailed(errno: Int32)

    public var errorDescription: String? {
        switch self {
        case .truncatedHeader(let actual):
            return "Discord IPC header truncated (\(actual) bytes, expected 8)"
        case .unknownOpcode(let raw):
            return "Unknown Discord IPC opcode: \(raw)"
        case .truncatedPayload(let expected, let actual):
            return "Discord IPC payload truncated (\(actual)/\(expected) bytes)"
        case .payloadTooLarge(let size):
            return "Discord IPC payload exceeds maximum size (\(size) bytes)"
        case .invalidUTF8Payload:
            return "Discord IPC payload is not valid UTF-8 JSON"
        case .socketTimeout:
            return "Discord IPC socket I/O timed out"
        case .connectionFailed(let reason):
            return "Discord IPC connection failed: \(reason)"
        case .ioFailed(let code):
            return "Discord IPC socket I/O failed (errno \(code))"
        }
    }
}

/// Binary little-endian Discord IPC frame: `[opcode: UInt32 LE][length: UInt32 LE][UTF-8 JSON payload]`.
public struct DiscordIPCFrame: Sendable, Equatable {
    public static let headerByteCount = 8
    public static let maxPayloadBytes = 1_048_576 // 1 MiB safety limit

    public let opcode: DiscordIPCOpcode
    public let payload: Data

    public init(opcode: DiscordIPCOpcode, payload: Data) {
        self.opcode = opcode
        self.payload = payload
    }

    public init<T: Encodable>(opcode: DiscordIPCOpcode, jsonObject: T) throws {
        self.opcode = opcode
        self.payload = try JSONEncoder().encode(jsonObject)
    }

    /// Serializes to Discord's 8-byte little-endian header + payload format.
    public func serialize() -> Data {
        var data = Data(capacity: Self.headerByteCount + payload.count)
        var opLE = opcode.rawValue.littleEndian
        var lenLE = UInt32(payload.count).littleEndian
        withUnsafeBytes(of: &opLE) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &lenLE) { data.append(contentsOf: $0) }
        data.append(payload)
        return data
    }

    /// Deserializes a single Discord IPC frame from `data`, returning the frame and total bytes consumed.
    public static func deserialize(from data: Data) throws -> (frame: DiscordIPCFrame, bytesConsumed: Int) {
        guard data.count >= headerByteCount else {
            throw DiscordIPCError.truncatedHeader(actualBytes: data.count)
        }
        let rawOp = readUInt32LE(from: data, offset: 0)
        let rawLen = readUInt32LE(from: data, offset: 4)

        guard let opcode = DiscordIPCOpcode(rawValue: rawOp) else {
            throw DiscordIPCError.unknownOpcode(rawOp)
        }
        let payloadLength = Int(rawLen)
        guard payloadLength <= maxPayloadBytes else {
            throw DiscordIPCError.payloadTooLarge(payloadLength)
        }
        let totalRequired = headerByteCount + payloadLength
        guard data.count >= totalRequired else {
            throw DiscordIPCError.truncatedPayload(
                expectedBytes: payloadLength,
                actualBytes: data.count - headerByteCount
            )
        }

        let startIndex = data.index(data.startIndex, offsetBy: headerByteCount)
        let endIndex = data.index(startIndex, offsetBy: payloadLength)
        let payloadData = Data(data[startIndex..<endIndex])
        return (DiscordIPCFrame(opcode: opcode, payload: payloadData), totalRequired)
    }

    public func jsonDictionary() throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
            throw DiscordIPCError.invalidUTF8Payload
        }
        return object
    }

    private static func readUInt32LE(from data: Data, offset: Int) -> UInt32 {
        let base = data.index(data.startIndex, offsetBy: offset)
        let b0 = UInt32(data[base])
        let b1 = UInt32(data[data.index(base, offsetBy: 1)]) << 8
        let b2 = UInt32(data[data.index(base, offsetBy: 2)]) << 16
        let b3 = UInt32(data[data.index(base, offsetBy: 3)]) << 24
        return b0 | b1 | b2 | b3
    }
}

/// Pure-Swift local Discord Rich Presence IPC client over Unix domain sockets (`discord-ipc-0..9`).
/// All blocking POSIX socket operations (`Darwin.connect`, `Darwin.send`, `Darwin.recv`, `Darwin.close`)
/// run exclusively on a dedicated serial `DispatchQueue` bridged via `withCheckedThrowingContinuation`
/// with `SO_SNDTIMEO`/`SO_RCVTIMEO` (1.5 s default) so the Swift concurrency cooperative pool can never block.
public actor DiscordPresenceClient {
    public static let defaultClientID = "1314265100000000001"
    public static let defaultIOTimeoutSeconds: TimeInterval = 1.5

    public private(set) var clientID: String
    public nonisolated let ioTimeoutSeconds: TimeInterval

    private var isEnabled: Bool
    private let socketDirectories: [String]
    private var isHandshaken: Bool = false
    private var connectionGeneration: UInt64 = 0
    /// Counts what Discord was asked to show, so that an older song is never sent again after a newer one.
    private var updateCount: UInt64 = 0

    /// Dedicated serial queue isolating all blocking POSIX socket I/O off the Swift concurrency cooperative pool.
    private let ioQueue = DispatchQueue(label: "audio.sonokeep.discord.ipc.io", qos: .utility)
    private let transport = DiscordSocketTransport()

    public init(
        clientID: String = DiscordPresenceClient.defaultClientID,
        isEnabled: Bool = false,
        socketDirectories: [String]? = nil,
        ioTimeoutSeconds: TimeInterval = DiscordPresenceClient.defaultIOTimeoutSeconds
    ) {
        self.clientID = Self.normalizedApplicationID(clientID)
        self.isEnabled = isEnabled
        self.socketDirectories = socketDirectories ?? Self.defaultSocketSearchDirectories()
        self.ioTimeoutSeconds = max(0.05, ioTimeoutSeconds)
    }

    deinit {
        let transportRef = transport
        ioQueue.async {
            transportRef.closeSocketOnly()
        }
    }

    /// Normalizes a user-configured Discord Application ID, falling back to `defaultClientID` when empty/nil.
    public static func normalizedApplicationID(_ appID: String?) -> String {
        let trimmed = appID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? defaultClientID : trimmed
    }

    public static func defaultSocketSearchDirectories() -> [String] {
        let env = ProcessInfo.processInfo.environment
        var dirs: [String] = []
        for key in ["XDG_RUNTIME_DIR", "TMPDIR", "TMP", "TEMP"] {
            if let path = env[key], !path.isEmpty {
                let normalized = (path as NSString).standardizingPath
                if !dirs.contains(normalized) {
                    dirs.append(normalized)
                }
            }
        }
        if !dirs.contains("/tmp") {
            dirs.append("/tmp")
        }
        return dirs
    }

    /// Candidate socket paths `$TMPDIR/discord-ipc-0..9` and `/tmp/discord-ipc-0..9`.
    public static func candidateSocketPaths(in directories: [String] = defaultSocketSearchDirectories()) -> [String] {
        var paths: [String] = []
        for dir in directories {
            for idx in 0...9 {
                let candidate = (dir as NSString).appendingPathComponent("discord-ipc-\(idx)")
                paths.append(candidate)
            }
        }
        return paths
    }

    /// Updates the Discord Application ID (e.g. from `AppPreferences.discordApplicationID`).
    /// Passing `nil` or a blank string restores `defaultClientID`.
    /// Disconnects any existing session so the next update re-handshakes under the new Application ID.
    public func setApplicationID(_ appID: String?) async {
        let resolved = Self.normalizedApplicationID(appID)
        guard resolved != clientID else { return }
        clientID = resolved
        if isHandshaken {
            await disconnect()
        } else {
            connectionGeneration &+= 1
            try? await runOnIOQueue { transport in
                transport.closeSocketOnly()
            }
        }
    }

    public func setEnabled(_ enabled: Bool) async {
        #if MAC_APP_STORE
        self.isEnabled = false
        self.isHandshaken = false
        return
        #else
        let wasEnabled = self.isEnabled
        self.isEnabled = enabled
        if wasEnabled && !enabled {
            await clearPresence()
            await disconnect()
        }
        #endif
    }

    public func isConnectedToDiscord() -> Bool {
        #if MAC_APP_STORE
        return false
        #else
        return isHandshaken
        #endif
    }

    // MARK: - Payload Builders (Pure & Testable)

    public static func makeHandshakeFrame(clientID: String) throws -> DiscordIPCFrame {
        let body = DiscordHandshakePayload(v: 1, clientID: clientID)
        return try DiscordIPCFrame(opcode: .handshake, jsonObject: body)
    }

    /// Discord takes texts of 2 to 128 UTF-16 units. It refuses the whole update over one that is shorter or longer,
    /// and goes on showing the song before.
    static func fitting(_ text: String) -> String {
        var fitted = text
        while fitted.utf16.count > 128 { fitted.removeLast() }
        // Spaces would be cut off again. U+3164 counts as a letter and shows nothing.
        return fitted.utf16.count < 2 ? fitted + "\u{3164}" : fitted
    }

    public static func makeSetActivityFrame(
        track: Track,
        elapsedSeconds: Double,
        isPlaying: Bool,
        now: Date = Date(),
        pid: Int32 = ProcessInfo.processInfo.processIdentifier,
        nonce: String = UUID().uuidString
    ) throws -> DiscordIPCFrame {
        let title = track.displayTitle
        let artist = track.artistDisplay.isEmpty ? "Unknown Artist" : track.artistDisplay
        let album = track.album.isEmpty ? nil : track.album

        var timestamps: DiscordActivityTimestamps?
        if isPlaying {
            let safeElapsed = elapsedSeconds.isFinite ? max(0, elapsedSeconds) : 0
            let startDate = now.addingTimeInterval(-safeElapsed)
            let startEpoch = Int64(clamped: startDate.timeIntervalSince1970)
            let duration = track.effectiveDurationSeconds
            let endEpoch: Int64?
            if duration.isFinite, duration > 0 {
                let endTime = startDate.addingTimeInterval(duration).timeIntervalSince1970
                if endTime.isFinite, endTime < Double(Int64.max), endTime >= Double(Int64.min) {
                    endEpoch = Int64(clamped: endTime)
                } else {
                    endEpoch = nil
                }
            } else {
                endEpoch = nil
            }
            timestamps = DiscordActivityTimestamps(start: startEpoch, end: endEpoch)
        }

        let assets = DiscordActivityAssets(
            largeImage: "sonokeep_logo",
            largeText: Self.fitting(album ?? "SonoKeep"),
            smallImage: isPlaying ? "play" : "pause",
            smallText: isPlaying ? "Playing (\(track.formatBadge))" : "Paused"
        )

        let activity = DiscordActivity(
            type: 2, // Listening
            details: Self.fitting(title),
            state: Self.fitting(artist),
            timestamps: timestamps,
            assets: assets
        )

        let command = DiscordSetActivityCommand(
            cmd: "SET_ACTIVITY",
            args: DiscordSetActivityArgs(pid: pid, activity: activity),
            nonce: nonce
        )
        return try DiscordIPCFrame(opcode: .frame, jsonObject: command)
    }

    public static func makeClearActivityFrame(
        pid: Int32 = ProcessInfo.processInfo.processIdentifier,
        nonce: String = UUID().uuidString
    ) throws -> DiscordIPCFrame {
        let command = DiscordClearActivityCommand(
            cmd: "SET_ACTIVITY",
            args: DiscordClearActivityArgs(pid: pid),
            nonce: nonce
        )
        return try DiscordIPCFrame(opcode: .frame, jsonObject: command)
    }

    public static func makeCloseFrame() -> DiscordIPCFrame {
        DiscordIPCFrame(opcode: .close, payload: Data("{}".utf8))
    }

    public static func makePongFrame(payload: Data = Data()) -> DiscordIPCFrame {
        DiscordIPCFrame(opcode: .pong, payload: payload)
    }

    // MARK: - Non-Blocking Socket Lifecycle & RPC

    /// Attempts to connect and handshake with a running local Discord desktop client on the dedicated I/O queue.
    /// Returns `false` cleanly if Discord is not running or times out after `ioTimeoutSeconds`.
    @discardableResult
    public func connect() async -> Bool {
        #if MAC_APP_STORE
        isHandshaken = false
        return false
        #else
        if isHandshaken {
            return true
        }

        let capturedGeneration = connectionGeneration
        let capturedClientID = clientID
        let paths = Self.candidateSocketPaths(in: socketDirectories)
        let timeout = ioTimeoutSeconds

        do {
            try await runOnIOQueue { transport in
                try transport.connectAndHandshake(
                    candidatePaths: paths,
                    clientID: capturedClientID,
                    timeoutSeconds: timeout
                )
            }
        } catch {
            isHandshaken = false
            return false
        }

        // Guard against actor reentrancy if disconnect() or setApplicationID() ran while connecting
        guard capturedGeneration == connectionGeneration, capturedClientID == clientID else {
            try? await runOnIOQueue { transport in
                transport.closeSocketOnly()
            }
            isHandshaken = false
            return false
        }

        isHandshaken = true
        return true
        #endif
    }

    /// Updates Discord Rich Presence with the currently playing/paused track without blocking the cooperative pool.
    /// Safely no-ops if disabled or if Discord is not running.
    public func updatePresence(track: Track, elapsedSeconds: Double, isPlaying: Bool) async {
        #if MAC_APP_STORE
        return
        #else
        guard isEnabled else { return }
        updateCount &+= 1
        let update = updateCount
        let wasConnected = isConnectedToDiscord()
        if !wasConnected {
            guard await connect() else { return }
        }
        guard let frame = try? Self.makeSetActivityFrame(
            track: track,
            elapsedSeconds: elapsedSeconds,
            isPlaying: isPlaying
        ) else {
            return
        }
        let serialized = frame.serialize()
        do {
            try await runOnIOQueue { transport in
                try transport.sendFrameAndDrainAck(serialized)
            }
        } catch {
            isHandshaken = false
            try? await runOnIOQueue { transport in
                transport.closeSocketOnly()
            }
            // Discord was quit and opened again since the last song. Without another try, this song would never be shown there.
            guard wasConnected, isEnabled, update == updateCount, await connect(), isEnabled, update == updateCount else { return }
            try? await runOnIOQueue { transport in
                try transport.sendFrameAndDrainAck(serialized)
            }
        }
        #endif
    }

    /// Clears the current Rich Presence activity on Discord.
    public func clearPresence() async {
        #if MAC_APP_STORE
        return
        #else
        updateCount &+= 1
        guard isConnectedToDiscord() else { return }
        guard let frame = try? Self.makeClearActivityFrame() else { return }
        let serialized = frame.serialize()
        do {
            try await runOnIOQueue { transport in
                try transport.sendFrameAndDrainAck(serialized)
            }
        } catch {
            isHandshaken = false
            try? await runOnIOQueue { transport in
                transport.closeSocketOnly()
            }
        }
        #endif
    }

    /// Sends a graceful Close frame (`op = 2`) and closes the Unix domain socket on the dedicated I/O queue.
    public func disconnect() async {
        #if MAC_APP_STORE
        isHandshaken = false
        return
        #else
        connectionGeneration &+= 1
        isHandshaken = false
        let closeBytes = Self.makeCloseFrame().serialize()
        try? await runOnIOQueue { transport in
            transport.sendCloseAndDisconnect(closeBytes)
        }
        #endif
    }

    // MARK: - Continuation Bridge to Dedicated Serial I/O Queue

    private func runOnIOQueue<T: Sendable>(
        _ work: @escaping @Sendable (DiscordSocketTransport) throws -> T
    ) async throws -> T {
        let transportRef = self.transport
        return try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                do {
                    let result = try work(transportRef)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

// MARK: - Serialized POSIX Unix Socket Transport (Runs Strictly on `ioQueue`)

private final class DiscordSocketTransport: @unchecked Sendable {
    private var socketFD: Int32 = -1

    deinit {
        closeSocketOnly()
    }

    func connectAndHandshake(
        candidatePaths: [String],
        clientID: String,
        timeoutSeconds: TimeInterval
    ) throws {
        closeSocketOnly()

        let handshakeData = try DiscordPresenceClient.makeHandshakeFrame(clientID: clientID).serialize()
        var lastError: Error = DiscordIPCError.connectionFailed("No Discord IPC socket available")

        for path in candidatePaths {
            guard FileManager.default.fileExists(atPath: path) else { continue }
            do {
                let fd = try openUnixSocket(at: path, timeoutSeconds: timeoutSeconds)
                do {
                    try writeAll(handshakeData, to: fd)
                    let response = try readNonPingFrame(from: fd)
                    guard response.opcode == .frame else {
                        Darwin.close(fd)
                        lastError = DiscordIPCError.connectionFailed(
                            "Unexpected handshake response opcode \(response.opcode.rawValue)"
                        )
                        continue
                    }
                    socketFD = fd
                    return
                } catch {
                    Darwin.close(fd)
                    lastError = error
                }
            } catch {
                lastError = error
            }
        }

        throw lastError
    }

    func sendFrameAndDrainAck(_ serializedFrame: Data) throws {
        guard socketFD >= 0 else {
            throw DiscordIPCError.connectionFailed("Socket is not connected")
        }
        try writeAll(serializedFrame, to: socketFD)
        // Drain acknowledgement frame while automatically replying PONG (op=4) to any interleaved PING (op=3)
        let response = try readNonPingFrame(from: socketFD)
        if response.opcode == .close {
            closeSocketOnly()
            throw DiscordIPCError.connectionFailed("Discord closed IPC session")
        }
    }

    private func readNonPingFrame(from fd: Int32) throws -> DiscordIPCFrame {
        for _ in 0..<8 {
            let frame = try readFrame(from: fd)
            if frame.opcode == .ping {
                let pong = DiscordPresenceClient.makePongFrame(payload: frame.payload).serialize()
                try writeAll(pong, to: fd)
                continue
            }
            return frame
        }
        throw DiscordIPCError.connectionFailed("Exceeded maximum consecutive Discord IPC PING frames")
    }

    func sendCloseAndDisconnect(_ serializedCloseFrame: Data) {
        if socketFD >= 0 {
            _ = try? writeAll(serializedCloseFrame, to: socketFD)
            closeSocketOnly()
        }
    }

    func closeSocketOnly() {
        if socketFD >= 0 {
            Darwin.close(socketFD)
            socketFD = -1
        }
    }

    private func openUnixSocket(at path: String, timeoutSeconds: TimeInterval) throws -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw DiscordIPCError.ioFailed(errno: errno)
        }

        // Prevent SIGPIPE from terminating the process if Discord closes its side
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        // Configure SO_SNDTIMEO & SO_RCVTIMEO (1.5 s default) so blocking syscalls always bound cleanly
        var timeout = Self.makeTimeval(seconds: timeoutSeconds)
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8CString)
        let maxSunPath = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxSunPath else {
            Darwin.close(fd)
            throw DiscordIPCError.connectionFailed("Unix socket path exceeds sun_path capacity: \(path)")
        }

        withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
            pathBytes.withUnsafeBytes { src in
                buffer.copyMemory(from: src)
            }
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, addrLen)
            }
        }

        guard connectResult == 0 else {
            let err = errno
            Darwin.close(fd)
            if err == EAGAIN || err == EWOULDBLOCK || err == ETIMEDOUT {
                throw DiscordIPCError.socketTimeout
            }
            throw DiscordIPCError.ioFailed(errno: err)
        }
        return fd
    }

    private func readFrame(from fd: Int32) throws -> DiscordIPCFrame {
        let header = try readExact(byteCount: DiscordIPCFrame.headerByteCount, from: fd)
        let opRaw = UInt32(header[0])
            | (UInt32(header[1]) << 8)
            | (UInt32(header[2]) << 16)
            | (UInt32(header[3]) << 24)
        let lenRaw = UInt32(header[4])
            | (UInt32(header[5]) << 8)
            | (UInt32(header[6]) << 16)
            | (UInt32(header[7]) << 24)

        guard let opcode = DiscordIPCOpcode(rawValue: opRaw) else {
            throw DiscordIPCError.unknownOpcode(opRaw)
        }
        let payloadLength = Int(lenRaw)
        guard payloadLength <= DiscordIPCFrame.maxPayloadBytes else {
            throw DiscordIPCError.payloadTooLarge(payloadLength)
        }
        let payload: Data
        if payloadLength > 0 {
            payload = try readExact(byteCount: payloadLength, from: fd)
        } else {
            payload = Data()
        }
        return DiscordIPCFrame(opcode: opcode, payload: payload)
    }

    private func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var totalSent = 0
            while totalSent < data.count {
                let written = Darwin.send(fd, base.advanced(by: totalSent), data.count - totalSent, 0)
                if written > 0 {
                    totalSent += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    let err = errno
                    if err == EAGAIN || err == EWOULDBLOCK || err == ETIMEDOUT {
                        throw DiscordIPCError.socketTimeout
                    }
                    throw DiscordIPCError.ioFailed(errno: err)
                }
            }
        }
    }

    private func readExact(byteCount: Int, from fd: Int32) throws -> Data {
        var buffer = Data(count: byteCount)
        try buffer.withUnsafeMutableBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else {
                throw DiscordIPCError.connectionFailed("Invalid receive buffer")
            }
            var totalRead = 0
            while totalRead < byteCount {
                let n = Darwin.recv(fd, base.advanced(by: totalRead), byteCount - totalRead, 0)
                if n > 0 {
                    totalRead += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else if n == 0 {
                    throw DiscordIPCError.connectionFailed("Peer closed Discord IPC socket")
                } else {
                    let err = errno
                    if err == EAGAIN || err == EWOULDBLOCK || err == ETIMEDOUT {
                        throw DiscordIPCError.socketTimeout
                    }
                    throw DiscordIPCError.ioFailed(errno: err)
                }
            }
        }
        return buffer
    }

    private static func makeTimeval(seconds: TimeInterval) -> timeval {
        let clamped = max(0.05, seconds)
        let wholeSec = Int(clamped: floor(clamped))
        let usec = Int32(clamped: ((clamped - Double(wholeSec)) * 1_000_000.0).rounded())
        return timeval(tv_sec: wholeSec, tv_usec: usec)
    }
}

// MARK: - Discord IPC JSON DTOs

private struct DiscordHandshakePayload: Encodable {
    let v: Int
    let clientID: String

    enum CodingKeys: String, CodingKey {
        case v
        case clientID = "client_id"
    }
}

private struct DiscordActivityTimestamps: Encodable {
    let start: Int64?
    let end: Int64?
}

private struct DiscordActivityAssets: Encodable {
    let largeImage: String?
    let largeText: String?
    let smallImage: String?
    let smallText: String?

    enum CodingKeys: String, CodingKey {
        case largeImage = "large_image"
        case largeText = "large_text"
        case smallImage = "small_image"
        case smallText = "small_text"
    }
}

private struct DiscordActivity: Encodable {
    let type: Int
    let details: String
    let state: String
    let timestamps: DiscordActivityTimestamps?
    let assets: DiscordActivityAssets?
}

private struct DiscordSetActivityArgs: Encodable {
    let pid: Int32
    let activity: DiscordActivity
}

private struct DiscordSetActivityCommand: Encodable {
    let cmd: String
    let args: DiscordSetActivityArgs
    let nonce: String
}

private struct DiscordClearActivityArgs: Encodable {
    let pid: Int32
    let activity: String? = nil

    enum CodingKeys: String, CodingKey {
        case pid, activity
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(pid, forKey: .pid)
        try container.encodeNil(forKey: .activity)
    }
}

private struct DiscordClearActivityCommand: Encodable {
    let cmd: String
    let args: DiscordClearActivityArgs
    let nonce: String
}
#endif
